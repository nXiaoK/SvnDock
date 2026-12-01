import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct LegacyScrollerWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesMainModesWithTraditionalScrollers(_ dark: Bool) async throws {
        let sandbox = try Sandbox()
        async let blameFixture = sandbox.fixture(.blameLong)
        async let historyFixture = sandbox.fixture(.history, small: true)
        let (fixture, archived) = try await (blameFixture, historyFixture)
        let file = fixture.workingCopy.appendingPathComponent("settings.txt")
        let original = try String(contentsOf: file, encoding: .utf8)
        try original.replacingOccurrences(of: "updated footer", with: "local footer").write(to: file, atomically: true, encoding: .utf8)
        for row in 1...44 {
            try Data().write(to: fixture.workingCopy.appendingPathComponent("fixture-\(row).txt"))
        }
        let app = try await appWithFixtures([fixture, archived])
        let copy = try #require(app.selected)
        copy.changes.setExpanded(.section(.unversioned), to: true)
        copy.changes.setSelection([ChangePath("settings.txt")])
        await copy.changes.compare.waitForContent()
        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light,
                                    size: DesignMetrics.windowMinimum, scrollers: .always)
        defer { window.close() }
        await window.layout()
        let root = try #require(window.window.contentView)
        let changes = try #require(root.descendants(of: ChangesOutlineTable.self).first)
        let changeScroll = try #require(changes.enclosingScrollView)
        assertTraditionalScrollers(changeScroll)
        #expect(changes.numberOfRows == 47)
        #expect(changes.tableColumns[0].width <= changeScroll.contentSize.width + 1)
        #expect(changes.selectedRow > 0)
        let compare = try #require(root.descendants(of: AlignedTextGridView.self).first)
        await compare.waitForLayoutPreparation()
        await window.layout()
        #expect(compare.panes.count == 2)
        compare.panes.forEach { assertTraditionalScrollers($0.scrollView) }
        try await window.save("changes-scrollers", milestone: "M6")

        app.selectNeighbor(1)
        let archive = try #require(app.selected)
        let expected: HistoryFixtureExpected = try archived.expected()
        await archive.showHistory()?.value
        archive.history.setSelection([expected.base])
        await archive.history.detail.waitForDetail()
        await archive.history.detail.compare.waitForContent()
        await window.layout()
        let history = try #require(root.descendants(of: HistoryListTable.self).first)
        let historyScroll = try #require(history.enclosingScrollView)
        assertTraditionalScrollers(historyScroll)
        #expect(historyScroll.verticalScroller?.isHidden == false)
        #expect(history.selectedRow > 0)
        #expect(history.tableColumns[0].width <= historyScroll.contentSize.width + 1)
        let paths = try #require(root.descendants(of: RevisionPathsTable.self).first)
        let pathScroll = try #require(paths.enclosingScrollView)
        assertTraditionalScrollers(pathScroll)
        let historyGrid = try #require(root.descendants(of: AlignedTextGridView.self).first)
        await historyGrid.waitForLayoutPreparation()
        #expect(historyGrid.panes.count == 2)
        historyGrid.panes.forEach { assertTraditionalScrollers($0.scrollView) }
        try await window.save("history-scrollers", milestone: "M6")

        app.selectNeighbor(-1)
        #expect(app.selected === copy)
        await copy.showFileHistory(ChangePath("settings.txt"), annotate: true)?.value
        await window.layout()
        let blame = try #require(root.descendants(of: BlameScrollView.self).first)
        assertTraditionalScrollers(blame)
        let table = try #require(blame.documentView as? NSTableView)
        #expect(table.tableColumns[4].width > blame.contentSize.width)
        #expect(table.tableColumns[3].width >= DesignMetrics.blameDateWidth)
        try await window.save("blame-scrollers", milestone: "M6")
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesMergeWithTraditionalScrollers(_ dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.mergeLayout, small: true)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let model = try await openMerge(copy, at: "src/Rules.txt")
        let window = WindowSnapshot(MergeWindowContent(copy: copy), appearance: dark ? .dark : .light,
                                    size: DesignMetrics.windowMinimum, scrollers: .always)
        defer { window.close() }
        let grid = try await mergeGrid(in: window)
        grid.panes.forEach { assertTraditionalScrollers($0.scrollView) }
        let display = try #require(model.display)
        try assertAlignment(grid, display: display)
        let result = grid.panes[1].scrollView
        let visible = result.convert(result.contentView.frame, to: grid)
        #expect(grid.mergeControls?.rows.values.allSatisfy { $0.bar.frame.maxX <= visible.maxX + 0.5 } == true)
        try await window.save("merge-scrollers", milestone: "M6")
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesSettingsWithTraditionalScrollers(_ dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await appWithFixtures([fixture])
        let settings = WorkspaceSettingsView(model: app, systemSettings: .init(), initialPage: .compare)
        let window = WindowSnapshot(settings, appearance: dark ? .dark : .light,
                                    size: DesignMetrics.settingsSize, scrollers: .always)
        defer { window.close() }
        await window.layout()
        let root = try #require(window.window.contentView)
        let scroll = try #require(root.descendants(of: NSScrollView.self).first { !$0.isHiddenOrHasHiddenAncestor })
        assertTraditionalScrollers(scroll)
        try await assertSettingsSnapshot(window, name: "settings-scrollers")
    }
}

@MainActor
private func assertTraditionalScrollers(_ scroll: NSScrollView) {
    #expect(scroll.scrollerStyle == .legacy)
    let clip = scroll.contentView.frame
    #expect(!clip.isEmpty && scroll.bounds.contains(clip))
    for scroller in [scroll.verticalScroller, scroll.horizontalScroller].compactMap({ $0 }) where !scroller.isHidden {
        #expect(!clip.intersects(scroller.frame))
    }
}
