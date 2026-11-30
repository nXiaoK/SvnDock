import Foundation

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

    public func info(at paths: [RelativePath], in copy: WorkingCopy) async throws(SvnError) -> [SVNInfo] {
        guard !paths.isEmpty else { return [] }
        let result = try await run(.infoTargets(paths: paths.map(\.value)), in: copy, paths: paths)
        return try result.parse(SVNXMLParser.parseInfos)
    }

    public func baseContent(of path: RelativePath, in copy: WorkingCopy) async throws(SvnError) -> Data {
        let command = invocation(["cat", "--revision", "BASE", "--", path.pegEscaped], directory: copy.localPath)
        return try await execute(command, workingCopyID: copy.id, paths: [path]).process.standardOutput
    }

    public func content(of target: RepositoryTarget, in copy: WorkingCopy,
                        credentials: SvnCredentials? = nil) async throws(SvnError) -> Data {
        let argument = try Self.repositoryArgument(target.url, at: target.revision)
        let command = invocation(["cat", "--revision", target.revision.commandLineValue, "--", argument], directory: copy.localPath)
        return try await execute(command, workingCopyID: copy.id, network: true, credentials: credentials).process.standardOutput
    }

    public func rawDiff(of path: RelativePath, in copy: WorkingCopy) async throws(SvnError) -> Data {
        try await run(.diff(paths: [path.value], depth: .empty), in: copy, paths: [path]).process.standardOutput
    }

    public func log(_ query: LogQuery, in copy: WorkingCopy, startAtBase: Bool = false,
                    credentials: SvnCredentials? = nil) async throws(SvnError) -> [SVNLogEntry] {
        let result = try await run(
            .log(paths: [query.path.value], limit: query.limit, beforeRevision: query.beforeRevision,
                 startAtBase: startAtBase, search: query.search),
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

    public func revisionSummary(_ number: Int, repositoryRoot: URL, in copy: WorkingCopy,
                                credentials: SvnCredentials? = nil) async throws(SvnError) -> [SVNDiffSummaryEntry] {
        let result = try await run(.revisionSummary(repositoryRoot: repositoryRoot, revision: number),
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
        if case let .number(number) = revision, number < 1 {
            throw SvnError(kind: .other, paths: [path], detail: "invalid blame revision")
        }
        let command = invocation(["blame", "--xml", "--revision", "1:" + revision.commandLineValue, "--", path.pegEscaped],
                                 directory: copy.localPath)
        let result = try await execute(command, workingCopyID: copy.id, paths: [path], network: true, credentials: credentials)
        return try result.parse(SVNXMLParser.parseBlame)
    }

    public func properties(of paths: [RelativePath], in copy: WorkingCopy,
                           names: Set<String>? = nil) async throws(SvnError) -> [SVNPropertyListEntry] {
        guard !paths.isEmpty else { return [] }
        let result = try await run(.properties(paths: paths.map(\.value)), in: copy, paths: paths)
        return try result.parse { try SVNXMLParser.parseProperties($0, including: names) }
    }
}
