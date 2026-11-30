import Foundation
import SvnKit

extension EngineReader: HistoryReading {
    func readHistoryPage(_ request: HistoryPageRequest, workingRevision: Int?) async throws -> HistoryPage {
        let engine = try await workingCopyEngine()
        let log = try await engine.log(.init(limit: request.limit, beforeRevision: request.beforeRevision))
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
