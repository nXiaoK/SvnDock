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
/// The caller holds the working copy's write lane throughout.
public struct SVNSelectedCommit: Sendable {
    private let builder: SVNCommandBuilder
    private let runner: any ProcessRunning

    public init(executableURL: URL, runner: any ProcessRunning = ProcessRunner()) throws {
        builder = try SVNCommandBuilder(executableURL: executableURL)
        self.runner = runner
    }

    public func targets(for paths: [String], in workingCopy: WorkingCopy) throws -> [String] {
        let normalized = try builder.normalizedLocalPaths(paths, in: workingCopy, command: "commit")
        return try Array(Set(normalized.map(RelativePath.init))).map(\.value).sorted()
    }

    struct Selection: Sendable {
        let paths: [RelativePath]
        let entries: [RelativePath: StatusEntry]
        let infos: [RelativePath: SVNInfo]
    }

    public func run(targets: [String], message: String, in workingCopy: WorkingCopy) async throws {
        let selection = try await prepare(targets: targets, in: workingCopy, includingRequiredParents: false)
        _ = try await checkedRun(.commit(paths: selection.paths.map(\.value), message: message, keepLocks: false, depth: .empty),
                                 in: workingCopy)
    }

    func prepare(targets: [String], in workingCopy: WorkingCopy, includingRequiredParents: Bool) async throws -> Selection {
        let requested = try self.targets(for: targets, in: workingCopy).map(RelativePath.init)
        let result = try await checkedRun(.status(SVNStatusOptions()), in: workingCopy)
        let entries = try SVNXMLParser.parseStatus(
            result.standardOutput, workingCopyURL: workingCopy.localPath, resolveNodeKinds: false
        )
        var indexed: [RelativePath: StatusEntry] = [:]
        let paths = entries.isEmpty ? [] : try builder.normalizedLocalPaths(
            entries.map(\.path), in: workingCopy, command: "commit"
        ).map(RelativePath.init)
        for (path, entry) in zip(paths, entries) { indexed[path] = entry }
        let switchedPaths = Set(zip(paths, entries).compactMap { $0.1.isSwitched ? $0.0 : nil })
        // The same path can have an external boundary and changed root properties.
        let externalPaths = Set(zip(paths, entries).compactMap {
            $0.1.status == .external || $0.1.isFileExternal == true ? $0.0 : nil
        })
        var included = Set(requested)
        if includingRequiredParents {
            for target in requested {
                var ancestor = target.parent
                while let path = ancestor {
                    if let entry = indexed[path], entry.status == .added || entry.status == .replaced {
                        included.insert(path)
                    }
                    ancestor = path.parent
                }
            }
        }
        let selected = included.sorted { $0.value < $1.value }
        for target in selected {
            var ancestor: RelativePath? = target
            while let path = ancestor {
                if externalPaths.contains(path) { throw SVNSelectedCommitError.externalWorkingCopy(target.value) }
                if switchedPaths.contains(path) { throw SVNSelectedCommitError.switchedTarget(target.value) }
                if let entry = indexed[path], entry.status == .added || entry.status == .replaced,
                   !included.contains(path) { throw SVNSelectedCommitError.missingParent(path.value) }
                ancestor = path.parent
            }
            guard let entry = indexed[target], Self.canCommit(entry) else {
                throw SVNSelectedCommitError.changedSelection(target.value)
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
        let targetInfoResult = try await checkedRun(.infoTargets(paths: selected.map(\.value)), in: workingCopy)
        let targetInfos = try SVNXMLParser.parseInfos(targetInfoResult.standardOutput)
        let infoPaths = targetInfos.isEmpty ? [] : try builder.normalizedLocalPaths(
            targetInfos.map(\.path), in: workingCopy, command: "commit").map(RelativePath.init)
        let infoByPath = Dictionary(zip(infoPaths, targetInfos), uniquingKeysWith: { _, latest in latest })
        for target in selected {
            guard let targetInfo = infoByPath[target],
                  targetInfo.workingCopyRootURL?.resolvingSymlinksInPath().standardizedFileURL.path == physicalRoot,
                  targetInfo.repositoryUUID == repositoryUUID else {
                throw SVNSelectedCommitError.externalWorkingCopy(target.value)
            }
            let expectedURL = try RepositoryTarget(repositoryRoot: rootURL, path: target, revision: .head).url
            guard let actualURL = targetInfo.url,
                  var actual = URLComponents(url: actualURL, resolvingAgainstBaseURL: false),
                  var expected = URLComponents(url: expectedURL, resolvingAgainstBaseURL: false) else {
                throw SVNSelectedCommitError.switchedTarget(target.value)
            }
            // SVN percent-encodes semicolons while Foundation leaves them
            // literal. Compare the decoded repository spelling byte for byte.
            let samePath = actual.path.utf8.elementsEqual(expected.path.utf8)
            actual.path = ""
            expected.path = ""
            guard samePath, actual == expected else {
                throw SVNSelectedCommitError.switchedTarget(target.value)
            }
        }
        try Task.checkCancellation()
        // Revalidate symlinks immediately before writing, after the status read.
        let root = workingCopy.localPath.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        for target in selected {
            let path = workingCopy.localPath.appendingPathComponent(target.value)
                .resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard path.starts(with: root) else {
                throw SVNCommandBuilderError.pathOutsideWorkingCopy(target.value)
            }
        }
        return Selection(
            paths: selected,
            entries: Dictionary(uniqueKeysWithValues: selected.compactMap { path in indexed[path].map { (path, $0) } }),
            infos: Dictionary(uniqueKeysWithValues: selected.compactMap { path in infoByPath[path].map { (path, $0) } })
        )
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
