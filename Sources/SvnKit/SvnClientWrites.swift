import Foundation
import os

extension SvnClient {
    public func login(at repository: URL, credentials: SvnCredentials, remember: Bool,
                      directory: URL? = nil) async throws(SvnError) -> SVNInfo {
        let info = try await repositoryInfo(at: repository, directory: directory, credentials: credentials, remember: remember)
        guard let root = info.repositoryRootURL else { throw SvnError(kind: .pathNotFound) }
        await session.rememberLogin(credentials, cachedBySVN: remember, at: root)
        return info
    }

    public func listChildren(at repository: URL, revision: RevisionSpec = .head) async throws(SvnError) -> [SVNListEntry] {
        guard let source = try? SVNCheckout.repositoryURL(from: repository.absoluteString) else {
            throw SvnError(kind: .other, detail: "invalid repository URL")
        }
        let credentials = await session.credential(for: source)
        let target = source.absoluteString + "@" + revision.commandLineValue
        let arguments = ["list", "--xml", "--depth", "immediates", "--revision", revision.commandLineValue, "--", target]
        let result = try await execute(invocation(arguments, directory: FileManager.default.temporaryDirectory),
                                       workingCopyID: nil, network: !source.isFileURL, credentials: credentials)
        return try result.parse(SVNXMLParser.parseList)
    }

    func checkout(_ request: CheckoutRequest, events: @escaping @Sendable (TransferEvent) -> Void) async throws -> URL {
        let credentials = await session.credential(for: request.repository)
        let checkout = try SVNCheckout(executableURL: executableURL,
                                       runner: loggedRunner(workingCopyID: nil,
                                                            networkCommands: ["checkout", "update"],
                                                            credentials: credentials))
        return try await checkout.run(repositoryURL: request.repository, destinationURL: request.destination,
                                      revision: request.revision, depth: request.depth,
                                      selectedChildren: request.selectedChildren,
                                      progress: { events(.progress($0)) })
    }

    func relocate(from source: URL, to destination: URL, in copy: WorkingCopy) async throws(SvnError) {
        let credentials = await session.credential(for: destination)
        let arguments = ["relocate", "--ignore-externals", "--", source.absoluteString, destination.absoluteString, "."]
        _ = try await execute(invocation(arguments, directory: copy.localPath), workingCopyID: copy.id,
                              network: !destination.isFileURL, credentials: credentials)
    }

    func update(to revision: RevisionSpec, in copy: WorkingCopy, credentials: SvnCredentials?,
                events: @escaping @Sendable (TransferEvent) -> Void) async throws(SvnError) -> UpdateResult {
        if case let .number(value) = revision, value < 0 { throw SvnError(kind: .other, detail: "invalid update revision") }
        let args = ["update", "--ignore-externals", "--accept", "postpone", "--revision", revision.commandLineValue, "--", "."]
        return try await transfer(args, in: copy, credentials: credentials, events: events)
    }

    func updateComparisonPaths(to revision: RevisionSpec, in copy: WorkingCopy, credentials: SvnCredentials?) async throws
        -> [RelativePath] {
        let command = invocation(["diff", "--summarize", "--xml", "--revision", "BASE:\(revision.commandLineValue)", "--", "."],
                                 directory: copy.localPath)
        let result = try await execute(command, workingCopyID: copy.id, network: true, credentials: credentials)
        let resolver = try SVNLocalPathResolver(rootURL: copy.localPath)
        return try result.parse(SVNXMLParser.parseDiffSummary).compactMap { item in
            (try? resolver.relativePath(item.url)).flatMap { try? RelativePath($0) }
        }
    }

    func reverseMerge(_ revision: Int, from source: URL, in copy: WorkingCopy, credentials: SvnCredentials?,
                      events: @escaping @Sendable (TransferEvent) -> Void) async throws(SvnError) -> UpdateResult {
        guard revision > 0 else { throw SvnError(kind: .other, detail: "invalid merge revision") }
        let target = try Self.repositoryArgument(source, at: .number(revision))
        let args = ["merge", "--ignore-ancestry", "--allow-mixed-revisions", "--accept", "postpone",
                    "--change", "-\(revision)", "--", target, "."]
        return try await transfer(args, in: copy, credentials: credentials, events: events)
    }

    func setProperty(_ edit: ConflictResolution.Property, at path: RelativePath,
                     in copy: WorkingCopy) async throws(SvnError) {
        guard let first = edit.name.utf8.first,
              first == 0x3a || first == 0x5f || (0x41...0x5a).contains(first) || (0x61...0x7a).contains(first),
              edit.name.utf8.allSatisfy({ ![0, 9, 10, 13, 32].contains($0) }) else {
            throw SvnError(kind: .other, paths: [path], detail: "invalid SVN property name")
        }
        let command: ProcessInvocation
        if let value = edit.bytes {
            let encoding = edit.name.hasPrefix("svn:") ? ["--encoding", "UTF-8"] : []
            let arguments = ["propset", edit.name, "--file", "/dev/stdin"] + encoding + ["--", path.pegEscaped]
            command = invocation(arguments, directory: copy.localPath, input: value)
        } else {
            command = invocation(["propdel", edit.name, "--", path.pegEscaped], directory: copy.localPath)
        }
        _ = try await execute(command, workingCopyID: copy.id, paths: [path])
    }

    func commitHistory(from start: Int, through end: Int, repository: URL, in copy: WorkingCopy,
                       credentials: SvnCredentials?) async throws(SvnError) -> [SVNLogEntry] {
        let target = try Self.repositoryArgument(repository, at: .number(end))
        let result = try await execute(invocation(
            ["log", "--xml", "--verbose", "--revision", "\(end):\(start)", "--", target], directory: copy.localPath
        ), workingCopyID: copy.id, network: true, credentials: credentials)
        return try result.parse(SVNXMLParser.parseLog)
    }

    func updateSparseChildren(include: [String], exclude: [String], in copy: WorkingCopy,
                              credentials: SvnCredentials?,
                              events: @escaping @Sendable (TransferEvent) -> Void) async throws(SvnError) -> UpdateResult {
        var revision: Int?
        var items: [UpdateResult.Item] = []
        if !include.isEmpty {
            let collapsed = SVNCheckout.collapsedPaths(include)
            for level in SVNCheckout.ancestorLevels(for: collapsed) {
                let missing = level.filter { !FileManager.default.fileExists(atPath: copy.localPath.appendingPathComponent($0).path) }
                guard !missing.isEmpty else { continue }
                let ancestorArgs = ["update", "--ignore-externals", "--accept", "postpone", "--set-depth", "empty", "--"]
                    + missing.map(SVNCheckout.pegEscaped)
                let ancestorResult = try await transfer(ancestorArgs, in: copy, credentials: credentials, events: events)
                revision = ancestorResult.revision ?? revision
                items.append(contentsOf: ancestorResult.items)
            }
            let args = ["update", "--ignore-externals", "--accept", "postpone", "--set-depth", "infinity", "--"]
                + collapsed.map(SVNCheckout.pegEscaped)
            let result = try await transfer(args, in: copy, credentials: credentials, events: events)
            revision = result.revision ?? revision
            items.append(contentsOf: result.items)
        }
        if !exclude.isEmpty {
            let args = ["update", "--ignore-externals", "--set-depth", "exclude", "--"]
                + exclude.map(SVNCheckout.pegEscaped)
            let result = try await transfer(args, in: copy, credentials: credentials, events: events)
            revision = result.revision ?? revision
            items.append(contentsOf: result.items)
        }
        return UpdateResult(revision: revision, items: items)
    }

    func loggedRunner(workingCopyID: WorkingCopyID?, networkCommands: Set<String> = [],
                      credentials: SvnCredentials? = nil) -> some ProcessRunning {
        LoggedRunner(client: self, workingCopyID: workingCopyID, networkCommands: networkCommands, credentials: credentials)
    }

    private func transfer(_ arguments: [String], in copy: WorkingCopy, credentials: SvnCredentials?,
                          events: @escaping @Sendable (TransferEvent) -> Void) async throws(SvnError) -> UpdateResult {
        let progress = TransferProgress(events: events)
        let result = try await execute(invocation(arguments, directory: copy.localPath),
                                       workingCopyID: copy.id, network: true, credentials: credentials,
                                       onOutput: { progress.consume($0) })
        progress.finish()
        return UpdateResult.parse(result.process.standardOutput, root: copy.localPath)
    }

    private struct LoggedRunner: ProcessRunning {
        let client: SvnClient
        let workingCopyID: WorkingCopyID?
        let networkCommands: Set<String>
        let credentials: SvnCredentials?

        func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
            try await execute(invocation, onOutput: nil)
        }

        func run(_ invocation: ProcessInvocation,
                 onOutput: @escaping @Sendable (ProcessOutputChunk) -> Void) async throws -> ProcessResult {
            try await execute(invocation, onOutput: onOutput)
        }

        private func execute(_ invocation: ProcessInvocation,
                             onOutput: (@Sendable (ProcessOutputChunk) -> Void)?) async throws -> ProcessResult {
            let network = invocation.arguments.first.map { networkCommands.contains($0) } ?? false
            let paths = network ? [] : Self.targets(in: invocation)
            return try await client.execute(invocation, workingCopyID: workingCopyID, paths: paths, network: network,
                                            credentials: network ? credentials : nil, onOutput: onOutput).process
        }

        private static func targets(in invocation: ProcessInvocation) -> [RelativePath] {
            var targets: [String] = []
            if let separator = invocation.arguments.firstIndex(of: "--") {
                targets += invocation.arguments.dropFirst(separator + 1)
            }
            if let flag = invocation.arguments.firstIndex(of: "--targets"),
               let file = invocation.argumentFiles.first(where: { $0.argumentIndex == flag + 1 }) {
                targets += String(decoding: file.contents, as: UTF8.self).split(separator: "\n").map(String.init)
            }
            return targets.compactMap { argument in
                var path = argument.hasPrefix("./") ? String(argument.dropFirst(2)) : argument
                if path.hasSuffix("@") { path.removeLast() }
                return try? RelativePath(path)
            }
        }
    }
}

struct TransferProgress: Sendable {
    private let parser = OSAllocatedUnfairLock(initialState: SVNProgressParser())
    private let events: @Sendable (TransferEvent) -> Void

    init(events: @escaping @Sendable (TransferEvent) -> Void) {
        self.events = events
        events(.progress(.init()))
    }

    var transactionStarted: Bool { parser.withLock { $0.transactionStarted } }

    func consume(_ chunk: ProcessOutputChunk) {
        if let progress = parser.withLock({ $0.consume(chunk) }) { events(.progress(progress)) }
    }

    func finish() {
        if let progress = parser.withLock({ $0.finish() }) { events(.progress(progress)) }
    }
}

private extension UpdateResult {
    static func parse(_ data: Data, root: URL) -> UpdateResult {
        let resolver = try? SVNLocalPathResolver(rootURL: root)
        var revision: Int?
        var items: [Item] = []
        for line in data.split(separator: 0x0a) {
            let text = String(decoding: line, as: UTF8.self)
            if text.hasPrefix("Updated to revision ") || text.hasPrefix("At revision ") {
                revision = text.dropLast().split(separator: " ").last.flatMap { Int($0) }
            }
            if text.hasPrefix("Skipped ") || text.hasPrefix("Restored "),
               let start = text.firstIndex(of: "'"), let end = text.lastIndex(of: "'"),
               start < end, let relative = try? resolver?.relativePath(String(text[text.index(after: start)..<end])),
               let path = try? RelativePath(relative) {
                items.append(.init(path: path, action: text.hasPrefix("Restored ") ? .restored : .skipped))
                continue
            }
            let columns = Array(line.prefix(5))
            guard columns.count == 5, columns[4] == 0x20,
                  let relative = try? resolver?.relativePath(String(decoding: line.dropFirst(5), as: UTF8.self)),
                  let path = try? RelativePath(relative) else { continue }
            let action: Action?
            if columns[0...3].contains(0x43) { action = .conflicted }
            else {
                switch columns[0] == 0x20 ? columns[1] : columns[0] {
                case 0x55: action = .updated
                case 0x41: action = .added
                case 0x44: action = .deleted
                case 0x52: action = .replaced
                case 0x47: action = .merged
                case 0x45: action = .obstructed
                default: action = nil
                }
            }
            if let action { items.append(.init(path: path, action: action)) }
        }
        return .init(revision: revision, items: items)
    }
}
