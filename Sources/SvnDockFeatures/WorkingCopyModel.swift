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

    private let reader: any IncomingReading
    private let store: WorkingCopyStateStore
    private let incomingTask = LatestTask()
    private let saveTask = LatestTask()
    private var selected = false

    init(restored: RestoredCopy, reader: any CopyReader, store: WorkingCopyStateStore, slots: RefreshSlots) {
        id = restored.registration.id
        name = restored.registration.name
        localPath = restored.registration.path
        mode = restored.state.mode
        incoming = restored.state.incoming
        changes = ChangesModel(restored: restored, reader: reader, slots: slots)
        self.reader = reader
        self.store = store
        changes.onStateChanged = { [weak self] in self?.saveState() }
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

    func refreshIfStale() {
        guard !isRefreshing, lastRefreshed.map({ Date.now.timeIntervalSince($0) > 15 }) ?? true else { return }
        requestRefresh()
    }

    func waitForSavedState() async { await saveTask.wait() }

    private func readIncoming() async {
        defer { if !Task.isCancelled { isCheckingServer = false } }

        guard let incoming = try? await reader.readIncoming(), !Task.isCancelled else { return }
        self.incoming = incoming
        saveState()
        await waitForSavedState()
    }

    private func saveState() {
        let state = WorkingCopyState(path: localPath, snapshot: changes.cached, mode: mode, incoming: incoming,
                                     changes: changes.savedOptions)
        saveTask.start { [store, id] in try? await store.save(state, id: id) }
    }
}
