import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct HistoryWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesHistorySearchAndDirectJump(dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.history, small: true)
        let expected: HistoryFixtureExpected = try fixture.expected()
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        copy.setMode(.history)
        await copy.history.waitForPage()
        copy.history.setSearchText("过期任务")
        await copy.history.submitSearch()?.value
        #expect(copy.history.revisions.map(\.number) == [expected.base + 2, expected.base, 4, 3, 2])
        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
        defer { window.close() }
        try assertHistoryPNG(await window.save("history-search", milestone: "M3"))
        #expect(try historyTable(in: window).numberOfRows == 5)
        copy.history.setSearchText("r123")
        await copy.history.submitSearch()?.value
        await window.layout()
        #expect(copy.history.selection == [123])
        #expect(try historyTable(in: window).selectedRow >= 0)
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesHistoryListWithNativePagination(dark: Bool) async throws {
        let sandbox = try Sandbox()
        async let historyFixture = sandbox.fixture(.history, small: dark)
        async let otherFixture = sandbox.fixture(.unicode)
        let (fixture, other) = try await (historyFixture, otherFixture)
        let expected: HistoryFixtureExpected = try fixture.expected()
        let app = try await appWithFixtures([fixture, other])
        let copy = try #require(app.selected)
        copy.setMode(.history)
        await copy.history.waitForPage()
        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
        defer { window.close() }
        let png = try await window.save("history-list", milestone: "M3")
        let table = try historyTable(in: window)
        let scroll = try #require(table.enclosingScrollView)
        #expect(copy.history.revisions.count == 100)
        #expect(table.numberOfRows == 101)
        #expect(table.rect(ofRow: 0).height == DesignMetrics.historyRowHeight)
        #expect(table.rect(ofRow: 3).height == DesignMetrics.sectionHeight)
        #expect(table.selectedRow == -1)
        #expect(try window.bannerDefects(above: scroll, in: png).isEmpty)
        try assertHistoryPNG(png)
        #expect(table.descendants(of: HistoryRevisionCell.self).count < 30)

        table.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
        await copy.history.detail.waitForDetail()
        await copy.history.detail.compare.waitForContent()
        moveHistoryViewport(in: scroll, to: table.rect(ofRow: 41).minY + 7)
        await window.layout()
        let anchor = try #require(copy.history.scrollAnchor)
        let previousOrigin = scroll.documentVisibleRect.origin
        copy.setMode(.changes)
        await window.layout()
        copy.setMode(.history)
        await window.layout()
        app.select(app.workingCopies.last?.id)
        await window.layout()
        app.select(copy.id)
        await window.layout()
        let restored = try historyTable(in: window)
        let restoredScroll = try #require(restored.enclosingScrollView)
        #expect(copy.history.scrollAnchor == anchor)
        #expect(restoredScroll.documentVisibleRect.origin == previousOrigin)
        #expect(restored.selectedRow == 4)
        #expect(copy.history.revisions.count == 100)

        for offset in stride(from: 100, to: expected.head, by: 100) {
            moveHistoryViewport(in: restoredScroll, to: restored.rect(ofRow: restored.numberOfRows - 1).maxY)
            await window.layout()
            await copy.history.waitForPage()
            await window.layout()
            #expect(copy.history.revisions.count == min(offset + 100, expected.head))
            #expect(restored.descendants(of: HistoryRevisionCell.self).count < 30)
        }
        #expect(copy.history.revisions.map(\.number) == Array((1...expected.head).reversed()))
        #expect(restored.numberOfRows == expected.head + 1)
    }
}

@MainActor
func historyTable(in window: WindowSnapshot) throws -> HistoryListTable {
    try #require(window.window.contentView?.descendants(of: HistoryListTable.self).first)
}

@MainActor
func moveHistoryViewport(in scroll: NSScrollView, to y: CGFloat) {
    let clip = scroll.contentView
    clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
    scroll.reflectScrolledClipView(clip)
}

@MainActor
func assertHistoryPNG(_ url: URL) throws {
    let image = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
    // A 1440 by 900 point window fills the image at the display's whole-number scale.
    let (width, height) = (image.pixelsWide, image.pixelsHigh)
    let scale = width / 1440
    #expect(scale >= 1 && width == 1440 * scale)
    #expect(height == 900 * scale)
    for (x, y) in [(width / 2, 2), (width / 2, height - 3), (2, height / 2), (width - 3, height / 2)] {
        #expect(image.colorAt(x: x, y: y)?.alphaComponent == 1)
    }
}
