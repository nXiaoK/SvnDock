import Foundation
import os

extension SvnClient {
    public func status(in copy: WorkingCopy, options: SVNStatusOptions = .init(),
                       credentials: SvnCredentials? = nil) async throws(SvnError) -> StatusSnapshot {
        let result = try await scanStatus(in: copy, options: options, credentials: credentials)
        return .init(entries: result.entries, scannedAt: .now)
    }

    func scanStatus(in copy: WorkingCopy, options: SVNStatusOptions,
                    credentials: SvnCredentials? = nil) async throws(SvnError)
        -> (entries: [StatusEntry], repositoryRevision: Int?) {
        let paths = options.paths.compactMap { try? RelativePath($0) }
        let result = try await run(.status(options), in: copy, paths: paths,
                                   network: options.showRemoteUpdates, credentials: credentials)
        return try result.parse { try SVNXMLParser.parseStatusWithRevision($0, workingCopyURL: copy.localPath) }
    }

    public func info(at paths: [RelativePath], in copy: WorkingCopy, depth: SVNDepth = .empty) async throws(SvnError) -> [SVNInfo] {
        guard !paths.isEmpty else { return [] }
        let result = try await run(.infoTargets(paths: paths.map(\.value), depth: depth), in: copy, paths: paths)
        return try result.parse(SVNXMLParser.parseInfos)
    }

    public func immediateChildrenInfo(in copy: WorkingCopy, at subpath: String? = nil) async throws(SvnError) -> [SVNInfo] {
        let target = subpath ?? "."
        let result = try await run(.infoTargets(paths: [target], depth: .immediates), in: copy, paths: [])
        return try result.parse(SVNXMLParser.parseInfos)
    }

    public func baseContent(of path: RelativePath, in copy: WorkingCopy) async throws(SvnError) -> Data {
        let command = baseInvocation(path, in: copy, retaining: .all)
        return try await execute(command, workingCopyID: copy.id, paths: [path]).process.standardOutput
    }

    func basePreview(of path: RelativePath, in copy: WorkingCopy, limit: Int) async throws(SvnError)
        -> (data: Data?, byteCount: Int) {
        let command = baseInvocation(path, in: copy, retaining: .standardError)
        return try await preview(command, in: copy, paths: [path], limit: limit)
    }

    private func preview(_ command: ProcessInvocation, in copy: WorkingCopy, paths: [RelativePath] = [],
                         limit: Int, network: Bool = false, credentials: SvnCredentials? = nil) async throws(SvnError)
        -> (data: Data?, byteCount: Int) {
        let preview = OSAllocatedUnfairLock(initialState: (data: Data(), byteCount: 0))
        _ = try await execute(command, workingCopyID: copy.id, paths: paths, network: network, credentials: credentials) { chunk in
            guard chunk.stream == .standardOutput else { return }
            preview.withLock { result in
                result.byteCount += chunk.data.count
                if result.byteCount <= limit { result.data.append(chunk.data) }
            }
        }
        return preview.withLock { ($0.byteCount <= limit ? $0.data : nil, $0.byteCount) }
    }

    private func baseInvocation(_ path: RelativePath, in copy: WorkingCopy,
                                retaining: ProcessOutputRetention) -> ProcessInvocation {
        .init(executableURL: executableURL, arguments: ["cat", "--revision", "BASE", "--", path.pegEscaped],
              currentDirectoryURL: copy.localPath, environment: ["LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8"],
              outputRetention: retaining)
    }

    public func content(of target: RepositoryTarget, in copy: WorkingCopy,
                        credentials: SvnCredentials? = nil) async throws(SvnError) -> Data {
        let command = try contentInvocation(target, in: copy, retaining: .all)
        return try await execute(command, workingCopyID: copy.id, network: true, credentials: credentials).process.standardOutput
    }

    func contentPreview(of target: RepositoryTarget, in copy: WorkingCopy, limit: Int,
                        credentials: SvnCredentials?) async throws(SvnError) -> (data: Data?, byteCount: Int) {
        let command = try contentInvocation(target, in: copy, retaining: .standardError)
        return try await preview(command, in: copy, limit: limit, network: true, credentials: credentials)
    }

    private func contentInvocation(_ target: RepositoryTarget, in copy: WorkingCopy,
                                   retaining: ProcessOutputRetention) throws(SvnError) -> ProcessInvocation {
        let argument = try Self.repositoryArgument(target.url, at: target.revision)
        return invocation(["cat", "--revision", target.revision.commandLineValue, "--", argument], directory: copy.localPath,
                          retaining: retaining)
    }

    func repositoryProperties(of target: RepositoryTarget, in copy: WorkingCopy, names: Set<String>? = nil,
                              credentials: SvnCredentials?) async throws(SvnError) -> [SVNProperty] {
        let argument = try Self.repositoryArgument(target.url, at: target.revision)
        let command = invocation(["proplist", "--xml", "--verbose", "--", argument], directory: copy.localPath)
        let result = try await execute(command, workingCopyID: copy.id, network: true, credentials: credentials)
        return try result.parse {
            try SVNXMLParser.parseProperties($0, including: names, allowingBinaryValues: true).flatMap(\.properties)
        }
    }

    func revisionPatch(_ revision: Int, repositoryRoot: URL, in copy: WorkingCopy,
                       credentials: SvnCredentials?) async throws(SvnError) -> Data {
        let old = try Self.repositoryArgument(repositoryRoot, at: .number(revision - 1))
        let new = try Self.repositoryArgument(repositoryRoot, at: .number(revision))
        let command = invocation(["diff", "--internal-diff", "-x", "-u", "--old", old, "--new", new], directory: copy.localPath)
        return try await execute(command, workingCopyID: copy.id, network: true, credentials: credentials).process.standardOutput
    }

    public func rawDiff(of path: RelativePath, in copy: WorkingCopy) async throws(SvnError) -> Data {
        try await run(.diff(paths: [path.value], depth: .empty), in: copy, paths: [path]).process.standardOutput
    }

    public func log(_ query: LogQuery, in copy: WorkingCopy, startAtBase: Bool = false, earliestRevision: Int? = nil,
                    target: RepositoryTarget? = nil, repositoryURL: URL? = nil, sparsePaths: [String]? = nil,
                    pegRevision: Int? = nil, credentials: SvnCredentials? = nil) async throws(SvnError) -> [SVNLogEntry] {
        let logPaths = sparsePaths ?? [query.path.value]
        let result = try await run(
            .log(paths: logPaths, limit: query.limit, beforeRevision: query.beforeRevision,
                 startAtBase: startAtBase, search: query.search, startingRevision: query.startingRevision,
                 earliestRevision: earliestRevision, target: target,
                 repositoryURL: repositoryURL, pegRevision: pegRevision),
            in: copy, paths: [query.path], network: true, credentials: credentials
        )
        return try result.parse(SVNXMLParser.parseLog)
    }

    public func revisionLog(_ number: Int, repositoryRoot: URL, in copy: WorkingCopy,
                            credentials: SvnCredentials? = nil) async throws(SvnError) -> SVNLogEntry {
        let result = try await run(.revisionLog(repositoryRoot: repositoryRoot, revision: number), in: copy,
                                   network: true, credentials: credentials)
        let entries = try result.parse(SVNXMLParser.parseLog)
        guard let entry = entries.first, entry.revision == number else {
            throw SvnError(kind: .pathNotFound, invocationID: result.id)
        }
        return entry
    }

    func countRevisions(from newest: Int, through oldest: Int, in copy: WorkingCopy,
                        repositoryURL: URL? = nil, sparsePaths: [String]? = nil,
                        credentials: SvnCredentials?) async throws(SvnError) -> Int {
        try await revisionNumbers(from: newest, through: oldest, in: copy,
                                  repositoryURL: repositoryURL, sparsePaths: sparsePaths,
                                  credentials: credentials).count
    }

    func revisionNumbers(from newest: Int, through oldest: Int, in copy: WorkingCopy,
                         repositoryURL: URL? = nil, sparsePaths: [String]? = nil,
                         credentials: SvnCredentials?) async throws(SvnError) -> [Int] {
        var arguments = ["log", "--xml", "--quiet", "--revision", "\(newest):\(oldest)", "--"]
        if let repositoryURL, let sparsePaths, !sparsePaths.isEmpty {
            let validated: [String]
            do {
                validated = try SVNCheckout.validatedChildNames(sparsePaths)
            } catch {
                throw SvnError(kind: .other, detail: error.localizedDescription)
            }
            arguments.append(try Self.repositoryArgument(repositoryURL, at: .head))
            arguments.append(contentsOf: validated)
        } else {
            arguments.append(".")
        }
        let command = invocation(arguments, directory: copy.localPath)
        let result = try await execute(command, workingCopyID: copy.id, network: true, credentials: credentials)
        return try result.parse { try SVNXMLParser.parseLog($0).map(\.revision) }
    }

    public func revisionSummary(_ number: Int, repositoryRoot: URL, in copy: WorkingCopy,
                                credentials: SvnCredentials? = nil) async throws(SvnError) -> [SVNDiffSummaryEntry] {
        let result = try await run(.revisionSummary(repositoryRoot: repositoryRoot, revision: number),
                                   in: copy, network: true, credentials: credentials)
        return try result.parse(SVNXMLParser.parseDiffSummary)
    }

    func revisionRangeSummary(older: Int, newer: Int, repositoryRoot: URL, in copy: WorkingCopy,
                              credentials: SvnCredentials?) async throws(SvnError) -> [SVNDiffSummaryEntry] {
        let result = try await run(.revisionRangeSummary(repositoryRoot: repositoryRoot, older: older, newer: newer),
                                   in: copy, network: true, credentials: credentials)
        return try result.parse(SVNXMLParser.parseDiffSummary)
    }

    func deletedCopySummary(_ change: SVNChangedPath, revision: Int, repositoryRoot: URL, in copy: WorkingCopy,
                            credentials: SvnCredentials? = nil) async throws(SvnError) -> [SVNDiffSummaryEntry] {
        let result = try await run(.revisionCopyDeletionSummary(repositoryRoot: repositoryRoot, revision: revision, change: change),
                                   in: copy, network: true, credentials: credentials)
        return try result.parse(SVNXMLParser.parseDiffSummary)
    }

    public func blame(of path: RelativePath, at revision: RevisionSpec, in copy: WorkingCopy,
                      credentials: SvnCredentials? = nil) async throws(SvnError) -> [BlameLine] {
        try await blame(path.pegEscaped, at: revision, in: copy, paths: [path], credentials: credentials)
    }

    func blame(_ target: RepositoryTarget, in copy: WorkingCopy, credentials: SvnCredentials?) async throws(SvnError) -> [BlameLine] {
        let path = try Self.repositoryArgument(target.url, at: target.revision)
        return try await blame(path, at: target.revision, in: copy, paths: [], credentials: credentials)
    }

    private func blame(_ target: String, at revision: RevisionSpec, in copy: WorkingCopy, paths: [RelativePath],
                       credentials: SvnCredentials?) async throws(SvnError) -> [BlameLine] {
        if case let .number(number) = revision, number < 1 {
            throw SvnError(kind: .other, paths: paths, detail: "invalid blame revision")
        }
        let command = invocation(["blame", "--xml", "--revision", "1:" + revision.commandLineValue, "--", target],
                                 directory: copy.localPath)
        let result = try await execute(command, workingCopyID: copy.id, paths: paths, network: true, credentials: credentials)
        return try result.parse(SVNXMLParser.parseBlame)
    }

    func historicalInfo(of path: RelativePath, target: RepositoryTarget?, at revision: Int, in copy: WorkingCopy,
                        credentials: SvnCredentials?) async throws(SvnError) -> SVNInfo {
        let peg = if let target { try Self.repositoryArgument(target.url, at: target.revision) } else { path.pegEscaped }
        let command = invocation(["info", "--xml", "--revision", String(revision), "--", peg], directory: copy.localPath)
        let result = try await execute(command, workingCopyID: copy.id, paths: [path], network: true, credentials: credentials)
        return try result.parse(SVNXMLParser.parseInfo)
    }

    public func properties(of paths: [RelativePath], in copy: WorkingCopy,
                           names: Set<String>? = nil, allowingBinaryValues: Bool = false) async throws(SvnError)
        -> [SVNPropertyListEntry] {
        guard !paths.isEmpty else { return [] }
        let result = try await run(.properties(paths: paths.map(\.value)), in: copy, paths: paths)
        return try result.parse { try SVNXMLParser.parseProperties($0, including: names, allowingBinaryValues: allowingBinaryValues) }
    }

    func comparisonProperties(of path: RelativePath, in copy: WorkingCopy, atBase: Bool,
                              names: Set<String>?) async throws(SvnError) -> [SVNProperty] {
        let revision = atBase ? ["--revision", "BASE"] : []
        let command = invocation(["proplist", "--xml", "--verbose"] + revision + ["--", path.pegEscaped],
                                 directory: copy.localPath)
        let result = try await execute(command, workingCopyID: copy.id, paths: [path])
        return try result.parse {
            try SVNXMLParser.parseProperties($0, including: names, allowingBinaryValues: true).flatMap(\.properties)
        }
    }
}
