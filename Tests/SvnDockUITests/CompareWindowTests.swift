import AppKit
import CompareKit
import Observation
@testable import SvnDockFeatures
@testable import SvnDockUI
import SwiftUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct CompareWindowTests {
    @Test func comparisonSnapshotsUseFixtureContent() async throws {
        let sandbox = try Sandbox()
        async let eolNoise = sandbox.fixture(.eolNoise)
        async let conflicts = sandbox.fixture(.conflicts)
        async let unicode = sandbox.fixture(.unicode)
        let fixtures = try await [eolNoise, conflicts, unicode]
        let app = try await appWithFixtures(fixtures)
        let eol = try #require(app.workingCopies.first)
        let conflicted = try #require(app.workingCopies.dropFirst().first)
        let encoded = try #require(app.workingCopies.last)
        let changed = try #require(eol.changes.sections.first { $0.kind == .changes }?.rows.first { $0.status == .modified })
        let noise = try #require(eol.changes.sections.first { $0.kind == .lineEndings }?.rows.first)

        for appearance in WindowSnapshot.Appearance.allCases {
            app.select(eol.id)
            var options = ComparisonOptions()
            app.setComparisonOptions(options)
            let window = WindowSnapshot(MainWindow(model: app), appearance: appearance)
            defer { window.close() }
            #expect(window.window.frame.size == NSSize(width: 1440, height: 900))

            try await select(changed.path.value, in: eol)
            let paired = try #require(eol.changes.compare.display)
            #expect(paired.statistics.added == 1)
            #expect(paired.statistics.removed == 1)
            #expect(paired.lineEndingsDiffer)
            #expect(paired.base?.lineEndings.uniform == .crlf)
            #expect(paired.working?.lineEndings.uniform == .lf)
            await window.layout()
            let grid = try grid(in: window)
            await grid.waitForLayoutPreparation()
            let pairedImage = try await window.save("compare-side-by-side")
            #expect(grid.panes.map { $0.textView.logicalRowCount } == [paired.rowCount, paired.rowCount])
            #expect(grid.panes.allSatisfy { $0.textView.visibleBackgroundRowCount > 0 })
            try assertDrawnCode(image: pairedImage, grid: grid, display: paired, in: window, dark: appearance == .dark)
            #expect(paired.columns[0].cells.contains { if case .fold = $0.kind { true } else { false } })
            let storage = try #require(grid.panes[1].textView.textStorage)
            var highlights = 0
            storage.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if value != nil { highlights += 1 }
            }
            #expect(highlights > 0)

            options.sideBySide = false
            app.setComparisonOptions(options)
            await eol.changes.compare.waitForContent()
            try await window.save("compare-unified")
            #expect(try self.grid(in: window).panes.map(\.side) == [.unified])
            let unified = try #require(eol.changes.compare.display)
            #expect(unified.columns[0].cells.filter { $0.kind == .added || $0.kind == .removed }.map(\.kind) == [.removed, .added])

            options.sideBySide = true
            app.setComparisonOptions(options)
            eol.changes.setExpanded(.section(.lineEndings), to: true)
            try await select(noise.path.value, in: eol)
            #expect(eol.changes.compare.display?.lineEndingsOnly == true)
            try await window.save("compare-eol-only")
            #expect(window.window.contentView?.descendants(of: AlignedTextGridView.self).isEmpty == true)
            eol.changes.setExpanded(.section(.lineEndings), to: false)

            try await select("module-00/NewFeature.java", in: eol)
            #expect(eol.changes.compare.display?.columns.map(\.side) == [.working])
            #expect(eol.changes.compare.display?.working?.lines.first == "public class NewFeature {}")
            try await window.save("compare-added")
            #expect(try self.grid(in: window).panes.map(\.side) == [.working])

            app.select(conflicted.id)
            try await select("assets/logo.bin", in: conflicted)
            guard case let .binary(base, working) = conflicted.changes.compare.content else {
                Issue.record("Expected the binary conflict to display file metadata")
                return
            }
            #expect(base?.byteCount == 2_048)
            #expect(working?.byteCount == 2_048)
            try await window.save("compare-binary")
            #expect(window.window.contentView?.descendants(of: GridTextView.self).isEmpty == true)

            try await select("config/app.properties", in: conflicted)
            guard case let .properties(properties) = conflicted.changes.compare.content else {
                Issue.record("Expected property differences from BASE and the working copy")
                return
            }
            #expect(properties.first?.name == "owner")
            #expect(properties.first?.base == .text("team-b"))
            #expect(properties.first?.working == .text("team-c"))
            try await window.save("compare-properties")

            app.select(encoded.id)
            try await select("legacy/gbk.properties", in: encoded)
            #expect(encoded.changes.compare.display?.base?.encoding == .gb18030)
            #expect(encoded.changes.compare.display?.working?.encoding == .gb18030)
            try await window.save("compare-gb18030")
            let chinese = try self.grid(in: window)
            #expect(chinese.panes[1].textView.string.contains("订单中心"))
            #expect(CompareCopy.encoding(.gb18030) == "GB18030")
            try assertRowGeometry(chinese, rows: [0, 1])
        }
    }

    @Test func comparesTwoThousandLinesAndKeepsTheViewportThroughRefreshAndResize() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.unicode)
        let path = "layout.txt"
        let longRow = 1_000
        let longest = "    \t" + String(repeating: "很长", count: 100) + " 🧪\t终"
        let base = (0..<2_000).map { $0 == longRow ? longest : "\($0) 订单 · 🧪" }
        var working = base
        working[20] += " 修改"
        working.remove(at: 130)
        working.insert("新增了一行", at: 1_100)
        try await installText(path, base: base, working: working, in: fixture)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        // Browse from a different fixture file. The measured file has not
        // been opened, and loads both its working bytes and BASE normally.
        try await select("legacy/gbk.properties", in: copy)
        var options = app.comparisonOptions
        let workspace = HStack(spacing: 0) {
            WorkingCopySidebar(model: app).frame(width: DesignMetrics.sidebarIdeal)
            Divider()
            ChangesPane(copy: copy).frame(width: DesignMetrics.contentIdeal)
            Divider()
            ComparePane(copy: copy, app: app).frame(minWidth: DesignMetrics.detailMinimum)
        }
        let window = WindowSnapshot(workspace, appearance: .light, orderForCapture: false)
        defer { window.close() }
        await window.layout()
        #expect(!window.window.isVisible)
        let mountedGrid = try grid(in: window)
        let mountedPanes = mountedGrid.panes

        let model = copy.changes.compare
        let clock = ContinuousClock()
        var bytesReadAt: ContinuousClock.Instant?
        let (installations, installed) = AsyncStream<(id: UUID, time: ContinuousClock.Instant)>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        model.onBytesRead = { bytesReadAt = clock.now }
        mountedGrid.onPresented = { installed.yield(($0, clock.now)) }
        defer {
            model.onBytesRead = nil
            mountedGrid.onPresented = nil
        }
        let outline = try #require(window.window.contentView?.descendants(of: ChangesOutlineTable.self).first)
        let section = try #require(copy.changes.outline.roots.first { $0.id == .section(.changes) })
        let row = try #require(section.children.firstIndex { $0.id == .path(ChangePath(path)) }) + 1
        let heartbeat = MainActorHeartbeat()
        let selectedAt = clock.now
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let selectionReturnedAt = clock.now
        #expect(copy.changes.selection == [ChangePath(path)])
        let (presentation, ready) = AsyncStream<ContinuousClock.Instant>.makeStream(bufferingPolicy: .bufferingNewest(1))
        withObservationTracking { _ = model.content } onChange: { ready.yield(clock.now) }
        var pendingPresentation = presentation.makeAsyncIterator()
        let modelReadyAt = try #require(await pendingPresentation.next())
        let currentDisplay = try #require(model.display)
        // Wait for production layout. Capture and any explicit layout flushes
        // run outside the opening benchmark.
        var pendingInstallation = installations.makeAsyncIterator()
        let installation = try #require(await pendingInstallation.next())
        let longestGap = try #require(await heartbeat.stop())
        let bytesReadyAt = try #require(bytesReadAt)
        let timeToOpen = bytesReadyAt.duration(to: installation.time)
        let modelTime = bytesReadyAt.duration(to: modelReadyAt)
        if let probe = heartbeat.longestProbeAt {
            print("M1 opening timeline: select \(selectedAt.duration(to: selectionReturnedAt)); "
                  + "bytes \(selectedAt.duration(to: bytesReadyAt)); "
                  + "native layout \(selectedAt.duration(to: installation.time)); "
                  + "longest heartbeat queued \(selectedAt.duration(to: probe))")
        }
        let grid = try grid(in: window)
        #expect(grid === mountedGrid)
        #expect(installation.id == currentDisplay.id)
        #expect(!grid.isHidden)
        #expect(grid.panes.count == 2)
        #expect(grid.panes.allSatisfy { $0.textView.logicalRowCount > 0 && $0.frame.width > 0 })
        #expect(zip(grid.panes, mountedPanes).allSatisfy { current, mounted in current === mounted })
        #expect(grid.panes.last?.textView.string.contains("修改") == true)
        #if !DEBUG
        #expect(timeToOpen <= .milliseconds(50))
        #expect(longestGap <= .milliseconds(50))
        #endif
        print("M1 2,000 comparison: model \(modelTime); bytes through native layout \(timeToOpen); longest main-actor gap \(longestGap)")
        await model.waitForContent()

        options.context = .all
        app.setComparisonOptions(options)
        await model.waitForContent()
        await window.layoutContent()
        await grid.waitForLayoutPreparation()
        await window.layoutContent()
        let display = try #require(model.display)
        let left = grid.panes[0]
        let right = grid.panes[1]
        #expect(display.rowCount == 2_001)
        let longestIndex = try #require(display.columns[0].cells.firstIndex { $0.line == longRow })
        window.window.styleMask.insert(.resizable)
        let sizes: [NSSize] = [DesignMetrics.windowIdeal, DesignMetrics.windowMinimum, DesignMetrics.windowIdeal]
        for size in sizes {
            window.window.setFrame(NSRect(origin: window.window.frame.origin, size: size), display: false)
            await window.layoutContent()
            try assertRowGeometry(grid, rows: [0, 20, 130, longestIndex, 1_101, display.rowCount - 1])
            grid.scrollTo(row: longestIndex)
            scrollToRight(left.scrollView)
            await window.layoutContent()
            let glyph = try #require(left.textView.lastGlyph(in: longestIndex))
            let visible = left.scrollView.documentVisibleRect
            #expect(glyph.maxX <= visible.maxX + 0.5)
            #expect(glyph.minX >= visible.minX - 0.5)
            #expect(left.scrollView.documentVisibleRect.origin == right.scrollView.documentVisibleRect.origin)
        }

        let baseStorage = try #require(left.textView.textStorage)
        let workingStorage = try #require(right.textView.textStorage)
        #expect(left.textView.copyText(in: NSRange(location: 0, length: baseStorage.length)) == base.joined(separator: "\r\n") + "\r\n")
        #expect(right.textView.copyText(in: NSRange(location: 0, length: workingStorage.length)) == working.joined(separator: "\r\n") + "\r\n")

        copy.changes.setExpanded(.section(.changes), to: true)
        grid.scrollTo(row: 100, fraction: 0.25)
        let visible = grid.firstVisibleRow
        let anchor = try #require(model.viewport)
        let refreshHeartbeat = MainActorHeartbeat()
        for _ in 0..<3 {
            let refresh = copy.changes.refresh()
            let outline = try #require(window.window.contentView?.descendants(of: ChangesOutlineTable.self).first)
            #expect(outline.isEnabled)
            await refresh.value
            await model.waitForContent()
            await window.layoutContent()
            #expect(copy.changes.selection == [ChangePath(path)])
            #expect(copy.changes.expansion[.section(.changes)] == true)
            #expect(model.display?.id == display.id)
            #expect(model.viewport == anchor)
            #expect(grid.firstVisibleRow == visible)
        }
        let refreshGap = try #require(await refreshHeartbeat.stop())
        #if !DEBUG
        #expect(refreshGap <= .milliseconds(50))
        #endif
        print("M1 3 refreshes during comparison: first visible row \(visible + 1); longest main-actor gap \(refreshGap)")

        options.sideBySide = false
        options.wrapsUnified = true
        app.setComparisonOptions(options)
        await model.waitForContent()
        await window.layoutContent()
        let unified = try self.grid(in: window)
        await unified.waitForLayoutPreparation()
        await window.layoutContent()
        let wrapped = try #require(unified.panes.first?.textView)
        let unifiedLongRow = try #require(model.display?.columns[0].cells.firstIndex { $0.text == longest[...] })
        let longFrame = try #require(wrapped.layoutFrame(at: unifiedLongRow))
        #expect(wrapped.wraps)
        #expect(longFrame.height > wrapped.rowHeight)
    }

    @Test func scrollsAFullTenThousandLineDocumentDrawingOnlyVisibleRows() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.unicode)
        let path = "scroll.txt"
        let base = (0..<10_000).map { "源文本 \($0)" }
        var working = base
        working[4_000] = "本地修改"
        try await installText(path, base: base, working: working, in: fixture)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        var options = app.comparisonOptions
        options.context = .all
        app.setComparisonOptions(options)
        try await select(path, in: copy)
        let window = WindowSnapshot(MainWindow(model: app), appearance: .dark)
        defer { window.close() }
        await window.layout()
        let grid = try grid(in: window)
        await grid.waitForLayoutPreparation()
        await window.layout()
        #expect(grid.panes.map { $0.textView.logicalRowCount } == [10_000, 10_000])
        for row in [4_000, 9_700, 300] {
            grid.scrollTo(row: row)
            await window.layout()
            #expect(grid.firstVisibleRow == row)
            for pane in grid.panes {
                let text = pane.textView
                #expect(text.visibleBackgroundRowCount > 0)
                #expect(text.visibleBackgroundRowCount <= Int(ceil(pane.scrollView.documentVisibleRect.height / text.rowHeight)) + 1)
            }
            try assertRowGeometry(grid, rows: [row])
        }
        print("M1 10,000-line grid: visible backgrounds \(grid.panes.map { $0.textView.visibleBackgroundRowCount })")
    }

    private func select(_ path: String, in copy: WorkingCopyModel) async throws {
        let selection = ChangePath(path)
        copy.changes.setSelection([selection])
        try #require(copy.changes.selection == [selection])
        await copy.changes.compare.waitForContent()
        #expect(copy.changes.compare.row?.path == selection)
    }

    private func grid(in snapshot: WindowSnapshot) throws -> AlignedTextGridView {
        try #require(snapshot.window.contentView?.descendants(of: AlignedTextGridView.self).first)
    }

    private func assertRowGeometry(_ grid: AlignedTextGridView, rows: [Int]) throws {
        #expect(grid.panes.count == 2)
        for index in rows {
            let left = try #require(grid.panes[0].textView.layoutFrame(at: index))
            let right = try #require(grid.panes[1].textView.layoutFrame(at: index))
            #expect(abs(left.minY - right.minY) < 0.01)
            #expect(abs(left.minY - CGFloat(index) * DesignMetrics.codeLineHeight) < 0.01)
            #expect(left.height == DesignMetrics.codeLineHeight)
            #expect(right.height == DesignMetrics.codeLineHeight)
        }
    }

    private func assertDrawnCode(image url: URL, grid: AlignedTextGridView, display: CompareDisplay, in snapshot: WindowSnapshot,
                                 dark: Bool) throws {
        let image = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
        let scale = snapshot.window.backingScaleFactor
        for (pane, column) in zip(grid.panes, display.columns) {
            let view = pane.textView
            let visible = view.visibleRect
            let sourceRows = view.rows(in: visible).filter { row in
                column.cells[row].kind == .equal && column.cells[row].text?.utf8.contains(where: { $0 > 0x20 }) == true
            }
            try #require(sourceRows.count >= 3)
            var ink = 0
            // Sample actual source rows, excluding the line numbers, fold labels and diff fills.
            for row in sourceRows {
                let rect = view.convert(view.rowFrame(row).intersection(visible), to: nil)
                let left = max(0, Int((rect.minX + DesignMetrics.tight) * scale))
                let right = min(image.pixelsWide, left + Int(min(220, rect.width - DesignMetrics.tight) * scale))
                let top = max(0, image.pixelsHigh - Int(ceil(rect.maxY * scale)))
                let bottom = min(image.pixelsHigh, image.pixelsHigh - Int(floor(rect.minY * scale)))
                for y in top..<max(top, bottom) {
                    for x in left..<max(left, right) {
                        guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.8 else { continue }
                        if dark ? color.redComponent > 0.62 : color.redComponent < 0.38 { ink += 1 }
                    }
                }
            }
            #expect(ink > 32, "The window image must include source text in \(column.side) (dark: \(dark))")
        }
    }

    private func scrollToRight(_ scroll: NSScrollView) {
        let clip = scroll.contentView
        let width = scroll.documentView?.frame.width ?? 0
        clip.scroll(to: clip.constrainBoundsRect(NSRect(x: width, y: clip.bounds.minY,
                                                        width: clip.bounds.width, height: clip.bounds.height)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func installText(_ path: String, base: [String], working: [String], in fixture: Fixture) async throws {
        let file = fixture.workingCopy.appendingPathComponent(path)
        func bytes(_ lines: [String]) -> Data { Data((lines.joined(separator: "\r\n") + "\r\n").utf8) }
        try bytes(base).write(to: file)
        _ = try await fixture.svn(["add", "--", path])
        _ = try await fixture.svn(["commit", "-m", "comparison geometry text", "--", path])
        try bytes(working).write(to: file)
    }
}
