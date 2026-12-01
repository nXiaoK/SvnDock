import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct BlameWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesAndCopiesLongBlameLines(_ dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.blameLong)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        await copy.showFileHistory(ChangePath("settings.txt"), annotate: true)?.value
        #expect(copy.history.blame.lines?.count == 3)
        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
        defer { window.close() }
        await window.layout()

        let scroll = try #require(window.window.contentView?.descendants(of: BlameScrollView.self).first)
        let table = try #require(scroll.documentView as? NSTableView)
        let code = try #require(table.view(atColumn: 4, row: 1, makeIfNecessary: true) as? BlameCodeView)
        #expect(code.isSelectable && !code.isEditable)
        #expect(scroll.hasHorizontalScroller)
        #expect(table.frame.width > scroll.contentSize.width)
        let manager = try #require(code.layoutManager)
        let container = try #require(code.textContainer)
        let characters = (code.string as NSString).range(of: "行末")
        try #require(characters.location != NSNotFound)
        manager.ensureLayout(forCharacterRange: characters)
        let glyphs = manager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: code.textContainerOrigin.x, dy: code.textContainerOrigin.y)
        let end = code.convert(rect, to: table)
        #expect(end.minX > scroll.documentVisibleRect.maxX)
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: table.frame.maxX - clip.bounds.width, y: 0))
        scroll.reflectScrolledClipView(clip)
        await window.layout()
        #expect(scroll.documentVisibleRect.contains(end))

        code.setSelectedRange(characters)
        var copied = ""
        code.copySelection { copied = $0 }
        #expect(copied == "行末")
        try await window.save("blame-long-lines", milestone: "M6")
    }
}
