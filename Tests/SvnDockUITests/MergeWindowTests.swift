import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct MergeWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesAlignedMergeDecisions(dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.mergeLayout, small: true)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let model = try await openMerge(copy, at: "src/Rules.txt")
        let window = WindowSnapshot(MergeWindowContent(copy: copy), appearance: dark ? .dark : .light)
        defer { window.close() }

        let display = try #require(model.display)
        #expect(model.conflictCount == 2)
        #expect(model.remainingCount == 2)
        #expect(model.automaticCount == 2)
        let grid = try await mergeGrid(in: window)
        try assertAlignment(grid, display: display)
        try await captureMerge("merge-initial", in: window)
        #expect(grid.panes.allSatisfy { $0.textView.visibleBackgroundRowCount > 0 })

        let current = try #require(model.currentBlock)
        let gutter = try #require(grid.mergeControls?.rows[current]?.mine)
        gutter.performClick(nil)
        await model.waitForLayout()
        _ = try await mergeGrid(in: window)
        #expect(model.resolvedCount == 1)
        #expect(model.remainingCount == 1)
        #expect(model.canNavigate(1))
        model.navigate(1)
        #expect(model.currentBlock != current)
        #expect(model.canNavigate(-1))
        try assertAlignment(grid, display: try #require(model.display))
        try await captureMerge("merge-partly-resolved", in: window)

        let second = try #require(model.currentBlock)
        let theirGutter = try #require(grid.mergeControls?.rows[second]?.theirs)
        theirGutter.performClick(nil)
        await model.waitForLayout()
        _ = try await mergeGrid(in: window)
        #expect(model.remainingCount == 0)
        #expect(model.resolvedCount == model.conflictCount)
        try assertAlignment(grid, display: try #require(model.display))
        try await captureMerge("merge-all-resolved", in: window)
    }

    @Test func opensAndNavigatesLargeMergeWithinMainActorBudget() async throws {
        let fixture = try await Sandbox().fixture(.mergeLayout)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let model = copy.merge
        let grid = AlignedTextGridView()
        let window = WindowSnapshot(nativeContent: grid, appearance: .light)
        defer { window.close() }
        await window.layoutContent()
        #expect(!window.window.isVisible)
        copy.showConflict(ChangePath("src/Rules.txt"))
        await copy.conflict.waitForDescription()

        let theme = GridTheme(dark: false, increased: false)
        let heartbeat = MainActorHeartbeat()
        copy.openConflictResolution()
        await model.waitForContent()
        let initial = try #require(model.display)
        grid.present(initial, from: model, fontSize: 12, theme: theme)
        await grid.waitForLayoutPreparation()
        #expect(model.conflictCount == 20)
        #expect(initial.rowCount >= 2_000)
        let first = try #require(model.currentBlock)
        let panes = grid.panes
        model.resolve(with: .mine)
        await model.waitForLayout()
        let changed = try #require(model.display)
        grid.present(changed, from: model, fontSize: 12, theme: theme)
        await grid.waitForLayoutPreparation()
        model.navigate(1)
        grid.present(changed, from: model, fontSize: 12, theme: theme)
        let longestGap = try #require(await heartbeat.stop())
        if PerformanceBudget.isIsolated { #expect(longestGap <= .milliseconds(50)) }
        print("M4 2,000-line merge: longest main-actor gap \(longestGap)")
        #expect(model.currentBlock != first)
        #expect(model.remainingCount == 19)
        #expect(grid.panes.allSatisfy { $0.textView.logicalRowCount == changed.rowCount })
        #expect(zip(grid.panes, panes).allSatisfy { $0 === $1 })
        #expect(grid.mergeControls?.rows.count ?? 0 < model.conflictCount)

        let row = try #require(changed.columns[0].cells.firstIndex { $0.line == 4 })
        grid.scrollTo(row: row)
        let left = try #require(grid.panes.first)
        let scroll = left.scrollView
        let clip = scroll.contentView
        let proposed = NSRect(x: left.textView.frame.width, y: clip.bounds.minY,
                              width: clip.bounds.width, height: clip.bounds.height)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        for pane in grid.panes {
            let glyph = try #require(pane.textView.lastGlyph(in: row))
            let visible = pane.scrollView.documentVisibleRect
            #expect(visible.minX > 0)
            #expect(glyph.minX >= visible.minX - 0.5 && glyph.maxX <= visible.maxX + 0.5)
            #expect(glyph.minY >= visible.minY - 0.5 && glyph.maxY <= visible.maxY + 0.5)
            #expect(visible.origin == scroll.documentVisibleRect.origin)
            let bitmap = try #require(pane.textView.bitmapImageRepForCachingDisplay(in: visible))
            pane.textView.cacheDisplay(in: visible, to: bitmap)
            #expect(pane.textView.visibleBackgroundRowCount > 0)
            #expect(pane.textView.visibleBackgroundRowCount <= Int(ceil(visible.height / pane.textView.rowHeight)) + 1)
        }
    }
}

@MainActor
func openMerge(_ copy: WorkingCopyModel, at path: String) async throws -> MergeModel {
    copy.showConflict(ChangePath(path))
    await copy.conflict.waitForDescription()
    copy.openConflictResolution()
    await copy.merge.waitForContent()
    _ = try #require(copy.merge.display)
    return copy.merge
}

@MainActor
func mergeGrid(in window: WindowSnapshot) async throws -> AlignedTextGridView {
    await window.layoutContent()
    let grid = try #require(window.window.contentView?.descendants(of: AlignedTextGridView.self).first)
    await grid.waitForLayoutPreparation()
    await window.layout()
    return grid
}

@MainActor
func captureMerge(_ name: String, in window: WindowSnapshot) async throws {
    let png = try await window.save(name, milestone: "M4")
    let image = try #require(NSBitmapImageRep(data: Data(contentsOf: png)))
    #expect(window.window.frame.size == NSSize(width: 1440, height: 900))
    #expect(image.pixelsWide == Int(window.window.frame.width * window.window.backingScaleFactor))
    #expect(image.pixelsHigh == Int(window.window.frame.height * window.window.backingScaleFactor))
}

@MainActor
func assertAlignment(_ grid: AlignedTextGridView, display: MergeDisplay) throws {
    #expect(grid.panes.count == 3)
    let first = try #require(grid.panes.first)
    for pane in grid.panes {
        let text = pane.textView
        #expect(text.logicalRowCount == display.rowCount)
        for row in 0..<display.rowCount {
            #expect(text.rowFrame(row).minY == first.textView.rowFrame(row).minY)
            let layout = try #require(text.layoutFrame(at: row))
            #expect(layout.minY == text.rowFrame(row).minY)
            #expect(layout.height == text.rowHeight)
        }
    }
    for (index, row) in grid.mergeControls?.rows ?? [:] {
        let block = try #require(display.blocks.first { $0.id == index })
        let center = grid.panes[1]
        let expected = center.textView.convert(center.textView.rowFrame(block.rows.lowerBound), to: grid)
        #expect(abs(row.bar.frame.midY - expected.midY) <= 0.5)
        #expect(row.bar.frame.minX >= center.frame.minX)
        #expect(row.bar.frame.maxX <= center.frame.maxX)
        #expect(row.bar.controls.allSatisfy { $0.frame.width >= $0.fittingSize.width })
        #expect(row.bar.controls.allSatisfy { row.bar.bounds.contains($0.frame) })
    }
}
