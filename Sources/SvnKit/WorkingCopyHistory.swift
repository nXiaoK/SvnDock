import Foundation
import os

extension WorkingCopyEngine {
    public func revisionRange(older: Int, newer: Int) async throws -> RepositoryRevisionRange {
        try await lane.withRead {
            let info = try await self.validateRoot()
            guard let root = info.repositoryRootURL else { throw SvnError(kind: .notAWorkingCopy) }
            let credentials = await self.client.session.credential(for: root)
            let summary = try await self.client.revisionRangeSummary(older: older, newer: newer, repositoryRoot: root,
                                                                     in: self.copy, credentials: credentials)
            let changes = try SVNRevisionDetails.combiningChanges(repositoryRootURL: root, loggedPaths: [], summary: summary)
            let checkoutPath = try info.url.map { try SVNRepositoryPath.path(for: $0.absoluteString, in: root) }
            return .init(repositoryRootURL: root, changes: changes, checkoutPath: checkoutPath)
        }
    }

    public func historicalPath(of path: RelativePath, pinnedTo pin: RepositoryPin?, at revision: Int) async throws -> RelativePath? {
        guard revision > 0 else { return nil }
        return try await lane.withRead {
            let info = try await self.validateRoot()
            guard let root = info.repositoryRootURL else { throw SvnError(kind: .notAWorkingCopy) }
            let target = try Self.pinnedTarget(pin, root: root)
            let credentials = await self.client.session.credential(for: root)
            do {
                let resolved = try await self.client.historicalInfo(of: path, target: target, at: revision, in: self.copy,
                                                                    credentials: credentials)
                return try resolved.url.map {
                    try RelativePath(SVNRepositoryPath.validate(SVNRepositoryPath.path(for: $0.absoluteString, in: root)))
                }
            } catch let error as SvnError where error.kind == .pathNotFound {
                return nil
            }
        }
    }

    public func blame(_ target: RepositoryTarget) async throws -> [BlameLine] {
        try await lane.withRead {
            _ = try await self.validateRoot()
            let credentials = await self.client.session.credential(for: target.url)
            return try await self.client.blame(target, in: self.copy, credentials: credentials)
        }
    }

    static func pinnedTarget(_ pin: RepositoryPin?, root: URL?) throws -> RepositoryTarget? {
        guard let pin else { return nil }
        guard let root, pin.revision > 0 else { throw SvnError(kind: .pathNotFound) }
        return try RepositoryTarget(repositoryRoot: root, path: pin.path, revision: .number(pin.revision))
    }

    public func historyFile(_ target: RepositoryTarget, limit: Int?) async throws -> RepositoryFile {
        try await lane.withRead {
            _ = try await self.validateRoot()
            let credentials = await self.client.session.credential(for: target.url)
            let mime = try await self.client.repositoryProperties(of: target, in: self.copy, names: ["svn:mime-type"],
                                                                  credentials: credentials).first?.value
            let binary = mime.map { !$0.isEmpty && !$0.hasPrefix("text/") } == true
            let date = if binary {
                try await self.client.repositoryInfo(at: target.url, revision: target.revision, directory: self.copy.localPath,
                                                     credentials: credentials).lastCommit?.date
            } else { nil as Date? }
            if let limit {
                let preview = try await self.client.contentPreview(of: target, in: self.copy, limit: limit, credentials: credentials)
                return .init(data: preview.data, byteCount: preview.byteCount, modifiedAt: date, isBinary: binary)
            }
            let bytes = try await self.client.content(of: target, in: self.copy, credentials: credentials)
            return .init(data: bytes, byteCount: bytes.count, modifiedAt: date, isBinary: binary)
        }
    }

    public func historyProperties(_ target: RepositoryTarget) async throws -> [SVNProperty] {
        try await lane.withRead {
            _ = try await self.validateRoot()
            let credentials = await self.client.session.credential(for: target.url)
            return try await self.client.repositoryProperties(of: target, in: self.copy, credentials: credentials)
        }
    }

    public func revisionPatch(_ number: Int) async throws -> Data {
        guard number > 0 else { throw SvnError(kind: .pathNotFound) }
        return try await lane.withRead {
            let info = try await self.validateRoot()
            guard let repository = info.repositoryRootURL else { throw SvnError(kind: .notAWorkingCopy) }
            let credentials = await self.client.session.credential(for: repository)
            return try await self.client.revisionPatch(number, repositoryRoot: repository, in: self.copy, credentials: credentials)
        }
    }

    /// Returns the checked-out relative paths for a sparse working copy (including
    /// working copies with excluded children beneath `infinity` directories), or `nil`
    /// when the working copy has no sparse restrictions or exclusions.
    func sparseCheckedOutTargets(rootInfo: SVNInfo) async throws -> [String]? {
        let resolver = try SVNLocalPathResolver(rootURL: copy.localPath)
        let exceptions = try await client.sparseDepths(in: copy)
        var partial: Set<RelativePath> = []
        if let depth = rootInfo.depth, depth != "infinity" { partial.insert(.root) }
        for item in exceptions where item.schedule != "add" {
            let path = try RelativePath(resolver.relativePath(item.path))
            // An infinity directory can still contain sparse descendants at any depth.
            var ancestor = item.depth == "exclude" ? path.parent : path
            while let current = ancestor, partial.insert(current).inserted {
                ancestor = current.parent
            }
        }
        guard !partial.isEmpty else { return nil }

        // One batched query supplies the siblings of every restricted path. Each full
        // subtree is represented by its root, avoiding per-directory SVN processes.
        var targets: [String] = []
        for batch in Self.targetBatches(Array(partial)) {
            try Task.checkCancellation()
            let children = try await client.info(at: batch, in: copy, depth: .immediates)
            for item in children where item.depth != "exclude" && item.schedule != "add" {
                let path = try RelativePath(resolver.relativePath(item.path))
                if !partial.contains(path) { targets.append(path.value) }
            }
        }
        return targets.sorted()
    }

    /// Queries `svn log` for multiple sparse relative paths under `sparseScope.url`.
    /// Fast path runs a single `svn log URL@REV path1 path2 ...` call; if any path does
    /// not exist at the requested revision range (e.g. paging or searching before a
    /// newer subproject was created), falls back to per-path queries and merges results.
    func sparseLog(
        _ query: LogQuery,
        earliestRevision: Int? = nil,
        sparseScope: (url: URL, paths: [String]),
        pegRevision: Int? = nil,
        baseRevision: Int?,
        credentials: SvnCredentials?
    ) async throws -> (entries: [SVNLogEntry], startsAtBase: Bool) {
        do {
            let entries = try await client.log(
                query, in: copy, earliestRevision: earliestRevision,
                repositoryURL: sparseScope.url, sparsePaths: sparseScope.paths,
                pegRevision: pegRevision, credentials: credentials
            )
            return (entries, pegRevision != nil)
        } catch let error where error.kind == .pathNotFound {
            var byRevision: [Int: SVNLogEntry] = [:]
            var startsAtBase = pegRevision != nil
            for path in sparseScope.paths {
                try Task.checkCancellation()
                do {
                    let entries = try await client.log(
                        query, in: copy, earliestRevision: earliestRevision,
                        repositoryURL: sparseScope.url, sparsePaths: [path],
                        pegRevision: pegRevision, credentials: credentials
                    )
                    for entry in entries { byRevision[entry.revision] = entry }
                } catch let pathError where pathError.kind == .pathNotFound {
                    if pegRevision == nil, query.beforeRevision == nil, query.startingRevision == nil,
                       let baseRevision, baseRevision > 0 {
                        if let entries = try? await client.log(
                            query, in: copy, earliestRevision: earliestRevision,
                            repositoryURL: sparseScope.url, sparsePaths: [path],
                            pegRevision: baseRevision, credentials: credentials
                        ) {
                            startsAtBase = true
                            for entry in entries { byRevision[entry.revision] = entry }
                        }
                    }
                }
            }
            let merged = byRevision.values.sorted { $0.revision > $1.revision }
            return (Array(merged.prefix(query.limit)), startsAtBase)
        }
    }

    func filteredLog(_ query: LogQuery, info: WorkingCopyInfo, target: RepositoryTarget?,
                     sparseScope: (url: URL, paths: [String])? = nil,
                     credentials: SvnCredentials?) async throws -> LogPage {
        let latest: Int
        if let cursor = query.beforeRevision {
            latest = cursor - 1
        } else if let startingRevision = query.startingRevision {
            latest = startingRevision
        } else if let target, case .number(let pin) = target.revision {
            latest = pin
        } else {
            guard let root = info.repositoryRootURL,
                  let head = try await client.repositoryInfo(at: root, directory: copy.localPath,
                                                             credentials: credentials).revision else {
                throw SvnError(kind: .notAWorkingCopy)
            }
            latest = head
        }

        // SVN counts examined entries towards --limit even when they do not
        // match --search. Scan bounded numeric ranges and page the matches.
        let window = 500
        var high = latest
        var matches: [SVNLogEntry] = []
        var startsAtBase = false
        while high >= 1 {
            try Task.checkCancellation()
            let low = max(1, high - (window - 1))
            let slice = LogQuery(path: query.path, limit: window, startingRevision: high, search: query.search)
            let entries: [SVNLogEntry]
            if let sparseScope {
                let result = try await sparseLog(
                    slice, earliestRevision: low, sparseScope: sparseScope,
                    baseRevision: info.revision, credentials: credentials
                )
                entries = result.entries
                if result.startsAtBase { startsAtBase = true }
            } else {
                do {
                    entries = try await client.log(
                        slice, in: copy, earliestRevision: low, target: target, credentials: credentials
                    )
                } catch let error where error.kind == .pathNotFound && !startsAtBase && target == nil
                        && query.beforeRevision == nil && query.startingRevision == nil
                        && query.path != .root && high == latest {
                    let local = try await client.info(at: [query.path], in: copy).first?.revision
                    guard let local, local < high else { throw error }
                    startsAtBase = true
                    high = local
                    continue
                }
            }
            for entry in entries where Self.matchesFilters(entry, query: query) {
                matches.append(entry)
                if matches.count == query.limit {
                    return .init(entries: matches, nextBeforeRevision: entry.revision > 1 ? entry.revision : nil,
                                 startsAtBase: startsAtBase)
                }
            }
            high = low - 1
        }
        return .init(entries: matches, nextBeforeRevision: nil, startsAtBase: startsAtBase)
    }

    private static func matchesFilters(_ entry: SVNLogEntry, query: LogQuery) -> Bool {
        if let author = query.author, entry.author != author { return false }
        if let from = query.from, entry.date.map({ $0 >= from }) != true { return false }
        if let before = query.before, entry.date.map({ $0 < before }) != true { return false }
        return true
    }
}

private extension SvnClient {
    func sparseDepths(in copy: WorkingCopy) async throws -> [SVNInfo] {
        // --show-item depth omits file exclusions. Stream the XML so a full
        // checkout never retains the metadata of every versioned file.
        let request = invocation(["info", "--xml", "--incremental", "--depth", "infinity", "--", "."],
                                 directory: copy.localPath, retaining: .standardError)
        let scan = OSAllocatedUnfairLock(initialState: SparseDepthScan())
        let result = try await execute(request, workingCopyID: copy.id) { chunk in
            guard chunk.stream == .standardOutput else { return }
            scan.withLock { $0.consume(chunk.data) }
        }
        return try result.parse { _ in try scan.withLock { try $0.finish() } }
    }
}

private struct SparseDepthScan {
    private static let endEntry = Data("</entry>".utf8)
    private static let sparseDepths = ["exclude", "empty", "files", "immediates"].map { Data("<depth>\($0)</depth>".utf8) }
    private var buffer = Data()
    private var exceptions: [SVNInfo] = []
    private var failure: (any Error)?

    mutating func consume(_ bytes: Data) {
        guard failure == nil else { return }
        buffer.append(bytes)
        guard buffer.count >= 64 * 1024,
              let boundary = buffer.range(of: Self.endEntry, options: .backwards)?.upperBound else { return }
        do {
            try scan(buffer.prefix(upTo: boundary))
            buffer.removeSubrange(..<boundary)
        } catch {
            failure = error
        }
    }

    mutating func finish() throws -> [SVNInfo] {
        if let failure { throw failure }
        try scan(buffer)
        return exceptions
    }

    private mutating func scan(_ entries: Data) throws {
        // The usual case is a batch of entirely full-depth entries. Only parse
        // batches with an exception, using SVN's XML paths and schedules verbatim.
        guard Self.sparseDepths.contains(where: { entries.range(of: $0) != nil }) else { return }
        let infos = try SVNXMLParser.parseInfos(Data("<info>".utf8) + entries + Data("</info>".utf8))
        exceptions += infos.filter { $0.depth != nil && $0.depth != "infinity" }
    }
}
