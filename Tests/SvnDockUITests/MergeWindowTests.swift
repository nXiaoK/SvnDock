import AppKit
@testable import SvnDockFeatures
import SvnDockShared
import SvnKit
@testable import SvnDockUI
import SwiftUI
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
        let start = ContinuousClock.now
        let window = WindowSnapshot(MergeWindowContent(copy: copy), appearance: dark ? .dark : .light)
        defer { window.close() }

        let display = try #require(model.display)
        #expect(model.conflictCount == 2)
        #expect(model.remainingCount == 2)
        #expect(model.automaticCount == 2)
        let grid = try await mergeGrid(in: window)
        print("M4 merge window composition: \(start.duration(to: .now))")
        try assertAlignment(grid, display: display)
        try await captureMerge("merge-initial", in: window)
        #expect(grid.panes.allSatisfy { $0.textView.visibleBackgroundRowCount > 0 })

        let current = try #require(model.currentBlock)
        let actions = try #require(grid.mergeControls?.rows[current])
        let menu = try #require(actions.bar.controls.compactMap { $0 as? NSPopUpButton }.first?.menu)
        #expect(menu.items.map(\.title) == ["两者", MergeCopy.choice(.mineThenTheirs), MergeCopy.choice(.theirsThenMine)])
        let gutter = actions.mine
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

        for (key, choice) in [("1", MergeChoice.mine), ("2", .theirs), ("3", .mineThenTheirs)] {
            let shortcut = try #require(MergeCopy.shortcut(choice))
            #expect(String(shortcut.key.character) == key)
            #expect(shortcut.modifiers == .command)
        }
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
        let opening = try #require(grid.lastInstallDuration)
        #expect(model.conflictCount == 20)
        #expect(initial.rowCount >= 2_000)
        let first = try #require(model.currentBlock)
        let panes = grid.panes
        let textViews = panes.map(\.textView)
        let installedStorage = textViews.map(\.textStorage)
        let viewport = try #require(panes.first?.scrollView.documentVisibleRect.origin)
        let selected = try #require(textViews.first.map { ($0.string as NSString).range(of: "local") })
        #expect(selected.location != NSNotFound)
        textViews.first?.setSelectedRange(selected)
        let decisionStart = ContinuousClock.now
        model.resolve(with: .mine)
        let decisionWork = decisionStart.duration(to: .now)
        await model.waitForLayout()
        let modelElapsed = decisionStart.duration(to: .now)
        let changed = try #require(model.display)
        grid.present(changed, from: model, fontSize: 12, theme: theme)
        // The columns stay on screen throughout a decision.
        #expect(!grid.isHidden)
        await grid.waitForLayoutPreparation()
        let decisionElapsed = decisionStart.duration(to: .now)
        let deciding = try #require(grid.lastInstallDuration)
        let mainActorWork = decisionWork + deciding
        #expect(panes.first?.scrollView.documentVisibleRect.origin == viewport)
        let kept = try #require(textViews.first)
        #expect((kept.string as NSString).substring(with: kept.selectedRange()) == "local")
        #expect(zip(grid.panes.map { $0.textView.textStorage }, installedStorage).allSatisfy { $0 === $1 })
        model.navigate(1)
        grid.present(changed, from: model, fontSize: 12, theme: theme)
        let longestGap = try #require(await heartbeat.stop())
        // The budget covers the grid installation. The whole pause also holds AppKit's scroller and
        // control animations and their display-state queries, which are not the product's work.
        if PerformanceBudget.isIsolated {
            #expect(opening <= .milliseconds(50))
            #expect(mainActorWork <= .milliseconds(8))
        }
        if PerformanceBudget.usesOptimizedBuild { #expect(decisionElapsed <= .milliseconds(20)) }
        print("M6 2,000-line merge: decision to grid \(decisionElapsed), model-ready \(modelElapsed), "
              + "main-actor work \(mainActorWork), opening \(opening); "
              + "longest main-actor gap \(longestGap)")
        #expect(model.currentBlock != first)
        #expect(model.remainingCount == 19)
        #expect(grid.panes.allSatisfy { $0.textView.logicalRowCount == changed.rowCount })
        #expect(zip(grid.panes, panes).allSatisfy { $0 === $1 })
        #expect(zip(grid.panes.map(\.textView), textViews).allSatisfy { $0 === $1 })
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

    @Test func updatesMergeRowsLikeTheFullLayoutAcrossEditUndoAndFolding() async throws {
        let fixture = try await Sandbox().fixture(.mergeLayout, small: true)
        let app = try await appWithFixtures([fixture])
        let model = try await openMerge(try #require(app.selected), at: "src/Rules.txt")
        let input = try #require(model.input)
        let grid = AlignedTextGridView()
        let window = WindowSnapshot(nativeContent: grid, appearance: .light)
        defer { window.close() }
        await window.layoutContent()
        let theme = GridTheme(dark: false, increased: false)
        let initial = try #require(model.display)
        grid.present(initial, from: model, fontSize: 12, theme: theme)
        await grid.waitForLayoutPreparation()
        let storages = grid.panes.map { $0.textView.textStorage }

        func check(expanded: Set<Int> = [], editing: Int? = nil) async throws {
            await model.waitForLayout()
            let incremental = try #require(model.display)
            let document = try #require(model.document)
            let full = MergeDisplay.make(document, mine: input.mine, theirs: input.theirs, session: initial.session,
                                         expanded: expanded, editing: editing)
            #expect(incremental.blocks == full.blocks)
            #expect(incremental.changes == full.changes)
            grid.present(incremental, from: model, fontSize: 12, theme: theme)
            await grid.waitForLayoutPreparation()
            await window.layoutContent()
            #expect(zip(grid.panes.map { $0.textView.textStorage }, storages).allSatisfy { $0 === $1 })
            for (index, expected) in full.columns.enumerated() {
                let actual = incremental.columns[index]
                #expect(actual.cells.map(\.kind) == expected.cells.map(\.kind))
                #expect(actual.cells.map(\.line) == expected.cells.map(\.line))
                #expect(actual.cells.map(\.text) == expected.cells.map(\.text))
                #expect(actual.cells.map(\.ending) == expected.cells.map(\.ending))
                let prepared = PreparedGridText(expected, size: 12, wraps: false, invisibles: false, theme: theme)
                #expect(grid.panes[index].textView.string == prepared.storage.string)
            }
            try assertAlignment(grid, display: full)
        }

        let block = try #require(model.currentBlock)
        model.resolve(with: .mineThenTheirs)
        try await check()
        model.undoManager.undo()
        try await check()
        model.undoManager.redo()
        try await check()
        model.editBlock(block)
        try await check(editing: block)
        model.setBlockText("合并的结果\nemoji 🧪\nthird line")
        model.finishBlockEdit()
        try await check()
        model.undoManager.undo()
        try await check()
        let folded = try #require(model.display)
        let row = try #require(folded.columns[0].cells.firstIndex { if case .fold = $0.kind { true } else { false } })
        let foldedBlock = try #require(folded.blocks(in: row..<(row + 1)).first)
        model.expand(row: row, of: folded.id)
        try await check(expanded: [foldedBlock.id])
        let expanded = try #require(model.display)
        model.collapse(row: expanded.blocks[foldedBlock.id].rows.lowerBound, of: expanded.id)
        try await check()
    }

    @Test func keepsTheNativeMergePanesWhenAdvancingToAnotherConflict() async throws {
        let fixture = try await Sandbox().fixture(.mergeLayout, small: true)
        let sandbox = fixture.sandbox
        let gate = SecondMergeReadGate()
        let registry = WorkingCopyRegistry(location: .init(paths: sandbox.paths))
        try await registry.save([.init(id: UUID(), path: fixture.workingCopy.path, name: "Merge fixture", order: 0)])
        let client = try SvnClient(executableURL: SVNExecutableLocator().locate(), configDirectory: sandbox.configDirectory,
                                   log: DefaultSvnLog(directory: sandbox.paths.logs), runner: gate)
        let app = AppModel(paths: sandbox.paths, client: client, localCommitAuthor: "fixture")
        await app.start()
        defer { Task { await gate.release() } }
        let copy = try #require(app.selected)
        copy.resolveConflictsInOrder()
        await copy.merge.waitForContent()
        let model = copy.merge
        #expect(model.path == ChangePath("src/Rules.txt"))
        let window = WindowSnapshot(MergeWindowContent(copy: copy), appearance: .light, orderForCapture: false)
        defer { window.close() }
        let mounted = try await mergeGrid(in: window)
        let panes = mounted.panes
        let texts = panes.map(\.textView)
        let scrolls = panes.map(\.scrollView)
        let gutters = panes.map(\.gutter)

        model.resolveAll(with: .mine)
        model.requestClose()
        #expect(model.confirmation == .close)
        model.cancelConfirmation()
        #expect(model.isPresented)
        _ = try #require(model.display)
        let write = try #require(copy.saveConflict())
        await write.value
        try await firstEvent(in: gate.blocked, timeout: .seconds(60))
        #expect(model.path == ChangePath("src/RulesAgain.txt"))
        #expect(model.display == nil)
        #expect(model.layoutDisplay != nil)
        let loading = try await mergeGrid(in: window)
        #expect(loading === mounted)
        #expect(!loading.isHidden)
        await gate.release()
        await model.waitForContent()
        let next = try await mergeGrid(in: window)
        #expect(next === mounted)
        #expect(zip(next.panes, panes).allSatisfy { $0 === $1 })
        #expect(zip(next.panes.map(\.textView), texts).allSatisfy { $0 === $1 })
        #expect(zip(next.panes.map(\.scrollView), scrolls).allSatisfy { $0 === $1 })
        #expect(zip(next.panes.map(\.gutter), gutters).allSatisfy { $0 === $1 })
        #expect(next.panes.first?.textView.string.contains("local") == true)
        #expect(model.remainingCount == 1)
        model.resolve(with: .theirs)
        await copy.saveConflict()?.value
        #expect(!model.isPresented)
        #expect(copy.counts?.conflicts == 0)
    }
}

private actor SecondMergeReadGate: ProcessRunning {
    private let waiting = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    nonisolated var blocked: AsyncStream<Void> { waiting.stream }
    private var savedFirst = false
    private var refreshedArtifacts = false
    private var released = false
    private var reads: [CheckedContinuation<Void, Never>] = []

    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        if invocation.arguments.first == "resolve" { savedFirst = true }
        if !released, savedFirst, invocation.arguments.first == "info",
           invocation.argumentFiles.contains(where: { $0.contents == Data("./src/RulesAgain.txt\n".utf8) }) {
            // The post-save status refresh reads the remaining artifact paths before the next conflict opens.
            if refreshedArtifacts {
                await withCheckedContinuation {
                    reads.append($0)
                    waiting.continuation.yield(())
                }
            } else {
                refreshedArtifacts = true
            }
        }
        return try await ProcessRunner().run(invocation)
    }

    func release() {
        released = true
        for read in reads { read.resume() }
        reads.removeAll()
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
