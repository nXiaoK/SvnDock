import Foundation
import Observation
import SvnDockShared

@MainActor
@Observable
public final class WorkingCopyModel: Identifiable {
    public enum Mode: String, CaseIterable, Codable, Sendable { case changes, history }
    public enum Phase: Sendable { case idle, refreshing, classifying, failed }

    public let id: UUID
    public let name: String
    public let localPath: String
    public var localURL: URL { URL(fileURLWithPath: localPath, isDirectory: true) }

    public private(set) var phase: Phase = .idle
    public private(set) var info: CopyInfo?
    public private(set) var counts: CopyCounts?
    public private(set) var lastRefreshed: Date?
    public private(set) var mode: Mode
    public var isRefreshing: Bool { phase == .refreshing || phase == .classifying }

    private var state: WorkingCopyState
    private let reader: any StatusReading & ChangeClassifying
    private let store: WorkingCopyStateStore
    private let slots: RefreshSlots
    private let refreshTask = LatestTask()
    private let saveTask = LatestTask()

    init(restored: RestoredCopy, reader: any StatusReading & ChangeClassifying,
         store: WorkingCopyStateStore, slots: RefreshSlots) {
        id = restored.registration.id
        name = restored.registration.name
        localPath = restored.registration.path
        state = restored.state
        mode = restored.state.mode
        info = restored.state.snapshot?.scan.info
        lastRefreshed = restored.state.snapshot?.scan.status.scannedAt
        counts = restored.counts
        self.reader = reader
        self.store = store
        self.slots = slots
    }

    public func setMode(_ mode: Mode) {
        guard self.mode != mode else { return }
        self.mode = mode
        state.mode = mode
        saveState()
    }

    public func refresh() async { await beginRefresh().value }

    func refreshIfStale() {
        guard !isRefreshing, lastRefreshed.map({ Date.now.timeIntervalSince($0) > 15 }) ?? true else { return }
        beginRefresh()
    }

    func waitForSavedState() async { await saveTask.wait() }

    @discardableResult
    private func beginRefresh() -> Task<Void, Never> {
        phase = .refreshing
        return refreshTask.start { [weak self, slots] in
            await slots.run { [weak self] in await self?.readChanges() }
        }
    }

    private func readChanges() async {
        do {
            let scan = try await reader.readStatus(includeIgnored: false)
            try Task.checkCancellation()
            info = scan.info
            phase = .classifying
            let classification = try await reader.classify(scan)
            let snapshot = ClassifiedScan(scan: scan, classification: classification)
            let counts = await Self.summarize(snapshot)
            try Task.checkCancellation()
            state.snapshot = snapshot
            self.counts = counts
            lastRefreshed = scan.status.scannedAt
            phase = .idle
            saveState()
            await waitForSavedState()
        } catch {
            if !Task.isCancelled { phase = .failed }
        }
    }

    @concurrent
    private static func summarize(_ snapshot: ClassifiedScan) async -> CopyCounts { snapshot.counts() }

    private func saveState() {
        saveTask.start { [store, state, id] in
            try? await store.save(state, id: id)
        }
    }
}
