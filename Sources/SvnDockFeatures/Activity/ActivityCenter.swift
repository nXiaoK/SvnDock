import Foundation
import Observation
import SvnDockShared
import SvnKit

public enum ActivityAction: String, Codable, Sendable {
    case refresh, checkServer, compare, copyPatch, commit, update, history, readConflict, resolveConflict
    case revisionDetail, revisionRange, historyComparison, revisionPatch, blame
    case reverseRevision, restoreHistoryFile, restoreSnapshot
    case add, revert, markDeleted, restoreMissing, clearMissingAddition, ignore, restoreLineEndings, cleanup, revertHunk, undoHunk
    case registerCopy, checkout, relocate, stopManaging, upgrade, finderCommand, archiveLegacyData
}
public enum ActivityStage: Equatable, Sendable {
    case readingStatus, classifying, checkingServer, readingFile, comparing, readingPatch, readingHistory, readingBlame
    case preparingCommit, preparingUpdate, preparingCheckout, sendingFiles, updatingFiles, checkingOutFiles, transferring, awaitingServer
    case editingWorkingCopy, stopping, verifyingCommit, refreshingAfterWrite, savingSnapshot
}
public enum ActivityResult: String, Codable, Sendable { case succeeded, failed, cancelled }

public struct ActivityProgress: Identifiable, Sendable {
    public let id: UUID
    public let copyID: UUID
    public let copyName: String
    public let action: ActivityAction
    public let detail: String?
    public let startedAt: Date
    public fileprivate(set) var stage: ActivityStage
    public fileprivate(set) var write: CopyWriteProgress?
}

public struct ActivityCommand: Identifiable, Codable, Sendable {
    public let id: UUID
    public let command: String
    public let arguments: [String]
    public let duration: TimeInterval
    public let exitCode: Int32?
    public let errorCodes: [Int]
    public let outputTail: String

    fileprivate init(_ entry: SvnLogEntry) {
        id = entry.id
        command = entry.command
        arguments = entry.arguments
        duration = entry.duration
        exitCode = entry.exitCode
        errorCodes = entry.codes
        outputTail = [entry.standardOutputTail, entry.standardErrorTail].compactMap { $0 }.joined(separator: "\n")
    }
}

public struct ActivityRecord: Identifiable, Codable, Sendable {
    public let id: UUID
    public let copyID: UUID
    public let copyName: String
    public let action: ActivityAction
    public let detail: String?
    public let finishedAt: Date
    public let duration: TimeInterval
    public let result: ActivityResult
    public let commands: [ActivityCommand]
    public var commit: CommitSummary?
    public var update: CopyUpdateReport?
    public var finderRejection: FinderCommandRejection?
}

enum ActivityWriteDetail: Sendable {
    case commit(CommitSummary), update(CopyUpdateReport)

    var commit: CommitSummary? {
        if case let .commit(summary) = self { return summary }
        return nil
    }

    var update: CopyUpdateReport? {
        if case let .update(report) = self { return report }
        return nil
    }
}

struct ActivitySnapshot: Codable, Sendable {
    var schemaVersion = 1
    var records: [ActivityRecord] = []
    var unread: Set<UUID> = []
}

actor ActivityInvocationLog: SvnLog {
    private let sink: (any SvnLog)?
    private var scoped: [UUID: [SvnLogEntry]] = [:]

    init(sink: (any SvnLog)? = nil) { self.sink = sink }

    func begin(_ id: UUID) { scoped[id] = [] }

    func record(_ entry: SvnLogEntry) async {
        if let id = entry.activityID { scoped[id]?.append(entry) }
        await sink?.record(entry)
    }

    func finish(_ id: UUID) -> [ActivityCommand] {
        (scoped.removeValue(forKey: id) ?? []).sorted { $0.startedAt < $1.startedAt }.map(ActivityCommand.init)
    }
}

@MainActor
struct CopyActivity {
    let begin: (ActivityAction, ActivityStage, String?, @escaping @MainActor () -> Void) async -> UUID
    let advance: (UUID, ActivityStage, CopyWriteProgress?) -> Void
    let finish: (UUID, ActivityResult, ActivityWriteDetail?) async -> Void
    var capture: (UUID, CopyWriteProgress) async -> Void = { _, _ in }
    var restore: (UUID) async throws -> Void = { _ in throw SessionSnapshotUnavailable() }

    func perform<Value: Sendable>(_ action: ActivityAction, stage: ActivityStage, detail: String? = nil,
                                  stop: @escaping @MainActor () -> Void,
                                  operation: @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let id = await begin(action, stage, detail, stop)
        do {
            try Task.checkCancellation()
            let scoped: nonisolated(nonsending) () async throws -> Value = { try await operation() }
            let value = try await SvnActivityScope.$id.withValue(id, operation: scoped)
            try Task.checkCancellation()
            await finish(id, .succeeded, nil)
            return value
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError || (error as? SvnError)?.kind == .cancelled
            await finish(id, cancelled ? .cancelled : .failed, nil)
            throw error
        }
    }

    /// Pass `snapshot: false` when `perform` decides itself whether to call `captureSnapshot`.
    func recordWrite(_ progress: CopyWriteProgress, snapshot: Bool = true, stop: @escaping @MainActor () -> Void,
                     perform: @MainActor () async -> (ActivityResult, ActivityWriteDetail?)) async {
        let id = await begin(progress.action, progress.stage, nil, stop)
        advance(id, progress.stage, progress)
        let scoped: nonisolated(nonsending) () async -> (ActivityResult, ActivityWriteDetail?) = {
            if snapshot, progress.action.takesSessionSnapshot { await capture(id, progress) }
            return await perform()
        }
        let (result, detail) = await SvnActivityScope.$id.withValue(id, operation: scoped)
        await finish(id, result, detail)
    }

    /// Clones the working copy for the write being recorded.
    func captureSnapshot(_ progress: CopyWriteProgress) async {
        if let id = SvnActivityScope.id { await capture(id, progress) }
    }

    func setStage(_ stage: ActivityStage) {
        if let id = SvnActivityScope.id { advance(id, stage, nil) }
    }

    func setProgress(_ progress: CopyWriteProgress) {
        if let id = SvnActivityScope.id { advance(id, progress.stage, progress) }
    }
}

@MainActor
@Observable
public final class ActivityCenter {
    public private(set) var running: [ActivityProgress] = []
    public private(set) var records: [ActivityRecord] = []
    public private(set) var isPanelPresented = false
    public private(set) var expanded: Set<UUID> = []
    public private(set) var hasRunningOperations = false
    /// Records whose pre-operation working copy clone is still available in this app session.
    public private(set) var restorable: Set<UUID> = []
    public var hasUnreadFailures: Bool { !unread.isEmpty }

    private var unread: Set<UUID> = []
    @ObservationIgnored private var stoppers: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var renamedCopies: [UUID: String] = [:]
    private let store: WorkingCopyStateStore
    private let log: ActivityInvocationLog
    private let saveTask = LatestTask()
    private let snapshots: SessionSnapshotStore?
    private var pinnedSnapshots: Set<UUID> = []

    init(store: WorkingCopyStateStore, log: ActivityInvocationLog, snapshotDirectory: URL? = nil) {
        self.store = store
        self.log = log
        snapshots = snapshotDirectory.map(SessionSnapshotStore.init)
    }

    func purgeEarlierSnapshots() async { await snapshots?.purgeEarlierSessions() }

    func pinSnapshot(_ id: UUID) { pinnedSnapshots.insert(id) }
    func unpinSnapshot(_ id: UUID) { pinnedSnapshots.remove(id) }

    func discardSnapshots() async {
        restorable.removeAll()
        await snapshots?.discardAll()
    }

    func restore() async {
        let saved = await store.loadActivity()
        records = Array(saved.records.prefix(50))
        unread = saved.unread.intersection(records.map(\.id))
    }

    func waitForPersistence() async { await saveTask.wait() }

    func recordFinderRejection(_ reason: FinderCommandRejection, copyID: UUID? = nil, copyName: String = "Finder") async {
        let record = ActivityRecord(id: UUID(), copyID: copyID ?? UUID(), copyName: copyName, action: .finderCommand,
                                    detail: nil, finishedAt: .now, duration: 0, result: .failed, commands: [],
                                    finderRejection: reason)
        await append(record)
    }

    func recordLegacyArchive(_ archive: LegacySharedArchive.Report) async {
        let id = UUID()
        let result: ActivityResult = archive.failed.isEmpty && archive.skipped.isEmpty ? .succeeded : .failed
        await append(ActivityRecord(id: id, copyID: id, copyName: "SvnDock 0.5", action: .archiveLegacyData,
                                    detail: archive.directory.path, finishedAt: .now, duration: 0, result: result, commands: []))
        await waitForPersistence()
    }

    public func recent(for copyID: UUID) -> [ActivityRecord] {
        Array(records.lazy.filter { $0.copyID == copyID }.prefix(5))
    }

    public func setPanelPresented(_ shown: Bool) {
        isPanelPresented = shown
        if shown, !unread.isEmpty {
            unread.removeAll()
            save()
        }
    }

    public func setExpanded(_ id: UUID, expanded: Bool) {
        if expanded { self.expanded.insert(id) }
        else { self.expanded.remove(id) }
    }

    public func stop(_ id: UUID) { stoppers.removeValue(forKey: id)?() }

    func renameCopy(_ id: UUID, to name: String) { renamedCopies[id] = name }

    func scope(copyID: UUID, name: String, snapshotter: (any WorkingCopySnapshotting)? = nil) -> CopyActivity {
        var activity = CopyActivity { [weak self] action, stage, detail, stop in
            let id = UUID()
            if let self {
                running.append(ActivityProgress(id: id, copyID: copyID, copyName: renamedCopies[copyID] ?? name, action: action,
                                                detail: detail, startedAt: .now, stage: stage))
                if !hasRunningOperations { hasRunningOperations = true }
                stoppers[id] = stop
                await log.begin(id)
            }
            return id
        } advance: { [weak self] id, stage, write in
            if let self, let index = running.firstIndex(where: { $0.id == id }) {
                running[index].stage = stage
                running[index].write = write
            }
        } finish: { [weak self] id, result, detail in
            await self?.finish(id, result: result, detail: detail)
        }
        guard let snapshots, let snapshotter else { return activity }
        let advance = activity.advance
        activity.capture = { [weak self] id, progress in
            advance(id, .savingSnapshot, progress)
            await self?.capture(id, copyID: copyID, from: snapshotter, into: snapshots)
            advance(id, progress.stage, progress)
        }
        activity.restore = { [weak self] id in
            guard let self else { throw SessionSnapshotUnavailable() }
            try await restore(id, into: snapshotter, from: snapshots)
        }
        return activity
    }

    private func capture(_ id: UUID, copyID: UUID, from snapshotter: any WorkingCopySnapshotting,
                         into snapshots: SessionSnapshotStore) async {
        guard let target = try? await snapshots.reserve(id, near: snapshotter.snapshotRoot) else { return }
        do {
            try await snapshotter.captureSnapshot(to: target.url)
        } catch {
            SessionSnapshotStore.remove(target.container ?? target.url)
            return
        }
        let dropped = await snapshots.register(id, copyID: copyID, url: target.url, container: target.container,
                                               keeping: pinnedSnapshots)
        restorable.insert(id)
        restorable.subtract(dropped)
    }

    private func restore(_ id: UUID, into snapshotter: any WorkingCopySnapshotting,
                         from snapshots: SessionSnapshotStore) async throws {
        // Replacing the working copy is only allowed once its current state has been cloned, so the restore can be undone.
        guard let current = SvnActivityScope.id, restorable.contains(current),
              restorable.contains(id), let source = await snapshots.location(id),
              let displaced = await snapshots.displacedLocation(for: id) else { throw SessionSnapshotUnavailable() }
        try await snapshotter.restoreSnapshot(from: source, displaced: displaced)
        Task.detached(priority: .utility) { SessionSnapshotStore.remove(displaced) }
    }

    private func finish(_ id: UUID, result: ActivityResult, detail: ActivityWriteDetail?) async {
        let finishedAt = Date.now
        let commands = await log.finish(id)
        guard let index = running.firstIndex(where: { $0.id == id }) else { return }
        let operation = running.remove(at: index)
        if running.isEmpty { hasRunningOperations = false }
        stoppers[id] = nil
        let record = ActivityRecord(id: id, copyID: operation.copyID, copyName: operation.copyName, action: operation.action,
                                    detail: operation.detail, finishedAt: finishedAt,
                                    duration: max(0, finishedAt.timeIntervalSince(operation.startedAt)),
                                    result: result, commands: commands, commit: detail?.commit, update: detail?.update)
        await append(record)
    }

    private func append(_ record: ActivityRecord) async {
        records.insert(record, at: records.firstIndex { $0.finishedAt <= record.finishedAt } ?? records.endIndex)
        if record.result == .failed, !isPanelPresented { unread.insert(record.id) }
        var expiredUpdate: UUID?
        if records.count > 50 {
            let oldest = records.removeLast()
            expiredUpdate = oldest.update?.id
            if restorable.remove(oldest.id) != nil { await snapshots?.discard(oldest.id) }
            unread.remove(oldest.id)
            expanded.remove(oldest.id)
        }
        save()
        if let expiredUpdate {
            await saveTask.wait()
            await store.discardUnlistedUpdateArchive(expiredUpdate)
        }
    }

    private func save() {
        let snapshot = ActivitySnapshot(records: records, unread: unread)
        saveTask.start { [store] in try? await store.saveActivity(snapshot) }
    }
}
