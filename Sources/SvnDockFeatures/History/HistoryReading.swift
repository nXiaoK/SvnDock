import Foundation
import SvnKit

extension EngineReader: HistoryReading {
    func readHistoryPage(_ request: HistoryPageRequest, workingRevision: Int?) async throws -> HistoryPage {
        let engine = try await workingCopyEngine()
        let search = request.search.isEmpty ? request.filters.author : request.search
        let localPath = try request.scope.flatMap { $0.pin == nil ? try RelativePath($0.path.value) : nil }
        let query = LogQuery(path: localPath ?? .root, limit: request.limit, beforeRevision: request.beforeRevision,
                             startingRevision: request.startingRevision, search: search.map(Self.searchPattern),
                             author: request.filters.author, from: request.filters.from, before: request.filters.before)
        if query.startingRevision == 0 { return .init(rows: [], nextBeforeRevision: nil, incomingCount: nil) }
        let log: LogPage
        do {
            log = try await engine.log(query, pinnedTo: try request.scope?.repositoryPin())
        } catch let error as SvnError where request.locatesRevision && (error.codes.contains(160006) || error.kind == .pathNotFound) {
            return .init(rows: [], nextBeforeRevision: nil, incomingCount: nil)
        }
        let incoming: Int?
        if request.beforeRevision == nil, let base = workingRevision,
           let newest = log.entries.first?.revision, let oldest = log.entries.last?.revision,
           oldest > base, log.nextBeforeRevision != nil {
            incoming = try await engine.countIncomingRevisions(after: base, through: newest)
        } else {
            incoming = nil
        }
        return HistoryPage(rows: log.entries.map(RevisionRow.init), nextBeforeRevision: log.nextBeforeRevision,
                           incomingCount: incoming)
    }

    private static func searchPattern(_ text: String) -> String {
        "*" + text.reduce(into: "") { pattern, character in
            if ["*", "?", "[", "]", "\\"].contains(character) { pattern.append("\\") }
            pattern.append(character)
        } + "*"
    }
}

extension HistoryScope {
    func repositoryPin() throws -> RepositoryPin? {
        try pin.map { .init(path: try RelativePath($0.path.value), revision: $0.revision) }
    }
}

extension RevisionRow {
    init(_ entry: SVNLogEntry) {
        number = entry.revision
        author = entry.author
        date = entry.date
        subject = entry.message.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .first.map(String.init) ?? ""
    }
}
