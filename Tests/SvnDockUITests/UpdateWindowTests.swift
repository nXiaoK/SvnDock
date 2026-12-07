import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct UpdateWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesIncomingAndUpdateResult(dark: Bool) async throws {
        let appearance: WindowSnapshot.Appearance = dark ? .dark : .light
        let sandbox = try Sandbox()
        async let incoming = sandbox.fixture(.incoming)
        async let other = sandbox.fixture(.unicode)
        let (fixture, unicode) = try await (incoming, other)
        _ = try await fixture.svn(["revert", "--", "docs/page0.md"])
        let app = try await appWithFixtures([fixture, unicode])
        let copy = try #require(app.selected)
        #expect(OverviewPane(copy: copy).serverStatus == "未检查")
        await copy.checkServer().value
        #expect(copy.incoming?.count == 3)
        #expect(OverviewPane(copy: copy).serverStatus.hasPrefix("落后 1 个版本，3 个传入更改"))
        #expect(copy.incoming?.pendingRevisions == 1)

        let window = WindowSnapshot(MainWindow(model: app), appearance: appearance)
        defer { window.close() }
        try await window.save("sidebar-incoming", milestone: "M2")
        #expect(window.window.frame.size == NSSize(width: 1440, height: 900))
        #expect(window.window.toolbar?.items.isEmpty == false)
        #expect(copy.canUpdate)

        let update = try #require(copy.update())
        await update.value
        #expect(OverviewPane(copy: copy).serverStatus.hasPrefix("已是最新"))
        let report = try #require(copy.latestUpdate)
        #expect(UpdateCopy.summary(report) == "已更新到 r2 · 3 个文件")
        #expect(report.groups.map(\.action) == [.updated, .added, .deleted])
        #expect(copy.updateResults.report == nil)
        copy.showUpdateResult(report)
        copy.updateResults.select(ChangePath("docs/page0.md"))
        await copy.updateResults.waitForComparison()
        let png = try await window.save("update-result", milestone: "M2")
        let outline = try #require(window.window.contentView?.descendants(of: ChangesOutlineTable.self).first)
        let list = try #require(outline.enclosingScrollView)
        let defects = try window.bannerDefects(above: list, in: png)
        #expect(defects == [])
        let grid = try #require(window.window.contentView?.descendants(of: AlignedTextGridView.self).first)
        #expect(grid.panes.count == 2)
        #expect(grid.panes.map { $0.textView.accessibilityLabel() } == ["更新前", "更新后"])
        #expect(grid.panes[0].textView.logicalRowCount == grid.panes[1].textView.logicalRowCount)
        let display = try #require(copy.updateResults.compare.display)
        #expect(display.statistics.added == 1)
        #expect(display.statistics.removed == 1)
        copy.dismissUpdateResult()
        let record = try #require(app.activity.records.first { $0.update?.id == report.id })
        #expect(app.canRestoreSnapshot(record))
        app.activity.setExpanded(record.id, expanded: true)
        app.activity.setPanelPresented(true)
        try await window.save("activity-restore", milestone: "M2")
        app.activity.setExpanded(record.id, expanded: false)
        app.openUpdateResult(record)
        #expect(!app.activity.isPanelPresented)
        #expect(copy.updateResults.report?.id == report.id)
        #expect(copy.updateResults.selectedPath == nil)
        #expect(UpdateRevisionSheet.revision(" r1 ") == 1)
        #expect(UpdateRevisionSheet.revision("0") == 0)
        #expect(UpdateRevisionSheet.revision("r-1") == nil)
        #expect(UpdateRevisionSheet.revision("HEAD") == nil)
        #expect(FileManager.default.fileExists(atPath: sandbox.root.path))
    }
}
