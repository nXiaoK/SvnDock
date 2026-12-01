import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct ActivityCenterTests {
    @Test func storesOnlyTheLatestFiftyOperationsAndRestoresUnreadFailures() async throws {
        let sandbox = try Sandbox()
        let store = WorkingCopyStateStore(paths: sandbox.paths)
        let log = ActivityInvocationLog()
        let center = ActivityCenter(store: store, log: log)
        let copyID = UUID()
        let activity = center.scope(copyID: copyID, name: "fixture")
        for index in 0..<52 {
            do {
                try await activity.perform(.refresh, stage: .readingStatus, detail: "fixture \(index)", stop: {}) {
                    if index == 51 { throw FixtureFailure.test }
                }
            } catch FixtureFailure.test {}
        }
        await center.waitForPersistence()
        #expect(center.records.count == 50)
        #expect(center.records.first?.detail == "fixture 51")
        #expect(center.records.last?.detail == "fixture 2")
        #expect(center.hasUnreadFailures)
        #expect(center.recent(for: copyID).count == 5)
        let restored = ActivityCenter(store: store, log: log)
        await restored.restore()
        #expect(restored.records.map(\.id) == center.records.map(\.id))
        #expect(restored.hasUnreadFailures)
        restored.setPanelPresented(true)
        await restored.waitForPersistence()
        let read = ActivityCenter(store: store, log: log)
        await read.restore()
        #expect(!read.hasUnreadFailures)
        #expect(read.records.first?.result == .failed)
    }

    @Test func activationOnlyRefreshesDataOlderThanFifteenSeconds() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.unicode)
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        try await registry.save([.init(id: UUID(), path: fixture.workingCopy.path, name: "unicode", order: 0)])
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await app.start()
        let copy = try #require(app.selected)
        let date = try #require(copy.lastRefreshed)
        let first = try #require(app.activity.records.first?.id)
        app.applicationDidActivate(at: date.addingTimeInterval(15))
        #expect(!copy.isRefreshing)
        #expect(app.activity.records.first?.id == first)
        app.applicationDidActivate(at: date.addingTimeInterval(16))
        #expect(copy.isRefreshing)
        await copy.changes.waitForRefresh()
        #expect(app.activity.records.first?.id != first)
        #expect(app.activity.records.first?.action == .refresh)
        #expect(app.activity.records.first?.commands.contains { $0.command == "status" } == true)
    }

    @Test func stoppingAnActivityCancelsItsTaskWithoutCreatingAnUnreadFailure() async throws {
        let sandbox = try Sandbox()
        let center = ActivityCenter(store: WorkingCopyStateStore(paths: sandbox.paths), log: ActivityInvocationLog())
        let activity = center.scope(copyID: UUID(), name: "fixture")
        let latest = LatestTask()
        let (started, signal) = AsyncStream<Bool>.makeStream()
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        latest.start {
            do {
                try await activity.perform(.refresh, stage: .readingStatus, stop: latest.stopper(reset: {})) {
                    activity.setStage(.classifying)
                    signal.yield(true)
                    for await _ in hold {}
                    try Task.checkCancellation()
                }
                Issue.record("Expected the operation to observe cancellation")
            } catch is CancellationError {
            } catch {
                Issue.record("Unexpected cancellation result: \(error)")
            }
        }
        _ = try await firstEvent(in: started)
        let running = try #require(center.running.first)
        #expect(running.stage == .classifying)
        center.stop(running.id)
        await latest.wait()
        #expect(center.running.isEmpty)
        #expect(center.records.first?.result == .cancelled)
        #expect(!center.hasUnreadFailures)
    }

    private enum FixtureFailure: Error { case test }
}
