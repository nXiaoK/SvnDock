import Foundation
import SvnDockCore

extension SvnDockStore {
    func beginTransferProgress(kind: SvnDockOperationKind, workingCopy: SvnDockWorkingCopy,
                               selectedItemCount: Int? = nil, totalWorkingCopies: Int = 1) -> UUID {
        let id = UUID()
        transferProgress.begin(SvnDockTransferProgress(operationID: id,
            workingCopyID: kind == .checkingOut ? nil : workingCopy.id, kind: kind,
            phase: kind == .committing ? "正在检查提交内容…" : kind == .checkingOut ? "正在准备检出…" : "正在准备更新…",
            selectedItemCount: selectedItemCount, workingCopyName: workingCopy.name,
            totalWorkingCopies: totalWorkingCopies, startedAt: .now))
        return id
    }

    func endTransferProgress(id: UUID) {
        transferProgress.finish(operationID: id)
    }

    func selectTransferWorkingCopy(_ copy: SvnDockWorkingCopy, index: Int, id: UUID) {
        guard var value = transferProgress.value(for: id) else { return }
        value.workingCopyID = copy.id
        value.workingCopyName = copy.name
        value.completedWorkingCopies = index
        value.processedItems = 0
        value.currentPath = nil
        value.phase = "正在准备更新…"
        transferProgress.update(value)
    }

    func completeTransferWorkingCopy(_ count: Int, id: UUID) {
        guard var value = transferProgress.value(for: id) else { return }
        value.completedWorkingCopies = count
        if count < value.totalWorkingCopies { value.workingCopyID = nil }
        transferProgress.update(value)
    }

    func setTransferProgressPhase(_ phase: String, id: UUID) {
        guard var value = transferProgress.value(for: id) else { return }
        value.phase = phase
        transferProgress.update(value)
    }

    /// Consume cumulative snapshots through a one-element mailbox. Output
    /// threads never wait for UI work, and a large commit cannot enqueue one
    /// MainActor task per file. Finish/drain before advancing to verification.
    func withReportedTransferProgress(
        id: UUID,
        operation: (@escaping @Sendable (SVNProgressSnapshot) -> Void) async throws -> Void
    ) async throws {
        let (stream, continuation) = AsyncStream<SVNProgressSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let consumer = Task { [weak self] in
            for await snapshot in stream {
                guard !Task.isCancelled else { break }
                self?.applyTransferReport(snapshot, id: id)
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { break }
            }
        }
        let result: Result<Void, Error>
        do {
            try await operation { continuation.yield($0) }
            result = .success(())
        } catch {
            result = .failure(error)
        }
        continuation.finish()
        await consumer.value
        try result.get()
    }

    private func applyTransferReport(_ report: SVNProgressSnapshot, id: UUID) {
        guard var value = transferProgress.value(for: id) else { return }
        value.processedItems = max(value.processedItems, report.processedItemCount)
        value.currentPath = report.currentPath
        switch report.phase {
        case .preparing:
            value.phase = value.kind == .committing ? "正在检查提交内容…" : value.kind == .checkingOut ? "正在准备检出…" : "正在准备更新…"
        case .processing:
            value.phase = value.kind == .committing ? "正在提交文件…" : value.kind == .checkingOut ? "正在检出文件…" : "正在应用更新…"
        case .transferring:
            value.phase = value.kind == .committing ? "正在传输文件内容…" : "正在接收文件内容…"
        case .awaitingServer:
            value.phase = value.kind == .committing ? "等待仓库确认…" : value.kind == .checkingOut ? "正在校验检出结果…" : "正在完成更新…"
        }
        if value != transferProgress.value(for: id) { transferProgress.update(value) }
    }
}
