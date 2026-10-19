import AppKit
import Foundation
import Observation
import SvnDockCore

/// Own captured working-copy actions, confirmations, operation records and user-facing failures.
@MainActor
@Observable
final class WorkingCopyActionStore {
    @ObservationIgnored private unowned let workspace: SvnDockStore

    init(workspace: SvnDockStore) {
        self.workspace = workspace
        errorQueue.stateDidChange = { [weak workspace] in
            guard let workspace else { return }
            workspace.interactionGate.signal()
            if workspace.hasPendingErrors { workspace.requestMainWindow() }
            else { Task { [weak workspace] in await workspace?.processPendingFinderCommands() } }
        }
    }

    var operationRecords: [SvnDockOperationRecord] = []

    let errorQueue = ErrorPresentationQueue()

    var presentedError: SvnDockUserFacingError? {
        get { errorQueue.current }
        set {
            if let newValue { errorQueue.present(newValue) }
            else { errorQueue.dismissCurrent() }
        }
    }

    var hasPendingErrors: Bool { errorQueue.hasErrors }

    func dismissError(id: UUID) { errorQueue.remove(id: id) }

    var isPresentingUnscheduleAddConfirmation: Bool {
        get { workspace.presentations.active == .unscheduleAdd }
        set { workspace.presentations.set(.unscheduleAdd, isPresented: newValue) }
    }

    var isPresentingMissingDeletionConfirmation: Bool {
        get { workspace.presentations.active == .missingDeletion }
        set { workspace.presentations.set(.missingDeletion, isPresented: newValue) }
    }

    var isPresentingFileRestore: Bool {
        get { workspace.presentations.active == .fileRestore }
        set { workspace.presentations.set(.fileRestore, isPresented: newValue) }
    }

    var pendingFileRestore: SvnDockFileRestoreRequest?

    var isPresentingRevertConfirmation: Bool {
        get { workspace.presentations.active == .revert }
        set { workspace.presentations.set(.revert, isPresented: newValue) }
    }

    var isPresentingResolveConfirmation: Bool {
        get { workspace.presentations.active == .resolve }
        set { workspace.presentations.set(.resolve, isPresented: newValue) }
    }

    var isPresentingIgnoreRecommendations: Bool {
        get { workspace.presentations.active == .ignoreRecommendations }
        set { workspace.presentations.set(.ignoreRecommendations, isPresented: newValue) }
    }

    var ignoreRecommendationWorkingCopy: SvnDockWorkingCopy?

    var isPresentingIgnoreConfirmation: Bool {
        get { workspace.presentations.active == .ignore }
        set { workspace.presentations.set(.ignore, isPresented: newValue) }
    }

    var isPresentingIgnoreRemovalConfirmation: Bool {
        get { workspace.presentations.active == .ignoreRemoval }
        set { workspace.presentations.set(.ignoreRemoval, isPresented: newValue) }
    }

    var pendingUnscheduleAdd: PendingUnscheduleAdd?

    var pendingMissingDeletion: PendingMissingDeletion?

    var pendingRevert: PendingRevert?

    var pendingResolve: PendingResolve?

    var pendingIgnore: PendingIgnore?

    var pendingIgnoreRemoval: PendingIgnoreRemoval?

    var pendingConflictReview: SvnDockConflictReview? { pendingResolve?.review }

    var pendingResolveName: String {
        pendingResolve?.displayName ?? "所选项目"
    }

    var pendingResolveAllowsReplacement: Bool {
        pendingResolve?.allowsFileReplacement == true
    }

    var pendingIgnoreMessage: String {
        pendingIgnore?.message
            ?? "该规则会写入父目录的 svn:ignore 属性，并需要提交后才能与团队共享。"
    }

    var missingDeletionConfirmationMessage: String {
        guard let request = pendingMissingDeletion else { return "" }
        let paths = request.relativePaths.prefix(5).joined(separator: "\n")
        let summary = request.relativePaths.count > 5 ? paths + "\n等 \(request.relativePaths.count) 个项目" : paths
        return "将这些已纳管且本地缺失的项目标记为 SVN 删除，目录包含其子项。标记后请在提交窗口中提交删除，仓库中的文件才会移除。提交前可通过还原撤销。\n\n\(summary)"
    }

    var isConfirmingMissingAdditionCleanup: Bool { pendingUnscheduleAdd?.missingOnly == true }

    var unscheduleAddConfirmationMessage: String {
        guard let request = pendingUnscheduleAdd else { return "" }
        let paths = request.relativePaths.prefix(3).joined(separator: "\n")
        let summary = request.relativePaths.count > 3 ? paths + "\n等 \(request.relativePaths.count) 个项目" : paths
        if request.missingOnly {
            return "将取消缺失项目尚未提交的添加计划，目录包含其子项。不会恢复文件、删除磁盘内容或提交仓库变更。若发现已纳管或状态已变化的项目，本次清理将停止。\n\n\(summary)"
        }
        return "普通新增文件和目录会保留在磁盘上，并恢复为未纳管状态。若范围内包含 SVN 复制、移动或冲突，整个操作将停止，以保护本地内容。\n\n\(summary)"
    }

    var revertConfirmationMessage: String {
        guard let request = pendingRevert else { return "请重新选择需要还原的项目。" }
        let paths = request.relativePaths.sorted()
        let preview = paths.prefix(10).joined(separator: "\n")
        let remaining = paths.count > 10 ? "\n另有 \(paths.count - 10) 项" : ""
        return "工作副本：\(request.workingCopy.name)\n将还原 \(paths.count) 项：\n\(preview)\(remaining)\n\n普通目录仅还原自身属性；缺失、待删除或待添加目录可能递归恢复内容或取消添加计划。所选项目的未提交修改会丢弃，SvnDock 无法撤销。"
    }

    var pendingIgnoreRemovalMessage: String {
        guard let request = pendingIgnoreRemoval else { return "" }
        let plan = request.plan
        let rules = plan.patterns.map { "• \($0)" }.joined(separator: "\n")
        return "项目：\(plan.targetRelativePath)\n将从“\(plan.parentRelativePath)”的 svn:ignore 移除：\n\(rules)\n\n"
            + plan.scopeSummary
            + "\n\n保留磁盘文件和其他忽略配置。父目录的属性变更需要提交后才能与团队共享。"
    }

    func setManualOperation(_ state: SvnDockOperationState?, for id: UUID?) {
        workspace.operations.setManualState(state, for: id)
        if let state, state.kind.isMutation, id == workspace.selectedWorkingCopyID {
            workspace.cancelDifferenceClassification(clearResults: true)
            workspace.rebuildStatusPresentation(resetLimit: false, debounce: false)
        } else if !workspace.isSelectedWorkingCopyMutating {
            workspace.startDifferenceClassificationIfNeeded()
        }
    }

    func recordOperation(_ record: SvnDockOperationRecord) {
        operationRecords = SvnDockOperationRecord.prepending(record, to: operationRecords)
    }

    func updateSelectedWorkingCopy(
        allowDuringFinderRouting: Bool = false
    ) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        if !allowDuringFinderRouting,
           !(await workspace.waitForFinderRoutingToFinish()) {
            return
        }
        guard let workingCopy = workspace.selectedWorkingCopy else {
            present(SvnDockServiceError.noWorkingCopySelected, title: "无法更新")
            return
        }
        await update(
            workingCopyIDs: [workingCopy.id],
            allowDuringFinderRouting: allowDuringFinderRouting
        )
    }

    @discardableResult
    func update(
        workingCopyIDs: Set<UUID>,
        allowDuringFinderRouting: Bool = false
    ) async -> Bool {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        if !allowDuringFinderRouting, !(await workspace.waitForFinderRoutingToFinish()) { return false }
        let copies = workspace.workingCopies.filter { workingCopyIDs.contains($0.id) }
        guard !copies.isEmpty else { return false }
        var allSucceeded = true
        var progressID: UUID?
        defer { if let progressID { workspace.endTransferProgress(id: progressID) } }
        for (copyIndex, copy) in copies.enumerated() {
            guard !Task.isCancelled else { return false }
            let completed = await perform(kind: .updating, detail: copy.name, workingCopyIDs: [copy.id],
                                          allowDuringFinderRouting: allowDuringFinderRouting) { [self] in
                if progressID == nil {
                    progressID = workspace.beginTransferProgress(kind: .updating, workingCopy: copy, totalWorkingCopies: copies.count)
                }
                guard let progressID else { return }
                workspace.selectTransferWorkingCopy(copy, index: copyIndex, id: progressID)
                workspace.invalidateRemoteStatus(for: copy.id)
                workspace.invalidateHistory(for: copy.id)
                let startedAt = Date()
                var mutationError: Error?
                do {
                    try await workspace.withReportedTransferProgress(id: progressID) { report in
                        try await self.workspace.service.update(workingCopies: [copy], progress: report)
                    }
                    try Task.checkCancellation()
                } catch {
                    mutationError = error
                }
                workspace.setTransferProgressPhase("正在核验本地状态…", id: progressID)
                let verificationError = await refreshAfterMutation(in: copy, operationTitle: "更新", refreshMetadata: true)
                workspace.completeTransferWorkingCopy(copyIndex + 1, id: progressID)
                let cancelled = Task.isCancelled || mutationError is CancellationError
                let outcome: SvnDockOperationRecord.Outcome = cancelled || verificationError != nil
                    ? .uncertain : mutationError == nil ? .success : .failure
                if outcome != .success { allSucceeded = false }
                let conflicts = workspace.workingCopies.first { $0.id == copy.id }?.counts.conflicts ?? 0
                let summary: String
                switch outcome {
                case .success:
                    summary = conflicts > 0 ? "更新命令完成，发现 \(conflicts) 项冲突需要处理" : "更新命令完成，已刷新本地状态"
                case .failure:
                    summary = "更新未完成，已重新读取本地状态；未自动重试"
                case .uncertain:
                    summary = "更新结果待确认，本地文件可能已部分更新；未自动重试"
                }
                let detail = [mutationError?.localizedDescription, verificationError].compactMap { $0 }.joined(separator: "\n")
                recordOperation(.init(workingCopy: copy, actionTitle: "更新", startedAt: startedAt,
                                      outcome: outcome, summary: summary, detail: detail.isEmpty ? nil : detail))
                if cancelled { throw CancellationError() }
            }
            // A cancelled step stops the batch. Each completed step releases
            // its own copy before the next copy acquires an operation lease.
            if !completed { return false }
        }
        return allSucceeded
    }

    @discardableResult
    func addSelectedEntries(
        entryIDs: Set<SvnDockStatusEntry.ID>? = nil,
        allowDuringFinderRouting: Bool = false
    ) async -> Bool {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let workingCopy = workspace.selectedWorkingCopy else { return false }
        let targetIDs = entryIDs ?? workspace.selectedEntryIDs
        let selected = targetIDs.compactMap { workspace.statusEntry(withID: $0) }
        guard selected.count == targetIDs.count, !selected.isEmpty,
              selected.allSatisfy({ entry in
                  entry.workingCopyID == workingCopy.id
                      && (entry.status == .unversioned
                          || (entry.status == .added && entry.nodeKind == .directory))
              }) else { return false }
        if !allowDuringFinderRouting,
           !(await workspace.waitForFinderRoutingToFinish()) {
            return false
        }
        guard workspace.selectedWorkingCopyID == workingCopy.id else { return false }

        let succeeded = await perform(
            kind: .adding,
            detail: "\(selected.count) 个项目",
            allowDuringFinderRouting: allowDuringFinderRouting
        ) { [self] in
            try await workspace.service.add(
                relativePaths: selected.map(\.relativePath),
                in: workingCopy
            )
        }
        await workspace.reloadSelectedWorkingCopy(
            allowDuringFinderRouting: allowDuringFinderRouting
        )
        return succeeded
    }

    func requestUnscheduleAddConfirmation(
        for entry: SvnDockStatusEntry? = nil,
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        guard allowDuringFinderRouting || !workspace.isInteractionBlocked else { return }
        guard let workingCopy = workspace.selectedWorkingCopy else { return }

        let selected: [SvnDockStatusEntry]
        if let entry,
           let currentEntry = workspace.statusEntry(withID: entry.id),
           currentEntry.status == .added {
            selected = [currentEntry]
        } else if entry == nil {
            selected = workspace.selectedStatusEntries { $0.status == .added }
        } else {
            selected = []
        }
        guard !selected.isEmpty else {
            present(
                SvnDockServiceError.noScheduledAdditions,
                title: "无法取消添加"
            )
            return
        }

        pendingUnscheduleAdd = PendingUnscheduleAdd(
            workingCopy: workingCopy,
            relativePaths: selected.map(\.relativePath),
            finderClaim: finderClaim,
            missingOnly: false
        )
        isPresentingUnscheduleAddConfirmation = true
    }

    func requestMissingAdditionCleanup(for entry: SvnDockStatusEntry? = nil, allMissing: Bool = false) {
        guard !workspace.isInteractionBlocked, let workingCopy = workspace.selectedWorkingCopy else { return }
        let selected: [SvnDockStatusEntry]
        if allMissing {
            selected = workspace.statusSnapshot.missingEntries.filter {
                $0.workingCopyID == workingCopy.id && $0.isMissingScheduledAddition
            }
        } else {
            selected = missingActionEntries(for: entry)
        }
        guard !selected.isEmpty, selected.allSatisfy(\.isMissingScheduledAddition) else { return }
        pendingUnscheduleAdd = PendingUnscheduleAdd(
            workingCopy: workingCopy,
            relativePaths: selected.map(\.relativePath),
            finderClaim: nil,
            missingOnly: true
        )
        isPresentingUnscheduleAddConfirmation = true
    }

    func missingActionEntries(for entry: SvnDockStatusEntry?) -> [SvnDockStatusEntry] {
        guard let workingCopy = workspace.selectedWorkingCopy else { return [] }
        if let entry {
            guard entry.workingCopyID == workingCopy.id,
                  let current = workspace.statusEntry(withID: entry.id),
                  current.workingCopyID == workingCopy.id else { return [] }
            if !workspace.selectedEntryIDs.contains(current.id) { return [current] }
        }
        let selected = workspace.selectedEntryIDs.compactMap(workspace.statusEntry(withID:))
        guard selected.count == workspace.selectedEntryIDs.count,
              selected.allSatisfy({ $0.workingCopyID == workingCopy.id }) else { return [] }
        return selected.sorted { $0.relativePath < $1.relativePath }
    }

    func canScheduleMissingDeletion(for entry: SvnDockStatusEntry) -> Bool {
        let selected = missingActionEntries(for: entry)
        return !selected.isEmpty && selected.allSatisfy { $0.isMissingVersioned && $0.relativePath != "." }
    }

    func canCleanupMissingAdditions(for entry: SvnDockStatusEntry) -> Bool {
        let selected = missingActionEntries(for: entry)
        return !selected.isEmpty && selected.allSatisfy(\.isMissingScheduledAddition)
    }

    func requestMissingDeletion(for entry: SvnDockStatusEntry? = nil, allMissing: Bool = false) {
        guard !workspace.isInteractionBlocked, let workingCopy = workspace.selectedWorkingCopy else { return }
        let selected = allMissing
            ? workspace.statusSnapshot.missingEntries.filter { $0.workingCopyID == workingCopy.id && $0.isMissingVersioned }
            : missingActionEntries(for: entry)
        guard !selected.isEmpty,
              selected.allSatisfy({ $0.isMissingVersioned && $0.relativePath != "." }) else { return }
        pendingMissingDeletion = PendingMissingDeletion(
            workingCopy: workingCopy,
            relativePaths: selected.map(\.relativePath)
        )
        isPresentingMissingDeletionConfirmation = true
    }

    func cancelMissingDeletionConfirmation() {
        pendingMissingDeletion = nil
        isPresentingMissingDeletionConfirmation = false
        workspace.presentations.completeDismissal(.missingDeletion)
    }

    func confirmMissingDeletion() {
        guard let request = pendingMissingDeletion, !workspace.operations.isMutating(request.workingCopy.id) else {
            cancelMissingDeletionConfirmation()
            return
        }
        pendingMissingDeletion = nil
        setManualOperation(SvnDockOperationState(kind: .deleting, detail: "\(request.relativePaths.count) 个项目"), for: request.workingCopy.id)
        isPresentingMissingDeletionConfirmation = false
        Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            await self?.executeConfirmedMissingDeletion(request)
        }
    }

    func executeConfirmedMissingDeletion(_ request: PendingMissingDeletion) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        await workspace.operations.runCancellable(for: [request.workingCopy.id]) { [self] in
            await SvnDockOperationContext.$workingCopyID.withValue(request.workingCopy.id) {
                await executeConfirmedMissingDeletionBody(request)
            }
        }
    }

    func executeConfirmedMissingDeletionBody(_ request: PendingMissingDeletion) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        do {
            try Task.checkCancellation()
            try await workspace.service.scheduleMissingDeletion(relativePaths: request.relativePaths, in: request.workingCopy)
        } catch is CancellationError {
            // Do not retry a mutation automatically after cancellation.
        } catch {
            present(error, title: operationFailureTitle(for: .deleting))
        }
        workspace.activeOperation = nil
        // SVN can fail after changing some targets. Refresh even on failure so
        // the user sees the actual schedules before deciding what to do next.
        if workspace.selectedWorkingCopyID == request.workingCopy.id {
            await workspace.reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
        }
        await workspace.processPendingFinderCommands()
    }

    func cancelUnscheduleAddConfirmation() {
        let finderClaim = pendingUnscheduleAdd?.finderClaim
        pendingUnscheduleAdd = nil
        isPresentingUnscheduleAddConfirmation = false
        workspace.presentations.completeDismissal(.unscheduleAdd)
        workspace.finalizeAwaitingFinderClaim(finderClaim, outcome: .cancelled)
    }

    func confirmUnscheduleAdd() {
        guard let request = pendingUnscheduleAdd, !workspace.operations.isMutating(request.workingCopy.id) else {
            cancelUnscheduleAddConfirmation()
            return
        }

        pendingUnscheduleAdd = nil
        setManualOperation(SvnDockOperationState(
            kind: .unschedulingAdd,
            detail: "\(request.relativePaths.count) 个项目"
        ), for: request.workingCopy.id)
        isPresentingUnscheduleAddConfirmation = false

        Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            await self?.executeConfirmedUnscheduleAdd(request)
        }
    }

    func executeConfirmedUnscheduleAdd(_ request: PendingUnscheduleAdd) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        await workspace.operations.runCancellable(for: [request.workingCopy.id]) { [self] in
            await SvnDockOperationContext.$workingCopyID.withValue(request.workingCopy.id) {
                await executeConfirmedUnscheduleAddBody(request)
            }
        }
    }

    func executeConfirmedUnscheduleAddBody(
        _ request: PendingUnscheduleAdd
    ) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let executingClaim: FinderCommandClaim?
        do {
            executingClaim = try await workspace.markFinderClaimExecuting(request.finderClaim)
        } catch {
            if let finderClaim = request.finderClaim {
                _ = await workspace.acknowledgeFinderClaim(finderClaim, outcome: .rejected)
            }
            workspace.activeOperation = nil
            present(error, title: "无法开始 Finder 取消添加")
            await workspace.processPendingFinderCommands()
            return
        }

        var succeeded = false
        do {
            try Task.checkCancellation()
            if request.missingOnly {
                try await workspace.service.cleanupMissingAdditions(relativePaths: request.relativePaths, in: request.workingCopy)
            } else {
                try await workspace.service.unscheduleAdd(relativePaths: request.relativePaths, in: request.workingCopy)
            }
            succeeded = true
        } catch is CancellationError {
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
        } catch {
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
            present(error, title: operationFailureTitle(for: .unschedulingAdd))
        }

        if succeeded, Task.isCancelled {
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
        } else if succeeded, let executingClaim {
            _ = await workspace.acknowledgeFinderClaim(executingClaim, outcome: .completed)
        }
        workspace.activeOperation = nil
        if workspace.selectedWorkingCopyID == request.workingCopy.id {
            await workspace.reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
        }
        await workspace.processPendingFinderCommands()
    }

    func requestRevertConfirmation(
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        guard allowDuringFinderRouting || !workspace.isInteractionBlocked else { return }
        guard let workingCopy = workspace.selectedWorkingCopy else { return }
        let selected = workspace.selectedStatusEntries { $0.status.isChange }
        guard !selected.isEmpty else { return }

        pendingRevert = PendingRevert(
            workingCopy: workingCopy,
            relativePaths: selected.map(\.relativePath),
            finderClaim: finderClaim
        )
        isPresentingRevertConfirmation = true
    }

    func cancelRevertConfirmation() {
        let finderClaim = pendingRevert?.finderClaim
        pendingRevert = nil
        isPresentingRevertConfirmation = false
        workspace.presentations.completeDismissal(.revert)
        workspace.finalizeAwaitingFinderClaim(finderClaim, outcome: .cancelled)
    }

    func confirmRevert() {
        guard let request = pendingRevert, !workspace.operations.isMutating(request.workingCopy.id) else {
            cancelRevertConfirmation()
            return
        }

        pendingRevert = nil
        setManualOperation(SvnDockOperationState(
            kind: .reverting,
            detail: "\(request.relativePaths.count) 个项目"
        ), for: request.workingCopy.id)
        isPresentingRevertConfirmation = false

        Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            await self?.executeConfirmedRevert(request)
        }
    }

    func executeConfirmedRevert(_ request: PendingRevert) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        await workspace.operations.runCancellable(for: [request.workingCopy.id]) { [self] in
            await SvnDockOperationContext.$workingCopyID.withValue(request.workingCopy.id) {
                await executeConfirmedRevertBody(request)
            }
        }
    }

    func executeConfirmedRevertBody(_ request: PendingRevert) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let startedAt = Date()
        let executingClaim: FinderCommandClaim?
        do {
            executingClaim = try await workspace.markFinderClaimExecuting(request.finderClaim)
        } catch {
            if let finderClaim = request.finderClaim {
                _ = await workspace.acknowledgeFinderClaim(finderClaim, outcome: .rejected)
            }
            workspace.activeOperation = nil
            present(error, title: "无法开始 Finder 还原")
            await workspace.processPendingFinderCommands()
            return
        }

        var succeeded = false
        var mutationError: Error?
        do {
            try Task.checkCancellation()
            try await workspace.service.revert(
                relativePaths: request.relativePaths,
                in: request.workingCopy
            )
            succeeded = true
        } catch {
            mutationError = error
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
        }

        if succeeded, Task.isCancelled {
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
        } else if succeeded, let executingClaim {
            _ = await workspace.acknowledgeFinderClaim(executingClaim, outcome: .completed)
        }
        // Revert groups are not one transaction. Keep the operation gate until
        // an independent read finishes, even if the mutation task was cancelled.
        let verificationError = await refreshAfterMutation(in: request.workingCopy, operationTitle: "还原")
        let cancelled = Task.isCancelled || mutationError is CancellationError
            || (mutationError as? SvnDockRevertFailure)?.wasCancelled == true
        let outcome: SvnDockOperationRecord.Outcome = verificationError != nil || cancelled
            ? .uncertain : succeeded ? .success : .failure
        let detail = [mutationError?.localizedDescription, verificationError].compactMap { $0 }.joined(separator: "\n")
        recordOperation(.init(workingCopy: request.workingCopy, actionTitle: "还原", startedAt: startedAt,
            outcome: outcome,
            summary: outcome == .success ? "还原命令完成，已刷新本地状态" : "还原可能已部分生效，请检查当前状态；未自动重试",
            detail: detail.isEmpty ? nil : detail))
        if !succeeded || verificationError != nil || cancelled {
            presentedError = SvnDockUserFacingError(title: "还原结果需要检查",
                message: "还原可能已部分生效，未自动重试。\n" + (detail.isEmpty ? "操作已中断，已重新读取本地状态。" : detail))
        }
        workspace.activeOperation = nil
        await workspace.processPendingFinderCommands()
    }

    func refreshAfterMutation(in workingCopy: SvnDockWorkingCopy, operationTitle: String,
                                      refreshMetadata: Bool = false) async -> String? {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        workspace.invalidateRemoteStatus(for: workingCopy.id)
        workspace.invalidateHistory(for: workingCopy.id)
        workspace.invalidateStatusSummary(for: workingCopy.id)
        if workspace.selectedWorkingCopyID == workingCopy.id {
            workspace.clearStatusEntries()
            workspace.selectedEntryIDs = []
        }
        let service = self.workspace.service
        let result = await Task.detached { () -> Result<SvnDockStatusSnapshot, Error> in
            do { return .success(try await service.status(for: workingCopy)) }
            catch { return .failure(error) }
        }.value
        guard workspace.workingCopies.contains(where: { $0.id == workingCopy.id && $0.rootURL == workingCopy.rootURL }) else {
            return "该工作副本已停止管理，无法核验\(operationTitle)后的状态。"
        }
        switch result {
        case let .success(snapshot):
            if workspace.selectedWorkingCopyID == workingCopy.id {
                workspace.apply(snapshot, to: workingCopy.id)
            } else {
                workspace.applyStatusSummary(snapshot, to: workingCopy.id)
            }
            if refreshMetadata {
                await Task.detached { [self] in await self.workspace.refreshMetadata(for: workingCopy) }.value
            }
            return nil
        case let .failure(error):
            workspace.invalidateStatusSummary(for: workingCopy.id)
            let message = "无法确认\(operationTitle)后的状态，旧变更列表已失效。请刷新成功后再选择项目执行操作。\n\(error.localizedDescription)"
            if workspace.selectedWorkingCopyID == workingCopy.id { workspace.statusRecoveryMessage = message }
            return message
        }
    }

    func refreshAfterExternalMutation(in copy: SvnDockWorkingCopy) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let token = workspace.operations.begin(.resolving, detail: "正在核验外部合并结果…", for: [copy.id])
        defer { workspace.operations.finish(token) }
        let selection = workspace.selectedWorkingCopyID == copy.id ? workspace.selectedEntryIDs : []
        let warning = await refreshAfterMutation(in: copy, operationTitle: "应用外部合并结果")
        guard workspace.selectedWorkingCopyID == copy.id else { return }
        workspace.backgroundRefreshWarning = warning
        guard warning == nil else { return }
        workspace.selectedEntryIDs = Set(selection.filter { workspace.statusSnapshot.containsEntry(withID: $0) })
        if workspace.inspectorTab == .diff, workspace.selectedEntryIDs.count == 1 {
            _ = await workspace.inspector.loadDiffForSelection(allowDuringFinderRouting: true, preservingContent: true)
        }
    }

    func showConflicts() {
        guard !workspace.isInteractionBlocked else { return }
        workspace.searchQuery = ""
        workspace.statusFilter = .conflicts
        workspace.inspectorTab = .diff
        workspace.selectedEntryIDs = Set(workspace.entries.first(where: { $0.status == .conflicted }).map { [$0.id] } ?? [])
    }

    func requestResolveAllConflicts() {
        guard !workspace.isInteractionBlocked, let workingCopy = workspace.selectedWorkingCopy else { return }
        presentConflictReview(
            for: workingCopy, candidates: workspace.entries.filter { $0.status == .conflicted }, finderClaim: nil
        )
    }

    func requestResolveConfirmation(
        for entry: SvnDockStatusEntry? = nil,
        preserveSelection: Bool = false,
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        guard allowDuringFinderRouting || !workspace.isInteractionBlocked else { return }
        guard let workingCopy = workspace.selectedWorkingCopy else { return }
        let candidates: [SvnDockStatusEntry]
        if let entry {
            if preserveSelection && workspace.selectedEntryIDs.contains(entry.id) {
                candidates = workspace.selectedEntries
            } else {
                candidates = workspace.statusEntry(withID: entry.id).map { [$0] } ?? []
            }
        } else {
            candidates = workspace.selectedEntries
        }
        presentConflictReview(for: workingCopy, candidates: candidates, finderClaim: finderClaim)
    }

    func presentConflictReview(
        for workingCopy: SvnDockWorkingCopy,
        candidates: [SvnDockStatusEntry],
        finderClaim: FinderCommandClaim?
    ) {
        let conflicts = candidates.filter { $0.status == .conflicted }
            .sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        guard !conflicts.isEmpty else {
            present(SvnDockServiceError.noConflictedFiles, title: "无法解决冲突")
            return
        }
        pendingResolve = PendingResolve(
            review: SvnDockConflictReview(
                workingCopy: workingCopy, entries: conflicts,
                excludedSelectionCount: candidates.count - conflicts.count
            ),
            finderClaim: finderClaim
        )
        isPresentingResolveConfirmation = true
    }

    func conflictDiff(for entry: SvnDockStatusEntry, in review: SvnDockConflictReview) async throws -> String {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard pendingResolve?.review.id == review.id,
              review.entries.contains(where: { $0.id == entry.id && $0.relativePath == entry.relativePath }),
              workspace.workingCopies.contains(where: { $0.id == review.workingCopy.id && $0.rootURL == review.workingCopy.rootURL }) else {
            throw SvnDockServiceError.unavailable("冲突审阅范围已变化，请重新打开。")
        }
        return try await workspace.service.diff(relativePath: entry.relativePath, in: review.workingCopy)
    }

    func cancelResolveConfirmation() {
        let finderClaim = pendingResolve?.finderClaim
        pendingResolve = nil
        isPresentingResolveConfirmation = false
        workspace.finalizeAwaitingFinderClaim(finderClaim, outcome: .cancelled)
    }

    func confirmResolve(
        using resolution: SvnDockConflictResolution,
        reviewed: Bool = false,
        reviewID: UUID? = nil,
        selectedEntryIDs: Set<String>? = nil
    ) {
        guard reviewed, let request = pendingResolve,
              reviewID == request.review.id,
              !workspace.operations.isMutating(request.workingCopy.id) else { return }
        let selectedIDs = selectedEntryIDs ?? Set(request.review.entries.map(\.id))
        let selectedEntries = request.review.entries.filter { selectedIDs.contains($0.id) }
        guard !selectedEntries.isEmpty, selectedEntries.count == selectedIDs.count,
              resolution == .working || selectedIDs.isSubset(of: request.review.replaceableEntryIDs) else { return }
        guard workspace.workingCopies.contains(where: {
            $0.id == request.workingCopy.id && $0.rootURL == request.workingCopy.rootURL
        }) else {
            cancelResolveConfirmation()
            present(SvnDockServiceError.unavailable("该工作副本已不在登记列表中，请重新选择。"), title: "无法解决冲突")
            return
        }

        let selectedRequest = PendingResolve(
            review: SvnDockConflictReview(
                workingCopy: request.workingCopy, entries: selectedEntries,
                excludedSelectionCount: request.review.excludedSelectionCount
            ),
            finderClaim: request.finderClaim
        )
        pendingResolve = nil
        workspace.invalidateRemoteStatus(for: request.workingCopy.id)
        workspace.invalidateHistory(for: request.workingCopy.id)
        setManualOperation(SvnDockOperationState(
            kind: .resolving,
            detail: selectedRequest.displayName
        ), for: selectedRequest.workingCopy.id)
        isPresentingResolveConfirmation = false

        Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            await self?.executeConfirmedResolve(selectedRequest, resolution: resolution)
        }
    }

    func executeConfirmedResolve(_ request: PendingResolve, resolution: SvnDockConflictResolution) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        await workspace.operations.runCancellable(for: [request.workingCopy.id]) { [self] in
            await SvnDockOperationContext.$workingCopyID.withValue(request.workingCopy.id) {
                await executeConfirmedResolveBody(request, resolution: resolution)
            }
        }
    }

    func executeConfirmedResolveBody(
        _ request: PendingResolve,
        resolution: SvnDockConflictResolution
    ) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let startedAt = Date()
        let executingClaim: FinderCommandClaim?
        do {
            executingClaim = try await workspace.markFinderClaimExecuting(request.finderClaim)
        } catch {
            if let finderClaim = request.finderClaim {
                _ = await workspace.acknowledgeFinderClaim(finderClaim, outcome: .rejected)
            }
            workspace.activeOperation = nil
            present(error, title: "无法开始 Finder 冲突处理")
            await workspace.processPendingFinderCommands()
            return
        }

        var succeeded = false
        var resolutionError: Error?
        do {
            try Task.checkCancellation()
            try await workspace.service.resolve(
                relativePaths: request.relativePaths,
                using: resolution,
                in: request.workingCopy
            )
            succeeded = true
        } catch is CancellationError {
            resolutionError = CancellationError()
            // A conflict strategy is never retried without fresh confirmation.
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
        } catch {
            resolutionError = error
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
            present(error, title: operationFailureTitle(for: .resolving))
        }

        if succeeded, Task.isCancelled {
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
        } else if succeeded, let executingClaim {
            _ = await workspace.acknowledgeFinderClaim(executingClaim, outcome: .completed)
        }
        let outcome: SvnDockOperationRecord.Outcome
        let summary: String
        if succeeded, !Task.isCancelled {
            outcome = .success
            summary = "已核实 \(request.relativePaths.count) 项冲突标记清除；如有本地变更仍需提交"
        } else if let verification = resolutionError as? SvnDockResolveVerificationError,
                  case .remainingConflicts(let paths) = verification {
            outcome = .failure
            summary = "处理后仍有 \(paths.count) 项冲突，请刷新检查"
        } else if resolutionError is SVNCommandBuilderError {
            outcome = .failure
            summary = "冲突处理未开始，请检查所选范围"
        } else if let serviceError = resolutionError as? SvnDockServiceError,
                  case .noConflictedFiles = serviceError {
            outcome = .failure
            summary = "所选冲突状态已变化，请刷新检查"
        } else {
            outcome = .uncertain
            summary = "冲突处理结果待确认，请刷新检查"
        }
        recordOperation(.init(
            workingCopy: request.workingCopy, actionTitle: "解决冲突", startedAt: startedAt,
            outcome: outcome, summary: summary,
            detail: "策略：\(resolution.displayName)\n范围：\n\(request.relativePaths.joined(separator: "\n"))"
                + (resolutionError.map { "\n" + $0.localizedDescription } ?? "")
                + (outcome == .uncertain ? "\n当前文件或冲突标记可能已改变。请先刷新核实，再决定后续操作；未自动重试。" : "")
        ))
        workspace.activeOperation = nil
        if !Task.isCancelled, workspace.selectedWorkingCopyID == request.workingCopy.id {
            // Even a failed multi-path command can have changed some paths.
            // Refresh behind the error alert without waiting for its dismissal.
            await workspace.reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
            if workspace.statusFilter == .conflicts {
                workspace.selectedEntryIDs = Set(workspace.entries.first(where: { $0.status == .conflicted }).map { [$0.id] } ?? [])
            }
        }
        await workspace.processPendingFinderCommands()
    }

    func requestIgnoreRemoval(for entry: SvnDockStatusEntry) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard !workspace.isInteractionBlocked, !workspace.isLoadingIgnoredEntries,
              let workingCopy = workspace.selectedWorkingCopy,
              let currentEntry = workspace.ignoredEntryIndex[entry.id],
              currentEntry.workingCopyID == workingCopy.id else { return }
        let token = workspace.operations.begin(.refreshing, detail: "正在核对忽略规则…", for: [workingCopy.id])
        defer { workspace.operations.finish(token) }
        do {
            let plan = try await workspace.service.prepareIgnoreRemoval(for: currentEntry, in: workingCopy)
            try Task.checkCancellation()
            guard workspace.selectedWorkingCopyID == workingCopy.id,
                  workspace.ignoredEntryIndex[entry.id] != nil else {
                return
            }
            pendingIgnoreRemoval = PendingIgnoreRemoval(workingCopy: workingCopy, plan: plan)
            isPresentingIgnoreRemovalConfirmation = true
        } catch {
            if workspace.selectedWorkingCopyID == workingCopy.id, !(error is CancellationError) {
                present(error, title: "无法取消忽略")
            }
        }
        await workspace.processPendingFinderCommands()
    }

    func cancelIgnoreRemoval() {
        pendingIgnoreRemoval = nil
        isPresentingIgnoreRemovalConfirmation = false
        workspace.presentations.completeDismissal(.ignoreRemoval)
    }

    func confirmIgnoreRemoval() {
        guard let request = pendingIgnoreRemoval, !workspace.operations.isMutating(request.workingCopy.id),
              workspace.selectedWorkingCopyID == request.workingCopy.id else {
            cancelIgnoreRemoval()
            return
        }
        pendingIgnoreRemoval = nil
        setManualOperation(SvnDockOperationState(kind: .unignoring, detail: request.plan.targetRelativePath), for: request.workingCopy.id)
        isPresentingIgnoreRemovalConfirmation = false
        Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            await self?.executeIgnoreRemoval(request)
        }
    }

    func executeIgnoreRemoval(_ request: PendingIgnoreRemoval) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        await workspace.operations.runCancellable(for: [request.workingCopy.id]) { [self] in
            await SvnDockOperationContext.$workingCopyID.withValue(request.workingCopy.id) {
                await executeIgnoreRemovalBody(request)
            }
        }
    }

    func executeIgnoreRemovalBody(_ request: PendingIgnoreRemoval) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let startedAt = Date()
        var removalError: Error?
        do {
            try Task.checkCancellation()
            try await workspace.service.removeIgnoreRule(request.plan, in: request.workingCopy)
        } catch {
            removalError = error
            present(error, title: "取消忽略未完成")
        }
        recordOperation(.init(
            workingCopy: request.workingCopy, actionTitle: "取消忽略", startedAt: startedAt,
            outcome: removalError == nil ? .success : .uncertain,
            summary: removalError == nil ? "已取消忽略，父目录属性变更需要提交" : "请刷新核对忽略规则和文件状态",
            detail: "项目：\(request.plan.targetRelativePath)\n规则：\(request.plan.patterns.joined(separator: "、"))"
                + (removalError.map { "\n" + $0.localizedDescription } ?? "")
        ))
        workspace.activeOperation = nil
        if workspace.selectedWorkingCopyID == request.workingCopy.id {
            await workspace.reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
            if removalError == nil, workspace.selectedWorkingCopyID == request.workingCopy.id {
                workspace.searchQuery = ""
                workspace.statusFilter = .unversioned
                if let restored = workspace.entries.first(where: { $0.relativePath == request.plan.targetRelativePath }),
                   restored.status == .unversioned {
                    workspace.selectedEntryIDs = [restored.id]
                }
            }
        }
        await workspace.processPendingFinderCommands()
    }

    func requestIgnoreRecommendations() {
        guard !workspace.isInteractionBlocked, let workingCopy = workspace.selectedWorkingCopy else { return }
        ignoreRecommendationWorkingCopy = workingCopy
        isPresentingIgnoreRecommendations = true
    }

    func prepareIgnoreRecommendations(in workingCopy: SvnDockWorkingCopy) async throws -> SvnDockIgnoreRecommendationPlan {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard !workspace.isSelectedWorkingCopyMutating, workingCopy.id == workspace.selectedWorkingCopyID else { throw CancellationError() }
        let plan = try await workspace.service.prepareIgnoreRecommendations(in: workingCopy)
        try Task.checkCancellation()
        guard workingCopy.id == workspace.selectedWorkingCopyID, isPresentingIgnoreRecommendations else { throw CancellationError() }
        return plan
    }

    func confirmIgnoreRecommendations(_ plan: SvnDockIgnoreRecommendationPlan, selectedIDs: Set<String>) {
        guard isPresentingIgnoreRecommendations, !workspace.isSelectedWorkingCopyMutating,
              plan.workingCopy.id == workspace.selectedWorkingCopyID,
              !selectedIDs.isEmpty, selectedIDs.isSubset(of: Set(plan.items.map(\.id))) else { return }
        setManualOperation(.init(kind: .ignoring, detail: "添加 \(selectedIDs.count) 项推荐忽略规则"), for: plan.workingCopy.id)
        isPresentingIgnoreRecommendations = false
        Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            guard let self else { return }
            let retainedWorkspace = workspace
            defer { withExtendedLifetime(retainedWorkspace) {} }
            await workspace.operations.runCancellable(for: [plan.workingCopy.id]) { [self] in
                await SvnDockOperationContext.$workingCopyID.withValue(plan.workingCopy.id) {
                    let start = Date()
                    var failure: Error?
                    do { try await workspace.service.applyIgnoreRecommendations(plan, selectedIDs: selectedIDs) }
                    catch { failure = error }
                    let verification = await refreshAfterMutation(in: plan.workingCopy, operationTitle: "添加忽略规则")
                    let outcome: SvnDockOperationRecord.Outcome = verification != nil || failure is CancellationError
                        ? .uncertain : failure == nil ? .success : .failure
                    let detail = [failure?.localizedDescription, verification].compactMap { $0 }.joined(separator: "\n")
                    recordOperation(.init(workingCopy: plan.workingCopy, actionTitle: "添加推荐忽略项", startedAt: start,
                        outcome: outcome,
                        summary: outcome == .success ? "已添加 \(selectedIDs.count) 项规则，文件保留在本地，待提交属性变更"
                            : "部分目录可能已经更新，请检查当前状态；未自动重试",
                        detail: detail.isEmpty ? nil : detail))
                    if !detail.isEmpty {
                        presentedError = .init(title: "推荐忽略项结果需要检查", message: detail)
                    }
                    workspace.activeOperation = nil
                    await workspace.processPendingFinderCommands()
                }
            }
        }
    }

    func requestIgnoreConfirmation(
        for entry: SvnDockStatusEntry,
        mode: SvnDockIgnoreMode,
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        let selection = StatusActionSelection.context(for: entry, selectedEntries: workspace.selectedEntries)
        requestIgnoreConfirmation(
            for: mode == .name ? selection.ignorableEntries : selection.extensionIgnorableEntries,
            mode: mode, allowDuringFinderRouting: allowDuringFinderRouting, finderClaim: finderClaim
        )
    }

    func requestIgnoreConfirmation(
        for entries: [SvnDockStatusEntry],
        mode: SvnDockIgnoreMode,
        allowDuringFinderRouting: Bool = false,
        finderClaim: FinderCommandClaim? = nil
    ) {
        guard allowDuringFinderRouting || !workspace.isInteractionBlocked else { return }
        guard let workingCopy = workspace.selectedWorkingCopy, !entries.isEmpty else { return }
        do {
            let currentEntries = try entries.map { entry in
                guard entry.workingCopyID == workingCopy.id,
                      let current = workspace.statusEntry(withID: entry.id), current.status == .unversioned else {
                    throw SvnDockServiceError.invalidIgnoreTarget("所选项目已经不再是未纳管状态，请刷新后重试。")
                }
                return current
            }
            // Ignoring a selected directory already covers its descendants.
            // Writing a child's ignore property would add that parent to SVN
            // and undo the intended effect of ignoring the directory itself.
            let directories = Set(currentEntries.filter { $0.nodeKind == .directory }.map(\.relativePath))
            let targets = currentEntries.filter { entry in
                guard mode == .name else { return true }
                var parent = (entry.relativePath as NSString).deletingLastPathComponent
                while !parent.isEmpty {
                    if directories.contains(parent) { return false }
                    parent = (parent as NSString).deletingLastPathComponent
                }
                return true
            }
            let rules = try targets.map { try makeIgnoreRule(for: $0, mode: mode) }
            let preview = rules.prefix(10).map { "\($0.targetRelativePath) → \($0.parentRelativePath) / \($0.pattern)" }.joined(separator: "\n")
            let remaining = rules.count > 10 ? "\n另有 \(rules.count - 10) 项" : ""
            pendingIgnore = PendingIgnore(
                workingCopy: workingCopy, rules: rules,
                message: "工作副本：\(workingCopy.name)\n将按\(mode == .name ? "名称" : "扩展名")忽略 \(currentEntries.count) 项，生成 \(rules.count) 条规则：\n\(preview)\(remaining)\n\n规则写入各自父目录的 svn:ignore 属性；文件保留在本地。按名称忽略目录会包含其子项。扩展名规则会匹配同目录下所有同类文件。需要提交属性变更后才能与团队共享。",
                finderClaim: finderClaim
            )
            isPresentingIgnoreConfirmation = true
        } catch {
            present(error, title: "无法添加忽略规则")
        }
    }

    func cancelIgnoreConfirmation() {
        let finderClaim = pendingIgnore?.finderClaim
        pendingIgnore = nil
        isPresentingIgnoreConfirmation = false
        workspace.presentations.completeDismissal(.ignore)
        workspace.finalizeAwaitingFinderClaim(finderClaim, outcome: .cancelled)
    }

    func confirmIgnore() {
        guard let request = pendingIgnore, !workspace.operations.isMutating(request.workingCopy.id) else {
            cancelIgnoreConfirmation()
            return
        }

        pendingIgnore = nil
        setManualOperation(SvnDockOperationState(
            kind: .ignoring,
            detail: request.rules.first?.pattern
        ), for: request.workingCopy.id)
        isPresentingIgnoreConfirmation = false

        Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            await self?.executeConfirmedIgnore(request)
        }
    }

    func executeConfirmedIgnore(_ request: PendingIgnore) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        await workspace.operations.runCancellable(for: [request.workingCopy.id]) { [self] in
            await SvnDockOperationContext.$workingCopyID.withValue(request.workingCopy.id) {
                await executeConfirmedIgnoreBody(request)
            }
        }
    }

    func executeConfirmedIgnoreBody(_ request: PendingIgnore) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let executingClaim: FinderCommandClaim?
        do {
            executingClaim = try await workspace.markFinderClaimExecuting(request.finderClaim)
        } catch {
            if let finderClaim = request.finderClaim {
                _ = await workspace.acknowledgeFinderClaim(finderClaim, outcome: .rejected)
            }
            workspace.activeOperation = nil
            present(error, title: "无法开始 Finder 忽略操作")
            await workspace.processPendingFinderCommands()
            return
        }

        var succeeded = false
        do {
            try Task.checkCancellation()
            try await workspace.service.addIgnoreRules(request.rules, in: request.workingCopy)
            succeeded = true
        } catch is CancellationError {
            // Ignore mutations are not retried without another confirmation.
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
        } catch {
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
            present(
                error,
                title: "添加忽略规则失败（部分目录可能已经更新）"
            )
        }

        if succeeded, Task.isCancelled {
            if let executingClaim {
                await workspace.quarantineExecutedFinderClaim(executingClaim)
            }
        } else if succeeded, let executingClaim {
            _ = await workspace.acknowledgeFinderClaim(executingClaim, outcome: .completed)
        }
        workspace.activeOperation = nil
        if workspace.selectedWorkingCopyID == request.workingCopy.id {
            // Refresh even after failure because a multi-directory property
            // update can only provide best-effort partial completion.
            await workspace.reloadSelectedWorkingCopy(allowDuringFinderRouting: true)
        }
        await workspace.processPendingFinderCommands()
    }

    func makeIgnoreRule(
        for entry: SvnDockStatusEntry,
        mode: SvnDockIgnoreMode
    ) throws -> SvnDockIgnoreRule {
        guard entry.relativePath != "." else {
            throw SvnDockServiceError.invalidIgnoreTarget("不能忽略工作副本根目录。")
        }

        let path = entry.relativePath as NSString
        let parent = path.deletingLastPathComponent
        let name = path.lastPathComponent
        let pattern: String

        switch mode {
        case .name:
            pattern = name
        case .fileExtension:
            guard entry.nodeKind == .file else {
                throw SvnDockServiceError.invalidIgnoreTarget("只有文件可以按扩展名忽略。")
            }
            let fileExtension = path.pathExtension
            guard !fileExtension.isEmpty else {
                throw SvnDockServiceError.invalidIgnoreTarget("这个文件没有可用于忽略的扩展名。")
            }
            pattern = "*.\(fileExtension)"
        }

        let literalComponent = mode == .name ? pattern : path.pathExtension
        let unsafeCharacters = CharacterSet(charactersIn: "*?[]\\\n\r\0")
        guard !literalComponent.isEmpty,
              literalComponent.rangeOfCharacter(from: unsafeCharacters) == nil else {
            throw SvnDockServiceError.invalidIgnoreTarget(
                "名称包含 SVN 通配符或控制字符，无法安全生成忽略规则。"
            )
        }

        return SvnDockIgnoreRule(
            targetRelativePath: entry.relativePath,
            parentRelativePath: parent.isEmpty ? "." : parent,
            pattern: pattern,
            mode: mode
        )
    }

    @discardableResult
    func cleanupSelectedWorkingCopy(
        allowDuringFinderRouting: Bool = false
    ) async -> Bool {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        if !allowDuringFinderRouting,
           !(await workspace.waitForFinderRoutingToFinish()) {
            return false
        }
        guard let workingCopy = workspace.selectedWorkingCopy else { return false }
        let succeeded = await perform(
            kind: .cleaning,
            detail: workingCopy.name,
            allowDuringFinderRouting: allowDuringFinderRouting
        ) { [self] in
            try await workspace.service.cleanup(workingCopy: workingCopy)
        }
        await workspace.reloadSelectedWorkingCopy(
            allowDuringFinderRouting: allowDuringFinderRouting
        )
        return succeeded
    }

    @discardableResult
    func perform(
        kind: SvnDockOperationKind,
        detail: String? = nil,
        workingCopyIDs: Set<UUID>? = nil,
        allowDuringFinderRouting: Bool = false,
        operation: @escaping @MainActor () async throws -> Void
    ) async -> Bool {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let ids = workingCopyIDs ?? (kind == .loading ? [] : Set(workspace.selectedWorkingCopyID.map { [$0] } ?? []))
        do {
            try await workspace.interactionGate.wait { [self] in
                let available = ids.isEmpty ? !workspace.operations.hasAnyMutation
                    : ids.allSatisfy { !workspace.operations.isMutating($0) }
                return available && (allowDuringFinderRouting
                    || (workspace.activeFinderCommandID == nil && !workspace.hasBlockingPresentation))
            }
        } catch { return false }
        let token = workspace.operations.begin(kind, detail: detail, for: ids)
        if kind.isMutation, ids.isEmpty || workspace.selectedWorkingCopyID.map(ids.contains) == true {
            workspace.cancelDifferenceClassification(clearResults: true)
            workspace.rebuildStatusPresentation(resetLimit: false, debounce: false)
        }
        defer {
            workspace.operations.finish(token)
            workspace.startDifferenceClassificationIfNeeded()
        }
        return await workspace.operations.runCancellable(for: ids) { [self] in
            do {
                try Task.checkCancellation()
                try await operation()
                return true
            } catch is CancellationError {
                return false
            } catch {
                present(error, title: operationFailureTitle(for: kind))
                return false
            }
        }
    }

    func present(_ error: Error, title: String) {
        presentedError = SvnDockUserFacingError(title: title, message: error.localizedDescription)
    }

    func operationFailureTitle(for kind: SvnDockOperationKind) -> String {
        switch kind {
        case .loading: "载入失败"
        case .refreshing: "刷新失败"
        case .checkingRemote: "检查服务器失败"
        case .checkingOut: "检出失败"
        case .updating: "更新失败"
        case .committing: "提交失败"
        case .adding: "添加失败"
        case .unschedulingAdd: "取消添加失败"
        case .deleting: "标记删除失败"
        case .reverting: "还原失败"
        case .cleaning: "清理失败"
        case .resolving: "解决冲突失败"
        case .ignoring: "添加忽略规则失败"
        case .unignoring: "取消忽略失败"
        }
    }

    func requestFileRestore(for entry: SvnDockStatusEntry, allowDuringFinderRouting: Bool = false,
                            finderClaim: FinderCommandClaim? = nil) {
        guard allowDuringFinderRouting || !workspace.isInteractionBlocked else { return }
        guard let copy = workspace.selectedWorkingCopy, entry.workingCopyID == copy.id,
              entry.nodeKind == .file, entry.status == .clean else {
            present(SvnDockServiceError.unavailable("请选择本地存在且没有未提交修改的已纳管文件。请先提交或另行保存修改。"), title: "无法还原历史版本")
            return
        }
        pendingFileRestore = .init(workingCopy: copy, entry: entry, finderClaim: finderClaim)
        isPresentingFileRestore = true
    }

    func prepareFileRestore(requestID: UUID, beforeRevision: Int) async throws -> SvnDockFileRestorePlan {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        guard let request = pendingFileRestore, request.id == requestID, isPresentingFileRestore else {
            throw CancellationError()
        }
        let plan = try await workspace.service.prepareFileRestore(relativePath: request.entry.relativePath,
            beforeRevision: beforeRevision, in: request.workingCopy)
        try Task.checkCancellation()
        guard pendingFileRestore?.id == requestID, isPresentingFileRestore else { throw CancellationError() }
        return plan
    }

    func cancelFileRestore() {
        let claim = pendingFileRestore?.finderClaim
        pendingFileRestore = nil
        isPresentingFileRestore = false
        workspace.finalizeAwaitingFinderClaim(claim, outcome: .cancelled)
    }

    func confirmFileRestore(_ plan: SvnDockFileRestorePlan, requestID: UUID) {
        guard let request = pendingFileRestore, request.id == requestID, isPresentingFileRestore,
              plan.workingCopy == request.workingCopy, plan.relativePath == request.entry.relativePath,
              !workspace.isSelectedWorkingCopyMutating else { return }
        setManualOperation(.init(kind: .reverting, detail: "\(plan.relativePath) → r\(plan.targetRevision)"), for: plan.workingCopy.id)
        pendingFileRestore = nil
        isPresentingFileRestore = false
        Task { [weak self, weak workspace = workspace] in
            guard let workspace else { return }
            defer { withExtendedLifetime(workspace) {} }
            await self?.executeFileRestore(plan, finderClaim: request.finderClaim)
        }
    }

    func executeFileRestore(_ plan: SvnDockFileRestorePlan, finderClaim: FinderCommandClaim?) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        await workspace.operations.runCancellable(for: [plan.workingCopy.id]) { [self] in
            await SvnDockOperationContext.$workingCopyID.withValue(plan.workingCopy.id) {
                await executeFileRestoreBody(plan, finderClaim: finderClaim)
            }
        }
    }

    func executeFileRestoreBody(_ plan: SvnDockFileRestorePlan, finderClaim: FinderCommandClaim?) async {
        let retainedWorkspace = workspace
        defer { withExtendedLifetime(retainedWorkspace) {} }
        let startedAt = Date()
        let executingClaim: FinderCommandClaim?
        do { executingClaim = try await workspace.markFinderClaimExecuting(finderClaim) }
        catch {
            if let finderClaim { _ = await workspace.acknowledgeFinderClaim(finderClaim, outcome: .rejected) }
            workspace.activeOperation = nil
            present(error, title: "无法开始历史还原")
            await workspace.processPendingFinderCommands()
            return
        }
        var failure: Error?
        do { try await workspace.service.restoreFile(plan) }
        catch { failure = error }
        if let executingClaim {
            if failure != nil || Task.isCancelled { await workspace.quarantineExecutedFinderClaim(executingClaim) }
            else { _ = await workspace.acknowledgeFinderClaim(executingClaim, outcome: .completed) }
        }
        let verification = await refreshAfterMutation(in: plan.workingCopy, operationTitle: "历史还原")
        let outcome: SvnDockOperationRecord.Outcome = verification != nil || failure is CancellationError || Task.isCancelled
            ? .uncertain : failure == nil ? .success : .failure
        let detail = [failure?.localizedDescription, verification].compactMap { $0 }.joined(separator: "\n")
        recordOperation(.init(workingCopy: plan.workingCopy, actionTitle: "还原至 r\(plan.beforeRevision) 前",
            startedAt: startedAt, outcome: outcome,
            summary: outcome == .success ? "\(plan.relativePath) 已还原至 r\(plan.targetRevision)，请检查差异后提交"
                : "历史还原未确认完成，请检查文件状态；未自动重试", detail: detail.isEmpty ? nil : detail))
        if !detail.isEmpty { presentedError = .init(title: "历史还原结果需要检查", message: detail) }
        workspace.activeOperation = nil
        if workspace.selectedWorkingCopyID == plan.workingCopy.id {
            workspace.inspectorTab = .diff
            await workspace.loadDiffForSelection(allowDuringFinderRouting: true)
        }
        await workspace.processPendingFinderCommands()
    }
}
