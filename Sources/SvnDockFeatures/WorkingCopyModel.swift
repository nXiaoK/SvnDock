import Foundation
import Observation
import SvnDockShared

@MainActor
@Observable
public final class WorkingCopyModel: Identifiable {
    public enum Mode: String, CaseIterable, Codable, Sendable { case changes, history }

    public let id: UUID
    public let name: String
    public let localPath: String
    public let changes: ChangesModel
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

    private let reader: any IncomingReading
    private let store: WorkingCopyStateStore
    private let activity: CopyActivity
    private let incomingTask = LatestTask()
    private let saveTask = LatestTask()
    private let draftSaveTask = LatestTask()
    private var persistedDraft: CommitDraft
    private var selected = false

    init(restored: RestoredCopy, reader: any CopyReader, store: WorkingCopyStateStore, slots: RefreshSlots,
         activity: CopyActivity) {
        id = restored.registration.id
        name = restored.registration.name
        localPath = restored.registration.path
        mode = restored.state.mode
        incoming = restored.state.incoming
        persistedDraft = restored.state.draft ?? .init()
        changes = ChangesModel(restored: restored, reader: reader, slots: slots, activity: activity)
        self.reader = reader
        self.store = store
        self.activity = activity
        changes.onStateChanged = { [weak self] in self?.saveState() }
        changes.onDraftChanged = { [weak self] in self?.saveDraftAfterDebounce() }
        changes.onRefreshFinished = { [weak self] result in self?.operationFinished(.refresh, result: result) }
        changes.compare.onFinished = { [weak self] action, path, result in
            self?.operationFinished(action, path: path, result: result)
        }
    }

    public func setMode(_ mode: Mode) {
        guard self.mode != mode else { return }
        self.mode = mode
        changes.setComparisonActive(selected && mode == .changes)
        saveState()
    }

    func setSelected(_ selected: Bool, comparisonOptions: ComparisonOptions) {
        self.selected = selected
        if selected { changes.compare.apply(comparisonOptions) }
        changes.setComparisonActive(selected && mode == .changes)
    }

    public func refresh() async {
        await changes.refresh().value
        await waitForSavedState()
    }

    public func requestRefresh() { changes.refresh() }

    @discardableResult
    public func checkServer() -> Task<Void, Never> {
        isCheckingServer = true
        return incomingTask.start { [weak self] in await self?.readIncoming() }
    }

    func refreshIfStale(at date: Date = .now) {
        guard !isRefreshing, lastRefreshed.map({ date.timeIntervalSince($0) > 15 }) ?? true else { return }
        requestRefresh()
    }

    public func dismissIssue(_ issue: CopyIssue) { issues.removeAll { $0.id == issue.id } }

    @discardableResult
    public func retry(_ issue: CopyIssue, receivePatch: (@MainActor (String) -> Void)? = nil) -> Task<Void, Never>? {
        guard issue.recovery == .retry, issues.contains(where: { $0.id == issue.id }) else { return nil }
        dismissIssue(issue)
        switch issue.action {
        case .refresh: return changes.refresh()
        case .checkServer: return checkServer()
        case .compare, .copyPatch:
            guard let path = issue.path else { return nil }
            setMode(.changes)
            if changes.selection != [path] { changes.setSelection([path]) }
            guard changes.selection == [path] else { return nil }
            if issue.action == .compare { return changes.compare.retry() }
            if let receivePatch { changes.compare.copyPatch(receivePatch) }
            return nil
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

    private func readIncoming() async {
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
            operationFinished(.checkServer, result: .failure(error))
        }
    }

    private func operationFinished(_ action: ActivityAction, path: ChangePath? = nil, result: Result<Void, any Error>) {
        switch result {
        case .success:
            if issues.contains(where: { $0.action == action && $0.path == path }) {
                issues.removeAll { $0.action == action && $0.path == path }
            }
        case .failure(let error):
            guard let issue = CopyIssue(error: error, action: action, path: path,
                                        conflictCount: counts?.conflicts ?? 0) else { return }
            issues.removeAll { $0.action == action && $0.path == path && $0.reason == issue.reason }
            issues.insert(issue, at: 0)
        }
    }

    private func saveState() {
        let state = WorkingCopyState(path: localPath, snapshot: changes.cached, mode: mode, incoming: incoming,
                                     changes: changes.savedOptions, draft: persistedDraft)
        saveTask.start { [store, id] in try? await store.save(state, id: id) }
    }
}
