import Foundation

extension WorkingCopyEngine {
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

    func filteredLog(_ query: LogQuery, info: WorkingCopyInfo, credentials: SvnCredentials?) async throws -> LogPage {
        let latest: Int
        if let cursor = query.beforeRevision {
            latest = cursor - 1
        } else if let startingRevision = query.startingRevision {
            latest = startingRevision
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
        while high >= 1 {
            try Task.checkCancellation()
            let low = max(1, high - (window - 1))
            let slice = LogQuery(path: query.path, limit: window, startingRevision: high, search: query.search)
            let entries = try await client.log(slice, in: copy, earliestRevision: low, credentials: credentials)
            for entry in entries where Self.matchesFilters(entry, query: query) {
                matches.append(entry)
                if matches.count == query.limit {
                    return .init(entries: matches, nextBeforeRevision: entry.revision > 1 ? entry.revision : nil,
                                 startsAtBase: false)
                }
            }
            high = low - 1
        }
        return .init(entries: matches, nextBeforeRevision: nil, startsAtBase: false)
    }

    private static func matchesFilters(_ entry: SVNLogEntry, query: LogQuery) -> Bool {
        if let author = query.author, entry.author != author { return false }
        if let from = query.from, entry.date.map({ $0 >= from }) != true { return false }
        if let before = query.before, entry.date.map({ $0 < before }) != true { return false }
        return true
    }
}
