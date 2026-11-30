import Foundation

public enum SVNSelectedCommitError: Error, Equatable, Sendable {
    case changedSelection(String)
    case missingParent(String)
    case externalWorkingCopy(String)
    case switchedTarget(String)
    case repositoryIdentityChanged
    case commandFailed(String)
}

/// Commits explicit nodes without recursively adding unselected local edits.
/// Directory deletion and repository-side copies retain SVN's tree semantics.
/// The caller holds the working-copy scheduler and filesystem lock throughout.
public struct SVNSelectedCommit: Sendable {
    private let builder: SVNCommandBuilder
    private let runner: any ProcessRunning

    public init(executableURL: URL, runner: any ProcessRunning = ProcessRunner()) throws {
        builder = try SVNCommandBuilder(executableURL: executableURL)
        self.runner = runner
    }

    public func targets(for paths: [String], in workingCopy: WorkingCopy) throws -> [String] {
        Array(Set(try builder.normalizedLocalPaths(paths, in: workingCopy, command: "commit"))).sorted()
    }

    public func previewInvocation(targets: [String], message: String, in workingCopy: WorkingCopy) throws -> ProcessInvocation {
        try builder.makeCommitPreview(paths: self.targets(for: targets, in: workingCopy), message: message, in: workingCopy)
    }

    public func run(targets: [String], message: String, in workingCopy: WorkingCopy) async throws {
        let targets = try self.targets(for: targets, in: workingCopy)
        // Construct before reading so malformed messages and paths fail early.
        let invocation = try builder.makeInvocation(
            for: .commit(paths: targets, message: message, keepLocks: false, depth: .empty),
            in: workingCopy, outputRetention: .standardError
        )
        let result = try await checkedRun(.status(SVNStatusOptions()), in: workingCopy)
        let entries = try SVNXMLParser.parseStatus(
            result.standardOutput, workingCopyURL: workingCopy.localPath, resolveNodeKinds: false
        )
        var indexed: [String: StatusEntry] = [:]
        let paths = entries.isEmpty ? [] : try builder.normalizedLocalPaths(
            entries.map(\.path), in: workingCopy, command: "commit"
        )
        for (path, entry) in zip(paths, entries) {
            indexed[path] = entry
        }
        let switchedPaths = Set(zip(paths, entries).compactMap { $0.1.isSwitched ? $0.0 : nil })
        // `svn status` can emit both an external boundary and that WC's own
        // modified root properties at the same path. Never overwrite identity.
        let externalPaths = Set(zip(paths, entries).compactMap {
            $0.1.status == .external || $0.1.isFileExternal == true ? $0.0 : nil
        })
        let included = Set(targets)
        for target in targets {
            var switchedAncestor = target
            while true {
                if externalPaths.contains(switchedAncestor) {
                    throw SVNSelectedCommitError.externalWorkingCopy(target)
                }
                if switchedPaths.contains(switchedAncestor) {
                    throw SVNSelectedCommitError.switchedTarget(target)
                }
                if switchedAncestor == "." { break }
                let parent = (switchedAncestor as NSString).deletingLastPathComponent
                switchedAncestor = parent.isEmpty ? "." : parent
            }
            if indexed[target]?.isFileExternal == true {
                throw SVNSelectedCommitError.externalWorkingCopy(target)
            }
            guard let entry = indexed[target], Self.canCommit(entry) else {
                throw SVNSelectedCommitError.changedSelection(target)
            }
            var parent = target
            while parent != "." {
                let component = (parent as NSString).deletingLastPathComponent
                parent = component.isEmpty ? "." : component
                if let ancestor = indexed[parent] {
                    if ancestor.status == .external {
                        throw SVNSelectedCommitError.externalWorkingCopy(target)
                    }
                    if (ancestor.status == .added || ancestor.status == .replaced),
                       !included.contains(parent) {
                        throw SVNSelectedCommitError.missingParent(parent)
                    }
                }
            }
        }
        // Bind an explicitly reviewed repository identity to the final write,
        // rather than trusting a registration ID or a refreshed service cache.
        let infoResult = try await checkedRun(.info, in: workingCopy)
        let info = try SVNXMLParser.parseInfo(infoResult.standardOutput)
        let physicalRoot = workingCopy.localPath.resolvingSymlinksInPath().standardizedFileURL.path
        guard let rootURL = info.url, let repositoryUUID = info.repositoryUUID,
              info.workingCopyRootURL?.resolvingSymlinksInPath().standardizedFileURL.path == physicalRoot else {
            throw SVNSelectedCommitError.repositoryIdentityChanged
        }
        if workingCopy.repositoryURL != nil || workingCopy.repositoryUUID != nil {
            guard let expectedURL = workingCopy.repositoryURL,
                  let expectedUUID = workingCopy.repositoryUUID,
                  rootURL == expectedURL, repositoryUUID == expectedUUID else {
                throw SVNSelectedCommitError.repositoryIdentityChanged
            }
        }
        let targetInfoResult = try await checkedRun(.infoTargets(paths: targets), in: workingCopy)
        let targetInfos = try SVNXMLParser.parseInfos(targetInfoResult.standardOutput)
        let infoPaths = targetInfos.isEmpty ? [] : try builder.normalizedLocalPaths(
            targetInfos.map(\.path), in: workingCopy, command: "commit")
        let infoByPath = Dictionary(zip(infoPaths, targetInfos), uniquingKeysWith: { _, latest in latest })
        for target in targets {
            guard let targetInfo = infoByPath[target],
                  targetInfo.workingCopyRootURL?.resolvingSymlinksInPath().standardizedFileURL.path == physicalRoot,
                  targetInfo.repositoryUUID == repositoryUUID else {
                throw SVNSelectedCommitError.externalWorkingCopy(target)
            }
            let expectedURL = target == "." ? rootURL : rootURL.appendingPathComponent(target)
            guard let actualURL = targetInfo.url,
                  var actual = URLComponents(url: actualURL, resolvingAgainstBaseURL: false),
                  var expected = URLComponents(url: expectedURL, resolvingAgainstBaseURL: false) else {
                throw SVNSelectedCommitError.switchedTarget(target)
            }
            // SVN percent-encodes semicolons while Foundation leaves them
            // literal. Decoded paths also compare canonically equivalent
            // Unicode spellings without weakening the remaining URL identity.
            let samePath = actual.path == expected.path
            actual.path = ""
            expected.path = ""
            guard samePath, actual == expected else {
                throw SVNSelectedCommitError.switchedTarget(target)
            }
        }
        try Task.checkCancellation()
        // Revalidate symlinks immediately before writing, after the status read.
        let root = workingCopy.localPath.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        for target in targets {
            let path = workingCopy.localPath.appendingPathComponent(target)
                .resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard path.starts(with: root) else {
                throw SVNCommandBuilderError.pathOutsideWorkingCopy(target)
            }
        }
        let committed = try await runner.run(invocation)
        guard committed.succeeded else {
            throw SVNSelectedCommitError.commandFailed(committed.standardErrorString)
        }
    }

    private static func canCommit(_ entry: StatusEntry) -> Bool {
        guard !entry.isTreeConflicted, entry.propertyStatus != .conflicted else { return false }
        switch entry.status {
        case .modified, .merged, .added, .deleted, .replaced: return true
        case .normal, .none: return entry.propertyStatus == .modified
        default: return false
        }
    }

    private func checkedRun(_ operation: SVNOperationKind, in workingCopy: WorkingCopy) async throws -> ProcessResult {
        try Task.checkCancellation()
        let result = try await runner.run(builder.makeInvocation(for: operation, in: workingCopy))
        guard result.succeeded else { throw SVNSelectedCommitError.commandFailed(result.standardErrorString) }
        return result
    }
}
