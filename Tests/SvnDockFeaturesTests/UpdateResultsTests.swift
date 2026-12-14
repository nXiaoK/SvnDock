import CompareKit
import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct UpdateResultsTests {
    @Test func skippedIncomingEditsStayUncheckedUntilTheNextServerCheck() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.update()?.value
        try #require(copy.latestUpdate?.conflictCount == 1)
        let other = fixture.root.appendingPathComponent("other")
        try Data("another edit\n".utf8).write(to: other.appendingPathComponent("docs/page0.md"))
        _ = try await fixture.sandbox.svn(["commit", "-m", "Change the conflicted file again"], in: other)
        await copy.update()?.value
        #expect(copy.latestUpdate?.skippedCount == 1)
        #expect(copy.incoming == nil)
        await copy.checkServer().value
        #expect(copy.incoming?.count == 1)
    }

    @Test func restoringAnOlderSnapshotInvalidatesPersistedServerStatus() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        _ = try await fixture.svn(["revert", "--", "docs/page0.md"])
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.update()?.value
        try #require(copy.incoming?.count == 0)
        let record = try #require(app.activity.records.first { $0.action == .update })
        let restore = try #require(app.restoreSnapshot(record))
        await restore.value
        #expect(copy.incoming == nil)
        let state = await WorkingCopyStateStore(paths: fixture.sandbox.paths).load(id: copy.id, path: copy.localPath)
        let saved = try #require(state)
        #expect(saved.incoming == nil)
        await copy.checkServer().value
        #expect(copy.incoming?.count == 3)
    }

    @Test func checksIncomingAndReopensTheBeforeAndAfterComparison() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.incoming)
        _ = try await fixture.svn(["revert", "--", "docs/page0.md"])
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        #expect(copy.incoming == nil)
        await copy.checkServer().value
        #expect(copy.incoming?.count == 3)

        let heartbeat = MainActorHeartbeat()
        let update = try #require(copy.update())
        await update.value
        let report = try #require(copy.latestUpdate)
        #expect(report.revision == 2)
        #expect(report.count == 3)
        #expect(copy.incoming?.count == 0)
        #expect(copy.info?.revision == 2)
        #expect(report.groups.map(\.action) == [.updated, .added, .deleted])
        #expect(report.groups.map { $0.items.map(\.path.value) } == [["docs/page0.md"], ["docs/page9.md"], ["docs/page5.md"]])

        copy.showUpdateResult(report)
        try await assertPageZeroComparison(copy)
        let gap = try #require(await heartbeat.stop())
        if PerformanceBudget.isIsolated { #expect(gap <= .milliseconds(50)) }
        print("M2 update and comparison: longest main-actor gap \(gap)")
        let added = ChangePath("docs/page9.md")
        copy.updateResults.select(added)
        await copy.updateResults.waitForComparison()
        #expect(copy.updateResults.compare.display?.base == nil)
        #expect(copy.updateResults.compare.display?.working?.lines.first == "# page 9")
        let deleted = ChangePath("docs/page5.md")
        copy.updateResults.select(deleted)
        await copy.updateResults.waitForComparison()
        #expect(copy.updateResults.compare.display?.working == nil)
        #expect(copy.updateResults.compare.display?.base?.lines.first == "# page 5")

        let archived = try #require(app.activity.records.first { $0.update?.id == report.id })
        #expect(archived.commands.contains { $0.command == "update" })
        await copy.update(to: 1)?.value
        #expect(copy.latestUpdate?.revision == 1)
        #expect(copy.info?.revision == 1)
        #expect(copy.incoming == nil)
        await app.activity.waitForPersistence()
        let file = fixture.workingCopy.appendingPathComponent("docs/page0.md")
        try Data("a subsequent local edit\n".utf8).write(to: file)
        let reopened = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await reopened.start()
        let saved = try #require(reopened.activity.records.first { $0.id == archived.id })
        reopened.openUpdateResult(saved)
        let restored = try #require(reopened.selected)
        #expect(restored.updateResults.report == report)
        try await assertPageZeroComparison(restored)
    }

    @Test func putsConflictsFirstAndPreservesTheLocalPreUpdateFile() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.update()?.value
        let report = try #require(copy.latestUpdate)
        #expect(report.conflictCount == 1)
        #expect(report.groups.map(\.action) == [.conflicted, .added, .deleted])
        copy.showUpdateResult(report)
        copy.updateResults.select(ChangePath("docs/page0.md"))
        await copy.updateResults.waitForComparison()
        let display = try #require(copy.updateResults.compare.display)
        #expect(display.base?.lines.contains { $0 == "line changed locally" } == true)
        #expect(display.working?.lines.contains { $0 == "line changed upstream" } == true)
    }

    @Test func updatesCopiesInOrderAndContinuesAfterFailure() async throws {
        let sandbox = try Sandbox()
        async let first = sandbox.fixture(.incoming)
        async let later = sandbox.fixture(.unicode)
        let (incoming, unicode) = try await (first, later)
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        let registrations = [incoming.workingCopy, sandbox.root.appendingPathComponent("missing-copy"), unicode.workingCopy]
            .enumerated().map { index, path in
                RegisteredWorkingCopy(id: UUID(), path: path.path, name: "Fixture \(index + 1)", order: index)
            }
        try await registry.save(registrations)
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await app.start()
        let all = try #require(app.updateAll())
        #expect(app.isUpdatingAll)
        #expect(app.updateAll() == nil)
        await all.value
        #expect(!app.isUpdatingAll)
        let records = Array(app.activity.records.filter { $0.action == .update }.reversed())
        #expect(records.map(\.copyID) == registrations.map(\.id))
        #expect(records.map(\.result) == [.succeeded, .failed, .succeeded])
        for (first, second) in zip(records, records.dropFirst()) {
            #expect(second.finishedAt.addingTimeInterval(-second.duration) >= first.finishedAt)
        }
        #expect(app.workingCopies[1].issues.contains { $0.action == .update })
    }

    private func assertPageZeroComparison(_ copy: WorkingCopyModel) async throws {
        copy.updateResults.select(ChangePath("docs/page0.md"))
        await copy.updateResults.waitForComparison()
        let display = try #require(copy.updateResults.compare.display)
        #expect(display.base?.lines.contains { $0 == "line" } == true)
        #expect(display.working?.lines.contains { $0 == "line changed upstream" } == true)
        #expect(display.statistics.added == 1)
        #expect(display.statistics.removed == 1)
    }
}
