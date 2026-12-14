import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
struct AppModelTests {
    @Test func importsRegistryThenRestoresClassifiedSnapshotAndMode() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let id = UUID()
        let location = SharedLocation(paths: sandbox.paths)
        try FileManager.default.createDirectory(at: sandbox.paths.applicationSupport, withIntermediateDirectories: true)
        let legacy = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "roots": [["id": id.uuidString, "path": fixture.workingCopy.path, "displayName": "eol-noise"]]
        ])
        try legacy.write(to: location.legacyRegistryFile)
        let log = TestSvnLog()
        let client = try makeClient(sandbox, log: log)

        let app = AppModel(paths: sandbox.paths, client: client)
        await app.start()
        let copy = try #require(app.selected)
        #expect(copy.id == id)
        #expect(copy.counts?.changes == 4)
        #expect(copy.counts?.lineEndings == 97)
        #expect(copy.phase == .idle)
        #expect(try await WorkingCopyRegistry(location: location).load().map(\.id) == [id])
        copy.setMode(.history)
        await copy.waitForSavedState()

        let before = await log.commands.count
        let reopened = AppModel(paths: sandbox.paths, client: client)
        await reopened.start()
        #expect(reopened.selected?.mode == .history)
        #expect(reopened.selected?.counts == copy.counts)
        let reopening = await log.commands.dropFirst(before)
        #expect(reopening.contains("status"))
        #expect(!reopening.contains("diff"))
    }

    @Test func publishesAllCachedCopiesBeforeStartingAtMostThreeRefreshes() async throws {
        let sandbox = try Sandbox()
        let registrations = (0..<5).map { index in
            RegisteredWorkingCopy(id: UUID(), path: sandbox.root.appendingPathComponent("wc-\(index)").path,
                                  name: "Copy \(index)", order: index)
        }
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        try await registry.save(registrations)
        let prior = makeScan()
        let store = WorkingCopyStateStore(paths: sandbox.paths)
        for registration in registrations {
            let snapshot = ClassifiedScan(scan: prior, classification: .init(natures: [:], cache: .init()))
            try await store.save(.init(path: registration.path, snapshot: snapshot), id: registration.id)
        }

        let (events, continuation) = AsyncStream<Int>.makeStream()
        let probe = ScanProbe(scan: makeScan(), started: continuation)
        let app = AppModel(paths: sandbox.paths) { _, _ in probe }
        let startup = Task { await app.start() }
        defer { Task { await probe.open() } }
        let started = AsyncStream<Int> { downstream in
            Task {
                for await count in events where count == 3 {
                    downstream.yield(count)
                    break
                }
                downstream.finish()
            }
        }
        _ = try await firstEvent(in: started)
        #expect(app.workingCopies.map(\.id) == registrations.map(\.id))
        #expect(app.workingCopies.allSatisfy { $0.counts?.changes == 1 })
        #expect(app.workingCopies.allSatisfy { $0.lastRefreshed == prior.status.scannedAt })
        #expect(await probe.total == 3)
        await probe.open()
        await startup.value
        #expect(await probe.total == 5)
        #expect(await probe.peak == 3)
    }

    @Test func discardsUnreadableStateAndStartsWithTheRegistry() async throws {
        let sandbox = try Sandbox()
        let id = UUID()
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        try await registry.save([.init(id: id, path: sandbox.root.path, name: "Fixture", order: 0)])
        try FileManager.default.createDirectory(at: sandbox.paths.state, withIntermediateDirectories: true)
        try Data("not JSON".utf8).write(to: sandbox.paths.stateFile(for: id))
        let (events, started) = AsyncStream<Int>.makeStream()
        let probe = ScanProbe(scan: makeScan(), started: started)
        let app = AppModel(paths: sandbox.paths) { _, _ in probe }
        let startup = Task { await app.start() }
        defer { Task { await probe.open() } }

        _ = try await firstEvent(in: events)
        #expect(app.selected?.id == id)
        #expect(app.selected?.counts == nil)
        #expect(app.selected?.mode == .changes)
        await probe.open()
        await startup.value
        #expect(app.selected?.counts?.changes == 1)
        #expect(await WorkingCopyStateStore(paths: sandbox.paths).load(id: id, path: sandbox.root.path)?.snapshot != nil)
    }

    @Test func launchChecksLeaveLocalRefreshAvailableAndSkipCopiesThatBecameBusy() async throws {
        let sandbox = try Sandbox()
        let registrations = (0..<4).map { index in
            RegisteredWorkingCopy(id: UUID(), path: sandbox.root.appendingPathComponent("wc-\(index)").path,
                                  name: "Copy \(index)", order: index)
        }
        try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).save(registrations)
        let probe = LaunchCheckProbe(scan: makeScan())
        let app = AppModel(paths: sandbox.paths) { _, _ in probe }
        await app.start()
        let checks = Task { await app.checkServersAfterLaunch() }
        defer { Task { await probe.release() } }
        try await firstEvent(in: probe.saturated.stream)
        let queued = try #require(app.workingCopies.first { !$0.isCheckingServer })
        let local = queued.changes.refresh(reason: .fileEvents)
        try await firstEvent(in: probe.localRefresh.stream)
        await local.value
        #expect(queued.phase == .idle)

        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let write = try #require(queued.startWrite(.cleanup) { for await _ in gate.stream {} })
        await probe.release()
        await checks.value
        #expect(await probe.checks == 3)
        #expect(queued.incoming == nil)
        gate.continuation.finish()
        await write.value
    }

    @Test func movesFilteredSidebarRowsAndRestoresTheOrder() async throws {
        let sandbox = try Sandbox()
        let entries = (0..<4).map { index in
            RegisteredWorkingCopy(id: UUID(), path: sandbox.root.appendingPathComponent("wc-\(index)").path,
                                  name: "Copy \(index)", order: index)
        }
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        try await registry.save(entries)
        let (_, started) = AsyncStream<Int>.makeStream()
        let probe = ScanProbe(scan: makeScan(), started: started)
        await probe.open()
        let app = AppModel(paths: sandbox.paths) { _, _ in probe }
        await app.start()

        app.move(IndexSet(integer: 2), to: 0, among: [entries[0].id, entries[2].id, entries[3].id])
        #expect(app.selectedID == entries[0].id)
        app.selectNeighbor(-1)
        #expect(app.selectedID == entries[1].id)
        await app.waitForSavedOrder()
        let expected = [3, 1, 0, 2].map { entries[$0].id }
        #expect(app.workingCopies.map(\.id) == expected)
        #expect(try await registry.load().map(\.id) == expected)
    }

    private func makeScan() -> CopyScan {
        .init(info: .init(branch: "trunk", revision: 3, repositoryURL: nil),
              status: .init(entries: [.init(path: "file.txt", kind: .file, status: .added)], scannedAt: Date()))
    }
}

actor TestSvnLog: SvnLog {
    private(set) var commands: [String] = []
    func record(_ entry: SvnLogEntry) { commands.append(entry.command) }
}

func makeClient(_ sandbox: Sandbox, log: any SvnLog) throws -> SvnClient {
    try SvnClient(executableURL: SVNExecutableLocator().locate(), configDirectory: sandbox.configDirectory, log: log)
}

private actor ScanProbe: CopyReader {
    private let scan: CopyScan
    private let started: AsyncStream<Int>.Continuation
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    private var running = 0
    private(set) var total = 0
    private(set) var peak = 0

    init(scan: CopyScan, started: AsyncStream<Int>.Continuation) {
        self.scan = scan
        self.started = started
    }

    func readStatus(includeIgnored: Bool) async throws -> CopyScan {
        running += 1
        total += 1
        peak = max(peak, running)
        started.yield(total)
        if !opened { await withCheckedContinuation { waiting.append($0) } }
        running -= 1
        return scan
    }

    func classify(_ scan: CopyScan) async throws -> CopyClassification { .init(natures: [:], cache: .init()) }

    func readIncoming() async throws -> IncomingStatus { .init(count: 0, checkedAt: .now) }

    func open() {
        opened = true
        for waiter in waiting { waiter.resume() }
        waiting.removeAll()
    }
}

private actor LaunchCheckProbe: CopyReader {
    let saturated = AsyncStream<Void>.makeStream()
    let localRefresh = AsyncStream<Void>.makeStream()
    private let scan: CopyScan
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var checks = 0

    init(scan: CopyScan) { self.scan = scan }

    func readStatus(includeIgnored: Bool) async throws -> CopyScan {
        if waiting.count == 3 { localRefresh.continuation.yield(()) }
        return scan
    }

    func classify(_ scan: CopyScan) async throws -> CopyClassification { .init(natures: [:], cache: .init()) }

    func readIncoming() async throws -> IncomingStatus {
        checks += 1
        if checks <= 3 {
            await withCheckedContinuation { continuation in
                waiting.append(continuation)
                if waiting.count == 3 { saturated.continuation.yield(()) }
            }
        }
        return .init(count: 0, checkedAt: .now)
    }

    func release() {
        for waiter in waiting { waiter.resume() }
        waiting.removeAll()
    }
}
