import Foundation
import Observation
import SvnDockShared
import SvnKit

@MainActor
@Observable
public final class WorkingCopyModel: Identifiable {
    public enum Mode: String, CaseIterable, Codable, Sendable { case changes, history }

    public let id: UUID
    public private(set) var name: String
    public let localPath: String
    public let changes: ChangesModel
    public let history: HistoryModel
    public let updateResults: UpdateResultsModel
    public let conflict: ConflictModel
    public let merge: MergeModel
    public var localURL: URL { URL(fileURLWithPath: localPath, isDirectory: true) }

    public var phase: ChangesModel.Phase { changes.phase }
    public var info: CopyInfo? { changes.info }
    public var counts: CopyCounts? { changes.counts }
    public var lastRefreshed: Date? { changes.lastRefreshed }
    public var isRefreshing: Bool { phase == .refreshing || phase == .classifying }
    public private(set) var mode: Mode
    public private(set) var incoming: IncomingStatus?
    public private(set) var isCheckingServer = false
    public private(set) var issues: [CopyIssue] = []
    public var operation: CopyWriteProgress? { write.progress }
    public var canCommit: Bool {
        isManaged && committer != nil && changes.commitBlock == nil && !hasUnconfirmedDraft
    }
    public var canUpdate: Bool { isManaged && updater != nil && operation == nil }
    public var commitConflictCount: Int {
        guard changes.commitBlock == .nothingChecked, let counts else { return 0 }
        return counts.conflicts
    }
    public var canStopManaging: Bool { isManaged && operation == nil && !merge.isPresented }
    private(set) var isManaged = true
    public private(set) var latestUpdate: CopyUpdateReport?
    public private(set) var lastCommitResult: CommitResult?
    public private(set) var shownCommitSummary: CommitSummary?
    public private(set) var finderPreviewPaths: [ChangePath] = []
    public internal(set) var localConfirmation: LocalCopyConfirmation?
    public internal(set) var ignoreRulesEditor: CopyIgnoreRulesEditor?
    public internal(set) var historyConfirmation: HistoryWriteConfirmation?
    public internal(set) var historyWriteNotice: HistoryWriteNotice?
    public var lineEndingPreview: CommitLineEndingPreview {
        preview.restricted(to: changes.outline.commitScope.lineEndingCandidates)
    }
    public var hasUnconfirmedDraft: Bool {
        guard let unconfirmed else { return false }
        return changes.commitMessage == unconfirmed.originalMessage
            && changes.outline.commitScope.paths == unconfirmed.scope.paths
    }

    private let reader: any IncomingReading
    private let committer: (any Committing)?
    private let updater: (any Updating)?
    let localEditor: (any LocalCopyEditing)?
    let ignoreRules: (any IgnoreRulesEditing)?
    let relocator: (any RepositoryRelocating)?
    let historyWriter: (any HistoryWriting)?
    let conflictWriter: (any ConflictWriting)?
    let upgrader: (any UpgradingWorkingCopy)?
    private let localCommitAuthor: String?
    private let store: WorkingCopyStateStore
    let activity: CopyActivity
    private let incomingTask = LatestTask()
    private let saveTask = LatestTask()
    private let draftSaveTask = LatestTask()
    private let previewTask = LatestTask()
    private let previewSlots: RefreshSlots
    let write = CopyWriteOperation()
    var hunkUndo: UndoToken?
    private var persistedDraft: CommitDraft
    private var selected = false
    private var preview = CommitLineEndingPreview.empty
    @ObservationIgnored private var previewKey: (date: Date?, paths: Set<ChangePath>)?
    @ObservationIgnored private var didRecoverJournal = false
    private var failedCommit: (issue: UUID, intent: CommitIntent)?
    private var failedUpdate: (issue: UUID, revision: Int?)?
    @ObservationIgnored var failedLocalEdit: (issue: UUID, perform: @MainActor () async throws -> Void)?
    @ObservationIgnored var onIssue: ((CopyIssue) -> Void)?
    @ObservationIgnored var onSnapshot: (() async -> Void)?
    @ObservationIgnored var fileRefresh: CopyFileRefresh?
    @ObservationIgnored var nestedFinderRoots: [String] = []
    @ObservationIgnored var onCommitMilestone: ((CommitMilestone, ContinuousClock.Instant) -> Void)?
    let badgePublication = LatestTask()
    private var unconfirmed: CommitIntent?

    private struct CommitIntent: Sendable {
        let request: CommitRequest
        let scope: CommitScope
        let originalMessage: String
        let base: Int
    }

    init(restored: RestoredCopy, reader: any CopyReader, store: WorkingCopyStateStore, slots: RefreshSlots,
         previewSlots: RefreshSlots, activity: CopyActivity, localCommitAuthor: String? = nil, includesFinderStatus: Bool = false) {
        self.previewSlots = previewSlots
        id = restored.registration.id
        name = restored.registration.name
        localPath = restored.registration.path
        mode = restored.state.mode
        incoming = restored.state.incoming
        persistedDraft = restored.state.draft ?? .init()
        changes = ChangesModel(restored: restored, reader: reader, slots: slots, activity: activity,
                               includesFinderStatus: includesFinderStatus)
        conflict = ConflictModel(reader: reader as? any ConflictReading, activity: activity)
        merge = MergeModel(reader: reader as? any MergeReading, activity: activity)
        history = HistoryModel(root: URL(fileURLWithPath: localPath, isDirectory: true),
                               reader: reader as? any HistoryReading, revisionReader: reader as? any RevisionHistoryReading,
                               blameReader: reader as? any BlameReading,
                               preferences: restored.state.history ?? .init(),
                               workingRevision: restored.state.snapshot?.scan.info.revision, activity: activity)
        updateResults = UpdateResultsModel(root: URL(fileURLWithPath: localPath, isDirectory: true), store: store,
                                           activity: activity)
        self.reader = reader
        committer = reader as? any Committing
        updater = reader as? any Updating
        localEditor = reader as? any LocalCopyEditing
        ignoreRules = reader as? any IgnoreRulesEditing
        relocator = reader as? any RepositoryRelocating
        historyWriter = reader as? any HistoryWriting
        conflictWriter = reader as? any ConflictWriting
        upgrader = reader as? any UpgradingWorkingCopy
        self.localCommitAuthor = localCommitAuthor
        self.store = store
        self.activity = activity
        changes.onStateChanged = { [weak self] in self?.saveState() }
        changes.onDraftChanged = { [weak self] in
            guard let self else { return }
            if let failedCommit, let issue = issues.first(where: { $0.id == failedCommit.issue }) {
                dismissIssue(issue)
            }
            saveDraftAfterDebounce()
        }
        changes.onCommitScopeChanged = { [weak self] in self?.refreshLineEndingPreview() }
        changes.onSelectionChanged = { [weak self] in
            self?.dismissOperationDetail()
            self?.finderPreviewPaths = []
        }
        changes.showConflictSelection = { [weak conflict] in conflict?.select($0) }
        changes.canEditDraft = { [weak self] in self?.isManaged == true && self?.operation == nil }
        changes.onRefreshAvailable = { [weak self] in self?.fileRefresh?.resume() }
        changes.onRefreshFinished = { [weak self] result in
            self?.operationFinished(.refresh, result: result)
            self?.history.setWorkingRevision(self?.info?.revision)
            self?.refreshLineEndingPreview()
            if case .success = result { await self?.onSnapshot?() }
        }
        changes.compare.onFinished = { [weak self] action, path, result in
            self?.operationFinished(action, path: path, result: result)
        }
        history.onFinished = { [weak self] action, result in self?.operationFinished(action, result: result) }
        history.detail.onFinished = history.onFinished
        history.blame.onFinished = history.onFinished
        history.onStateChanged = { [weak self] in self?.saveState() }
    }

    public func setMode(_ mode: Mode) {
        guard self.mode != mode else { return }
        self.mode = mode
        changes.setComparisonActive(selected && mode == .changes)
        if selected && mode == .history { history.loadIfNeeded() }
        saveState()
    }

    func setSelected(_ selected: Bool, comparisonOptions: ComparisonOptions) {
        self.selected = selected
        if selected { applyComparisonOptions(comparisonOptions) }
        changes.setComparisonActive(selected && mode == .changes)
        if selected && mode == .history { history.loadIfNeeded() }
    }

    public private(set) var comparisonOptions = ComparisonOptions()

    func applyComparisonOptions(_ options: ComparisonOptions) {
        comparisonOptions = options
        changes.compare.apply(options)
        updateResults.compare.apply(options)
        history.detail.compare.apply(options)
    }

    public func refresh() async {
        guard isManaged else { return }
        if let committer, !didRecoverJournal {
            didRecoverJournal = true
            do {
                for recovery in try await committer.recoverLineEndings() { handleLineEndingRecovery(recovery) }
            } catch {
                operationFinished(.commit, result: .failure(error))
            }
        }
        await changes.refresh().value
        await waitForSavedState()
    }

    public func requestRefresh() {
        guard isManaged else { return }
        changes.refresh()
        if mode == .history { history.refresh() }
    }

    func didRelocateRepository() {
        history.repositoryRelocated(reload: selected && mode == .history)
        invalidateIncoming()
    }

    private func invalidateIncoming() {
        incomingTask.cancel()
        isCheckingServer = false
        incoming = nil
        saveState()
    }

    @discardableResult
    public func checkServer() -> Task<Void, Never> { checkServer(reportingFailure: true) }

    /// A check nobody asked for records its failure in the activity list only.
    func checkServer(reportingFailure: Bool) -> Task<Void, Never> {
        guard isManaged else { return Task {} }
        isCheckingServer = true
        return incomingTask.start { [weak self] in
            guard let self else { return }
            if operation?.action == .update || operation?.action == .restoreSnapshot { await waitForWrite() }
            guard !Task.isCancelled, isManaged else { return }
            await readIncoming(reportingFailure: reportingFailure)
        }
    }

    func refreshIfStale(at date: Date = .now) {
        guard !isRefreshing, lastRefreshed.map({ date.timeIntervalSince($0) > 15 }) ?? true else { return }
        requestRefresh()
    }

    public func dismissIssue(_ issue: CopyIssue) {
        issues.removeAll { $0.id == issue.id }
        if failedCommit?.issue == issue.id { failedCommit = nil }
        if failedLocalEdit?.issue == issue.id { failedLocalEdit = nil }
    }

    public func dismissCommitSummary() { shownCommitSummary = nil }

    @discardableResult
    public func showHistory(at revision: Int? = nil) -> Task<Void, Never>? {
        setMode(.history)
        if let revision { return history.jumpInWorkingCopy(to: revision) }
        return history.showLatest()
    }

    @discardableResult
    public func showFileHistory(_ path: ChangePath, isDirectory: Bool = false, annotate: Bool = false) -> Task<Void, Never>? {
        guard isManaged, history.isAvailable else { return nil }
        setMode(.history)
        return history.openWorkingFile(path, isDirectory: isDirectory, annotate: annotate)
    }

    func revealFinderPaths(_ paths: Set<ChangePath>) {
        setMode(.changes)
        let requested = paths.subtracting([.init(".")])
        changes.setSelection(requested)
        changes.revealFinderSelection()
        if requested != changes.selection {
            finderPreviewPaths = requested.sorted { SharedPath.bytePrecedes($0.value, $1.value) }
        }
    }

    func showFinderHistory(_ path: ChangePath) async -> Bool {
        let kind: CompareTarget.Kind
        if let target = changes.localTarget(at: path), target.kind != .unknown, target.hasBase {
            kind = target.kind
        } else {
            guard let reading = reader as? any ContentReading, let actual = try? await reading.readKind(path),
                  actual != .unknown else { return false }
            kind = actual
        }
        guard let task = showFileHistory(path, isDirectory: kind == .directory) else { return false }
        await task.value
        return true
    }

    public func dismissUpdateResult() { updateResults.show(nil) }

    /// The last update report no longer describes the tree once a snapshot replaces it.
    func forgetUpdateResult() {
        latestUpdate = nil
        dismissUpdateResult()
    }

    private func dismissOperationDetail() {
        dismissCommitSummary()
        dismissUpdateResult()
    }

    public func showUpdateResult(_ report: CopyUpdateReport) {
        setMode(.changes)
        dismissCommitSummary()
        updateResults.show(report)
    }

    public func dismissCommitNotice() {
        if shownCommitSummary == nil { lastCommitResult = nil }
    }

    public func stopWrite() { write.stop() }

    public func waitForCommitOptions() async { await previewTask.wait() }

    func waitForWrite() async {
        while let task = write.task { await task.value }
    }

    public var canManageSparseChildren: Bool { canUpdate && (updater is any SparseManaging) }

    public func loadSparseChildren(at subpath: String? = nil) async throws
        -> (items: [RepositoryChildItem], checkedOut: Set<String>, partial: Set<String>) {
        guard let sparse = updater as? any SparseManaging else {
            throw SparseChildrenError.unsupported
        }
        do {
            let result = try await sparse.listRemoteChildren(at: subpath)
            return (result.entries.map { RepositoryChildItem($0, parentPath: subpath) }, result.checkedOut, result.partial)
        } catch {
            if let issue = CopyIssue(error: error, action: .update) { onIssue?(issue) }
            throw error
        }
    }

    @discardableResult
    public func updateSparseChildren(include: [String], exclude: [String]) -> Task<Void, Never>? {
        guard canManageSparseChildren, let sparse = updater as? any SparseManaging,
              !include.isEmpty || !exclude.isEmpty else { return nil }
        return startWrite(.update) { _ = await self.performSparseUpdate(include: include, exclude: exclude, sparse: sparse) }
    }

    @discardableResult
    public func update(to revision: Int? = nil) -> Task<Void, Never>? {
        guard canUpdate, let updater, revision.map({ $0 >= 0 }) != false else { return nil }
        return startWrite(.update) { _ = await self.performUpdate(to: revision, updater: updater) }
    }

    @discardableResult
    public func commit() -> Task<Void, Never>? {
        guard canCommit, let committer else { return nil }
        let scope = changes.outline.commitScope
        let paths = scope.paths
        guard let expected = try? Dictionary(uniqueKeysWithValues: scope.expected.map {
            (try RelativePath($0.key.value), $0.value)
        }), expected.count == paths.count, !paths.isEmpty else { return nil }
        let message = changes.commitMessage
        let author = info?.repositoryURL?.isFileURL == true ? localCommitAuthor : nil
        let request = CommitRequest(paths: Array(expected.keys), message: message, author: author,
                                    keepRepositoryLineEndings: changes.keepsRepositoryLineEndings, expected: expected)
        let intent = CommitIntent(request: request, scope: scope, originalMessage: message, base: info?.revision ?? 0)
        return startWrite(.commit, total: scope.paths.count) { await self.performCommit(intent, committer: committer) }
    }

    public func canRecover(_ issue: CopyIssue) -> Bool {
        guard issues.contains(where: { $0.id == issue.id }) else { return false }
        switch issue.recovery {
        case .retry: return canResumeIssue(issue)
        case .updateAndRetry: return canResumeIssue(issue) && updater != nil && issue.action == .commit
        case .cleanupAndRetry: return canCleanup && canResumeIssue(issue)
        case .resolveConflicts: return isManaged
        case .editAndRetry: return isManaged && issue.action == .commit && changes.acceptsDraftEdits
        default: return false
        }
    }

    @discardableResult
    public func retry(_ issue: CopyIssue, receivePatch: (@MainActor (String) -> Void)? = nil) -> Task<Void, Never>? {
        guard canRecover(issue) else { return nil }
        switch issue.recovery {
        case .resolveConflicts:
            return showConflicts(preferred: issue.path)
        case .editAndRetry:
            setMode(.changes)
            changes.requestCommitFocus()
            return nil
        case .cleanupAndRetry:
            guard let cleanup = performLocal(.cleanup) else { return nil }
            return Task {
                await cleanup.value
                guard !self.issues.contains(where: { $0.action == .cleanup }) else { return }
                if issue.action != .cleanup { await self.resumeIssue(issue, receivePatch: receivePatch)?.value }
            }
        case .updateAndRetry:
            guard let intent = failedCommit?.intent, let committer, let updater else { return nil }
            dismissIssue(issue)
            return startWrite(.update) {
                if await self.performUpdate(to: nil, updater: updater), self.canRetry(intent) {
                    self.write.prepare(.commit, total: intent.scope.paths.count)
                    await self.performCommit(intent, committer: committer)
                }
            }
        default:
            return resumeIssue(issue, receivePatch: receivePatch)
        }
    }

    func canResumeIssue(_ issue: CopyIssue) -> Bool {
        guard isManaged, issues.contains(where: { $0.id == issue.id }) else { return false }
        switch issue.action {
        case .commit:
            guard canCommit, let failedCommit, failedCommit.issue == issue.id else { return false }
            return matchesDraft(failedCommit.intent)
        case .update: return canUpdate && failedUpdate?.issue == issue.id
        case .compare, .copyPatch: return issue.path != nil
        case .history: return history.canRetryPage
        case .blame: return history.blame.canRetry
        case .revisionDetail, .revisionRange, .historyComparison, .revisionPatch: return history.detail.canRetry(issue.action)
        case .relocate: return canRelocateRepository && failedLocalEdit?.issue == issue.id
        case .reverseRevision, .restoreHistoryFile: return operation == nil && failedLocalEdit?.issue == issue.id
        case .registerCopy, .checkout, .stopManaging, .resolveConflict, .finderCommand, .archiveLegacyData: return false
        default: return true
        }
    }

    func resumeIssue(_ issue: CopyIssue, receivePatch: (@MainActor (String) -> Void)? = nil) -> Task<Void, Never>? {
        guard canResumeIssue(issue) else { return nil }
        let localEdit = failedLocalEdit?.issue == issue.id ? failedLocalEdit?.perform : nil
        if localEdit != nil, operation != nil { return nil }
        dismissIssue(issue)
        switch issue.action {
        case .refresh: return changes.refresh()
        case .checkServer: return checkServer()
        case .readConflict: return conflict.retry()
        case .history: return history.retryPage()
        case .blame: return history.blame.retry()
        case .revisionDetail, .revisionRange, .historyComparison, .revisionPatch: return history.detail.retry(issue.action)
        case .commit: return commit()
        case .update:
            return update(to: failedUpdate?.revision)
        case .compare, .copyPatch:
            guard let path = issue.path else { return nil }
            setMode(.changes)
            if changes.selection != [path] { changes.setSelection([path]) }
            guard changes.selection == [path] else { return nil }
            if issue.action == .compare { return changes.compare.retry() }
            if let receivePatch { changes.compare.copyPatch(receivePatch) }
            return nil
        case .add, .revert, .markDeleted, .restoreMissing, .clearMissingAddition, .ignore, .restoreLineEndings,
             .cleanup, .revertHunk, .undoHunk, .upgrade, .reverseRevision, .restoreHistoryFile, .relocate:
            if let localEdit {
                let retryAuthentication = [.reverseRevision, .restoreHistoryFile, .relocate].contains(issue.action)
                return runLocal(issue.action, path: issue.path, retryAuthentication: retryAuthentication,
                                recoveryRepository: issue.recoveryRepository, perform: localEdit)
            }
            return changes.refresh()
        case .registerCopy, .checkout, .stopManaging, .resolveConflict, .finderCommand, .archiveLegacyData,
             .restoreSnapshot:
            return nil
        }
    }

    public func showConflict(_ path: ChangePath) {
        guard isManaged, changes.isConflicted(path) else { return }
        setMode(.changes)
        changes.revealSection(.conflicts)
        changes.setSelection([path])
    }

    public func openConflictResolution() {
        guard isManaged, changes.selection.count == 1, let path = changes.selection.first, changes.isConflicted(path),
              !merge.isPresented else { return }
        merge.open(path)
    }

    @discardableResult
    public func showConflicts(preferred: ChangePath? = nil) -> Task<Void, Never>? {
        guard isManaged else { return nil }
        if selectConflict(preferred: preferred) { return nil }
        return Task {
            await self.changes.refresh().value
            _ = self.selectConflict(preferred: preferred)
        }
    }

    private func selectConflict(preferred: ChangePath?) -> Bool {
        let current = preferred.flatMap { changes.isConflicted($0) ? $0 : nil }
        guard let path = current ?? changes.conflictPaths.first else { return false }
        showConflict(path)
        return true
    }

    @discardableResult
    public func recheckCommit() -> Task<Void, Never>? {
        guard let unconfirmed, let committer else { return nil }
        return startWrite(.commit, total: unconfirmed.scope.paths.count) {
            await self.confirmCommit(unconfirmed, committer: committer)
        }
    }

    func startWrite(_ action: ActivityAction, total: Int? = nil,
                    run: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
        guard isManaged, operation == nil else { return nil }
        if action == .update || action == .restoreSnapshot { invalidateIncoming() }
        previewTask.cancel()
        previewKey = nil
        return write.start(action, total: total, run: run, didFinish: { [weak self] in
            self?.refreshLineEndingPreview()
            self?.fileRefresh?.resume()
        })
    }

    private func performCommit(_ intent: CommitIntent, committer: any Committing) async {
        guard let progress = operation else { return }
        lastCommitResult = nil
        shownCommitSummary = nil
        failedCommit = nil
        await activity.recordWrite(progress, stop: stopWrite) {
            let outcome = await write.transfer(activity: activity, onLineEndings: handleLineEndingRecovery,
                                               onCommitMilestone: onCommitMilestone) { events in
                await committer.commit(intent.request, events: events)
            }
            switch outcome {
            case .committed(let revision):
                let summary = await completeCommit(intent, revision: revision, verified: false)
                return (.succeeded, .commit(summary))
            case .failed(let error):
                lastCommitResult = .notCommitted(verified: false)
                if error is CancellationError || (error as? SvnError)?.kind == .cancelled { return (.cancelled, nil) }
                if let issue = operationFinished(.commit, result: .failure(error)) {
                    if issue.reason == .changedOnDisk { await changes.refresh().value }
                    else { failedCommit = (issue.id, intent) }
                }
                return (.failed, nil)
            case .uncertain(let error):
                unconfirmed = intent
                return await verifyCommit(intent, committer: committer, cancelled: error.kind == .cancelled)
            }
        }
    }

    private func confirmCommit(_ intent: CommitIntent, committer: any Committing) async {
        write.setStage(.verifyingCommit)
        guard let progress = operation else { return }
        await activity.recordWrite(progress, stop: stopWrite) {
            await verifyCommit(intent, committer: committer, cancelled: false)
        }
    }

    private func verifyCommit(_ intent: CommitIntent, committer: any Committing, cancelled: Bool)
        async -> (ActivityResult, ActivityWriteDetail?) {
        write.setStage(.verifyingCommit, activity: activity)
        switch await committer.verify(intent.request, since: intent.base) {
        case .committed(let revision):
            return (.succeeded, .commit(await completeCommit(intent, revision: revision, verified: true)))
        case .notCommitted:
            unconfirmed = nil
            lastCommitResult = .notCommitted(verified: true)
            return (cancelled ? .cancelled : .failed, nil)
        case .unknown:
            lastCommitResult = .uncertain
            return (.failed, nil)
        }
    }

    private func completeCommit(_ intent: CommitIntent, revision: Int, verified: Bool) async -> CommitSummary {
        if unconfirmed?.request.id == intent.request.id { unconfirmed = nil }
        let summary = CommitSummary(revision: revision, count: intent.scope.count, verified: verified)
        operationFinished(.commit, result: .success(()))
        changes.recordSuccessfulCommit(intent.request.message, submittedFrom: intent.originalMessage)
        write.setStage(.refreshingAfterWrite, activity: activity)
        await changes.refresh().value
        history.didCommit(visible: selected && mode == .history)
        onCommitMilestone?(.refreshFinished, .now)
        await flushDraft()
        onCommitMilestone?(.draftSaved, .now)
        lastCommitResult = .committed(summary)
        dismissUpdateResult()
        shownCommitSummary = summary
        return summary
    }

    private func performSparseUpdate(include: [String], exclude: [String], sparse: any SparseManaging) async -> Bool {
        guard let progress = operation else { return false }
        let id = UUID()
        var updated = false
        await activity.recordWrite(progress, stop: stopWrite) {
            let result: Result<UpdateResult, any Error> = await write.transfer(activity: activity) { events in
                do { return .success(try await sparse.updateSparseChildren(include: include, exclude: exclude, events: events)) }
                catch { return .failure(error) }
            }
            let stopped = operation?.stage == .stopping
            write.setStage(.refreshingAfterWrite, activity: activity)
            _ = operationFinished(.update, result: result.map { _ in () })
            await changes.refresh().value
            switch result {
            case .success(let result):
                let report = await store.saveUpdateResult(result, id: id)
                latestUpdate = report
                updated = !stopped && changes.phase == .idle
                if updated { history.refreshIfLoaded() }
                return (.succeeded, .update(report))
            case .failure(let error):
                if error is CancellationError || (error as? SvnError)?.kind == .cancelled { return (.cancelled, nil) }
                return (.failed, nil)
            }
        }
        await waitForSavedState()
        return updated
    }

    private func performUpdate(to revision: Int?, updater: any Updating) async -> Bool {
        guard let progress = operation else { return false }
        failedUpdate = nil
        let id = UUID()
        let directory = store.updateArchive(id)
        var updated = false
        await activity.recordWrite(progress, snapshot: false, stop: stopWrite) {
            let plan = await write.transfer(activity: activity) { _ in try? await updater.planUpdate(to: revision) }
            // An update that changes no file leaves nothing to restore, so it takes no snapshot.
            if operation?.stage != .stopping, plan?.changesNothing != true {
                await activity.captureSnapshot(progress)
            }
            let result: Result<UpdateResult, any Error> = await write.transfer(activity: activity) { events in
                do {
                    return .success(try await updater.update(to: revision, following: plan, comparisonDirectory: directory,
                                                             events: events))
                } catch { return .failure(error) }
            }
            let stopped = operation?.stage == .stopping
            write.setStage(.refreshingAfterWrite, activity: activity)
            let issue = operationFinished(.update, result: result.map { _ in () })
            await changes.refresh().value
            switch result {
            case .success(let result):
                let report = await store.saveUpdateResult(result, id: id)
                latestUpdate = report
                updated = !stopped && changes.phase == .idle
                if updated, revision == nil, report.revision != nil, !changes.hasIncompleteUpdate,
                   !report.groups.contains(where: { [.skipped, .obstructed, .conflicted].contains($0.action) }) {
                    incoming = IncomingStatus(count: 0, checkedAt: .now)
                    saveState()
                }
                return (.succeeded, .update(report))
            case .failure(let error):
                await store.discardUpdateArchive(id)
                if error is CancellationError || (error as? SvnError)?.kind == .cancelled { return (.cancelled, nil) }
                if let issue { failedUpdate = (issue.id, revision) }
                return (.failed, nil)
            }
        }
        await waitForSavedState()
        return updated
    }

    private func matchesDraft(_ intent: CommitIntent) -> Bool {
        changes.commitMessage == intent.originalMessage
            && changes.keepsRepositoryLineEndings == intent.request.keepRepositoryLineEndings
            && changes.outline.commitScope == intent.scope
    }

    private func canRetry(_ intent: CommitIntent) -> Bool {
        guard let candidates = changes.commitCandidates else { return false }
        let conflicts = candidates.conflicts.intersection(intent.scope.paths)
        guard conflicts.isEmpty, matchesDraft(intent) else {
            let reason: CopyIssue.Reason = conflicts.isEmpty ? .changedOnDisk : .conflicted(max(conflicts.count, counts?.conflicts ?? 0))
            let path = conflicts.min { $0.value.utf8.lexicographicallyPrecedes($1.value.utf8) }
            issues.insert(CopyIssue(action: .commit, reason: reason, path: path), at: 0)
            return false
        }
        return true
    }

    private func handleLineEndingRecovery(_ recovery: LineEndingRecovery) {
        guard recovery.outcome == .backupRetained || recovery.outcome == .deferred else { return }
        issues.insert(CopyIssue(recovery: recovery), at: 0)
    }

    private func refreshLineEndingPreview() {
        guard operation == nil, let committer else { return }
        let paths = changes.outline.commitScope.lineEndingCandidates
        let date = changes.lastRefreshed
        if let previewKey, previewKey.date == date, previewKey.paths == paths { return }
        previewKey = (date, paths)
        if paths.isEmpty {
            previewTask.cancel()
            preview = .empty
            return
        }
        previewTask.start { [weak self, previewSlots] in
            await previewSlots.run { [weak self] in
                let result = try? await committer.previewLineEndings(paths)
                guard !Task.isCancelled else { return }
                self?.preview = result ?? .empty
            }
        }
    }

    func waitForSavedState() async { await saveTask.wait() }

    func flushDraft() async {
        draftSaveTask.cancel()
        saveDraft()
        await waitForSavedState()
    }

    private func saveDraftAfterDebounce() {
        draftSaveTask.start { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.saveDraft()
        }
    }

    private func saveDraft() {
        guard persistedDraft != changes.draft else { return }
        persistedDraft = changes.draft
        saveState()
    }

    private func readIncoming(reportingFailure: Bool) async {
        defer { if !Task.isCancelled { isCheckingServer = false } }

        do {
            let stop = incomingTask.stopper { [weak self] in self?.isCheckingServer = false }
            let incoming = try await activity.perform(.checkServer, stage: .checkingServer, stop: stop) {
                try await reader.readIncoming()
            }
            try Task.checkCancellation()
            self.incoming = incoming
            operationFinished(.checkServer, result: .success(()))
            saveState()
            await waitForSavedState()
        } catch {
            if reportingFailure { operationFinished(.checkServer, result: .failure(error)) }
        }
    }

    @discardableResult
    func operationFinished(_ action: ActivityAction, path: ChangePath? = nil, recoveryRepository: URL? = nil,
                           result: Result<Void, any Error>) -> CopyIssue? {
        guard isManaged else { return nil }
        switch result {
        case .success:
            for previous in issues where previous.action == action && previous.path == path && previous.reason != .lineEndingRecovery {
                dismissIssue(previous)
            }
            return nil
        case .failure(let error):
            guard let issue = CopyIssue(error: error, action: action, path: path,
                                        conflictCount: counts?.conflicts ?? 0, recoveryRepository: recoveryRepository) else { return nil }
            for previous in issues where previous.action == action && previous.path == path && previous.reason != .lineEndingRecovery {
                dismissIssue(previous)
            }
            issues.insert(issue, at: 0)
            onIssue?(issue)
            return issue
        }
    }

    private func saveState() {
        guard isManaged else { return }
        let state = savedState
        saveTask.start { [store, id] in try? await store.save(state, id: id) }
    }

    private var savedState: WorkingCopyState {
        WorkingCopyState(path: localPath, snapshot: changes.cached, mode: mode, incoming: incoming,
                         changes: changes.savedOptions, draft: persistedDraft, history: history.preferences)
    }

    func clearCache() async throws {
        await waitForWrite()
        guard isManaged else { return }
        try await changes.dropCachedSnapshot()
        await flushDraft()
        try await store.save(savedState, id: id)
    }

    func rename(to name: String) { self.name = name }

    func setManaged(_ managed: Bool) {
        isManaged = managed
        if managed {
            saveState()
            fileRefresh?.resume()
        }
    }

    func finishStoppingManagement() async {
        incomingTask.cancel()
        draftSaveTask.cancel()
        previewTask.cancel()
        saveTask.cancel()
        changes.stopRefreshing()
        fileRefresh?.stop()
        badgePublication.cancel()
        history.stop()
        localConfirmation = nil
        ignoreRulesEditor = nil
        historyConfirmation = nil
        hunkUndo = nil
        await saveTask.wait()
        await badgePublication.wait()
    }
}
