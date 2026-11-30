import Combine
import Foundation

/// The items reported by SVN are notifications, not a total-work estimate:
/// a directory notification can cover thousands of descendants.
struct SvnDockTransferProgress: Equatable, Sendable {
    var operationID: UUID
    var workingCopyID: UUID? = nil
    var kind: SvnDockOperationKind
    var phase: String
    var currentPath: String? = nil
    var processedItems = 0
    var selectedItemCount: Int? = nil
    var workingCopyName: String
    var completedWorkingCopies = 0
    var totalWorkingCopies = 1
    var startedAt: Date
}

/// Frequent transfer notifications must not invalidate the entire store's
/// status list or commit sheet. Only the small progress view observes this.
@MainActor
final class SvnDockTransferProgressModel: ObservableObject {
    @Published private(set) var snapshot: SvnDockTransferProgress?
    @Published private(set) var snapshotsByWorkingCopyID: [UUID: SvnDockTransferProgress] = [:]
    private var snapshotsByOperationID: [UUID: SvnDockTransferProgress] = [:]

    func value(for operationID: UUID) -> SvnDockTransferProgress? { snapshotsByOperationID[operationID] }

    func snapshot(forWorkingCopyID id: UUID?) -> SvnDockTransferProgress? {
        guard let id else { return snapshot }
        return snapshotsByWorkingCopyID[id]
    }

    func begin(_ progress: SvnDockTransferProgress) {
        snapshotsByOperationID[progress.operationID] = progress
        publish()
    }

    func update(_ progress: SvnDockTransferProgress) {
        guard snapshotsByOperationID[progress.operationID] != nil else { return }
        snapshotsByOperationID[progress.operationID] = progress
        publish()
    }

    func finish(operationID: UUID) {
        snapshotsByOperationID[operationID] = nil
        publish()
    }

    private func publish() {
        let ordered = snapshotsByOperationID.values.sorted { $0.startedAt > $1.startedAt }
        let latest = ordered.first
        if snapshot != latest { snapshot = latest }
        var byCopy: [UUID: SvnDockTransferProgress] = [:]
        for value in ordered {
            if let id = value.workingCopyID, byCopy[id] == nil { byCopy[id] = value }
        }
        if byCopy != snapshotsByWorkingCopyID { snapshotsByWorkingCopyID = byCopy }
    }
}
