import Foundation
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct UpdateRestorationTests {
    @Test func reportsAndSnapshotsFilesThatDisappearedSinceTheLastScan() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        _ = try await fixture.svn(["revert", "--", "docs/page0.md"])
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.update()?.value

        let path = ChangePath("docs/page9.md")
        let page = fixture.workingCopy.appendingPathComponent(path.value)
        try FileManager.default.moveItem(at: page, to: fixture.sandbox.root.appendingPathComponent("moved.md"))
        await copy.update()?.value

        let record = try #require(app.activity.records.first { $0.action == .update })
        let report = try #require(record.update)
        #expect(FileManager.default.fileExists(atPath: page.path))
        #expect(app.canRestoreSnapshot(record))
        #expect(report.count == 1)
        #expect(report.groups.first?.action == .updated)
        #expect(report.groups.first?.items.first?.path == path)
        copy.showUpdateResult(report)
        copy.updateResults.select(path)
        await copy.updateResults.waitForComparison()
        let display = try #require(copy.updateResults.compare.display)
        #expect(display.base == nil)
        #expect(display.working?.lines.first == "# page 9")

        await app.restoreSnapshot(record)?.value
        #expect(!FileManager.default.fileExists(atPath: page.path))
    }
}
