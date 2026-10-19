import AppKit
import Foundation
import Observation
import SvnDockCore

/// Own captured commit scope, presentation, execution outcomes and successful message history.
@MainActor
@Observable
final class CommitStore {
    @ObservationIgnored private unowned let workspace: SvnDockStore

    init(workspace: SvnDockStore) { self.workspace = workspace }

    var commitInitialSelectedEntryIDs: Set<SvnDockStatusEntry.ID>?

    var commitInitiallyExcludedEntryIDs: Set<SvnDockStatusEntry.ID> = []

    var commitHistoryWarning: String?

    var isPresentingCommit: Bool {
        get { workspace.presentations.active == .commit }
        set {
            let previous = isPresentingCommit
            workspace.presentations.set(.commit, isPresented: newValue)
            guard previous != isPresentingCommit else { return }
            if isPresentingCommit { workspace.cancelDifferenceClassification(clearResults: false) }
            else { workspace.startDifferenceClassificationIfNeeded() }
        }
    }

    var pendingCommitClaim: FinderCommandClaim?

    var commitWorkingCopy: SvnDockWorkingCopy?

    func requestCommit(
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        guard allowDuringFinderRouting || !workspace.isInteractionBlocked else { return }
        guard workspace.selectedPresentationGroupPath == nil else {
            workspace.present(SvnDockServiceError.unavailable("请选择文件或真实目录。"), title: "无法提交")
            return
        }
        guard workspace.hasPendingChanges else { return }
        commitWorkingCopy = workspace.selectedWorkingCopy
        pendingCommitClaim = finderClaim
        commitInitialSelectedEntryIDs = finderClaim == nil ? nil
            : Set(workspace.committableEntries.filter { workspace.selectedEntryIDs.contains($0.id) }.map(\.id))
        commitInitiallyExcludedEntryIDs = finderClaim == nil ? workspace.hiddenDifferenceEntryIDs : []
        isPresentingCommit = true
    }

    func cancelCommit() {
        isPresentingCommit = false
        commitPresentationDidDismiss()
    }

    func commitPresentationDidDismiss() {
        guard !isPresentingCommit else { return }
        commitInitialSelectedEntryIDs = nil
        commitInitiallyExcludedEntryIDs = []
        commitWorkingCopy = nil
        guard let claim = pendingCommitClaim else { return }
        pendingCommitClaim = nil
        workspace.finalizeAwaitingFinderClaim(claim, outcome: .cancelled)
    }

    func commit(message: String, entryIDs: Set<SvnDockStatusEntry.ID>) {
        guard !workspace.isSelectedWorkingCopyMutating else { return }
        let selection: SvnDockCommitCommandRequest
        do { selection = try commitSelection(message: message, entryIDs: entryIDs, allowEmptyMessage: false) }
        catch { workspace.present(error, title: "无法提交"); return }
        let workingCopy = selection.workingCopy
        let request = PendingCommitExecution(
            workingCopy: workingCopy,
            relativePaths: selection.relativePaths,
            message: selection.message,
            finderClaim: pendingCommitClaim
        )
        pendingCommitClaim = nil
        workspace.invalidateRemoteStatus(for: workingCopy.id)
        workspace.invalidateHistory(for: workingCopy.id)
        workspace.setManualOperation(SvnDockOperationState(
            kind: .committing,
            detail: workingCopy.name
        ), for: workingCopy.id)
        let progressID = workspace.beginTransferProgress(kind: .committing, workingCopy: workingCopy,
                                              selectedItemCount: selection.relativePaths.count)

        Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            await self?.executeCommit(request, progressID: progressID)
        }
    }

    func captureCommitCommandPreview(message: String, entryIDs: Set<SvnDockStatusEntry.ID>) throws -> SvnDockCommitCommandRequest {
        guard isPresentingCommit, !workspace.isSelectedWorkingCopyMutating else { throw CancellationError() }
        return try commitSelection(message: message, entryIDs: entryIDs, allowEmptyMessage: true)
    }

    func loadCommitCommandPreview(_ request: SvnDockCommitCommandRequest) async throws -> SvnDockCommitCommandPreview {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        try Task.checkCancellation()
        let preview = try await workspace.service.commitCommandPreview(workingCopy: request.workingCopy,
            relativePaths: request.relativePaths, message: request.message)
        try Task.checkCancellation()
        return preview
    }

    func commitSelection(message: String, entryIDs: Set<SvnDockStatusEntry.ID>,
                                 allowEmptyMessage: Bool) throws -> SvnDockCommitCommandRequest {
        guard let copy = commitWorkingCopy ?? workspace.selectedWorkingCopy, copy.id == workspace.selectedWorkingCopyID else {
            throw SvnDockServiceError.noWorkingCopySelected
        }
        let normalized = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowEmptyMessage || !normalized.isEmpty else { throw SvnDockServiceError.emptyCommitMessage }
        let selected = workspace.entries.filter { entryIDs.contains($0.id) && $0.status.canCommit }
        guard !selected.isEmpty else { throw SvnDockServiceError.noCommittableFiles }
        return .init(workingCopy: copy, relativePaths: selected.map(\.relativePath), message: normalized)
    }

    func executeCommit(_ request: PendingCommitExecution, progressID: UUID) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        await workspace.operations.runCancellable(for: [request.workingCopy.id]) { [self] in
            await SvnDockOperationContext.$workingCopyID.withValue(request.workingCopy.id) {
                await executeCommitBody(request, progressID: progressID)
            }
        }
    }

    func executeCommitBody(_ request: PendingCommitExecution, progressID: UUID) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        defer { workspace.endTransferProgress(id: progressID) }
        let startedAt = Date()
        let executingClaim: FinderCommandClaim?
        do {
            executingClaim = try await workspace.markFinderClaimExecuting(request.finderClaim)
        } catch {
            if let finderClaim = request.finderClaim {
                _ = await workspace.acknowledgeFinderClaim(finderClaim, outcome: .rejected)
            }
            workspace.activeOperation = nil
            workspace.present(error, title: "无法开始 Finder 提交")
            return
        }

        var succeeded = false
        var commitError: Error?
        do {
            try Task.checkCancellation()
            try await workspace.withReportedTransferProgress(id: progressID) { report in
                try await self.workspace.service.commit(
                    workingCopy: request.workingCopy,
                    relativePaths: request.relativePaths,
                    message: request.message,
                    progress: report
                )
            }
            succeeded = true
        } catch is CancellationError {
            commitError = CancellationError()
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
        } catch {
            commitError = error
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
            workspace.present(error, title: workspace.operationFailureTitle(for: .committing))
        }

        if succeeded, Task.isCancelled {
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
        } else if succeeded, let executingClaim {
            _ = await workspace.acknowledgeFinderClaim(executingClaim, outcome: .completed)
        }

        if succeeded, !Task.isCancelled {
            workspace.commitDraftStore.remove(for: request.workingCopy)
            do {
                try workspace.commitDraftStore.recordCommittedMessage(request.message, for: request.workingCopy)
                commitHistoryWarning = nil
            } catch {
                commitHistoryWarning = "提交已完成，但最近提交说明未保存：\(error.localizedDescription)"
            }
        }
        let outcome: SvnDockOperationRecord.Outcome
        if succeeded, !Task.isCancelled {
            outcome = .success
        } else if let error = commitError as? SVNSelectedCommitError,
                  Self.isPreflightFailure(error) {
            outcome = .failure
        } else if commitError is SVNCommandBuilderError {
            outcome = .failure
        } else {
            outcome = .uncertain
        }
        let summary = outcome == .success ? "提交完成，可在历史中查看"
            : outcome == .failure ? "提交前检查未通过，草稿已保留"
            : "提交结果待确认，草稿已保留"
        workspace.recordOperation(.init(workingCopy: request.workingCopy, actionTitle: "提交", startedAt: startedAt,
                              outcome: outcome, summary: summary,
                              detail: outcome == .uncertain
                                ? "请先检查仓库历史与本地状态，确认是否已提交，再决定是否重试。\n\(commitError?.localizedDescription ?? "操作已中断。")"
                                : commitError?.localizedDescription))
        workspace.activeOperation = nil
        if succeeded {
            workspace.setTransferProgressPhase("提交命令已完成，正在刷新本地状态…", id: progressID)
            await workspace.reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
            isPresentingCommit = false
            await workspace.processPendingFinderCommands()
        }
    }

    static func isPreflightFailure(_ error: SVNSelectedCommitError) -> Bool {
        switch error {
        case .changedSelection, .missingParent, .externalWorkingCopy, .switchedTarget, .repositoryIdentityChanged: true
        case .commandFailed: false
        }
    }
}
