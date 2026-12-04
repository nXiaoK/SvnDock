import AppKit
import SwiftUI
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct RevisionHistoryWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesReverseMergeConfirmation(dark: Bool) async throws {
        let (copy, app, expected, fixture) = try await revisionWorkspace()
        let history = copy.history
        history.setSelection([expected.base])
        await history.detail.waitForDetail()
        await history.detail.compare.waitForContent()
        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
        defer { window.close() }
        await window.layout()
        let paths = try #require(window.window.contentView?.descendants(of: RevisionPathsTable.self).first)
        let menu = try #require(paths.rowMenu?(paths.selectedRow))
        let restore = menu.indexOfItem(withTitle: "把此文件恢复到本修订之前…")
        try #require(restore >= 0)
        menu.performActionForItem(at: restore)
        #expect(copy.historyConfirmation?.fileCount == 1)
        copy.cancelHistoryConfirmation()
        await window.layout()
        copy.requestReverseRevision()
        let confirmation = try #require(copy.historyConfirmation)
        #expect(confirmation.fileCount == 3)
        #expect(HistoryWriteCopy.explanation(confirmation).contains("3 个文件"))
        try await assertAndSaveRevision("reverse-merge-confirm", in: window, includingSheet: true)
        let sheet = try #require(window.window.attachedSheet)
        #expect(sheet.frame.width >= DesignMetrics.contentIdeal)
        #expect(sheet.frame.width < window.window.frame.width)
        copy.cancelHistoryConfirmation()
        await window.layout()
        #expect(copy.operation == nil)
        #expect(try Data(contentsOf: fixture.workingCopy.appendingPathComponent(expected.moved))
            .range(of: Data("lock.tryLock".utf8)) != nil)
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesComparisonBetweenTwoNativeSelections(dark: Bool) async throws {
        let (copy, app, expected, fixture) = try await revisionWorkspace()
        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
        defer { window.close() }
        await window.layout()
        let history = try historyTable(in: window)
        history.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        history.selectRowIndexes(IndexSet(integer: 5), byExtendingSelection: true)
        let detail = copy.history.detail
        await detail.waitForDetail()
        await detail.compare.waitForContent()
        try await assertAndSaveRevision("revision-range", in: window)
        #expect(copy.history.selection == [expected.base + 2, expected.base - 1])
        #expect(detail.entry?.range?.older == expected.base - 1)
        let view = try #require(window.window.contentView)
        #expect(view.descendants(of: RevisionPathsTable.self).first?.numberOfRows == 5)
        let grid = try #require(view.descendants(of: AlignedTextGridView.self).first)
        #expect(grid.panes.map { $0.textView.accessibilityLabel() } == ["r126", "r129"])
        #expect(FileManager.default.fileExists(atPath: fixture.workingCopy.path))
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesFileHistoryAndBlame(dark: Bool) async throws {
        let (copy, app, expected, fixture) = try await revisionWorkspace()
        let history = copy.history
        await copy.showFileHistory(ChangePath(expected.moved))?.value
        await history.detail.waitForDetail()
        await history.detail.compare.waitForContent()
        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
        defer { window.close() }
        try await assertAndSaveRevision("file-history", in: window, expectsIncoming: false)
        #expect(try historyTable(in: window).numberOfRows == expected.fileRevisions.count)
        #expect(history.detail.selectedFile?.localPath == ChangePath(expected.moved))

        let file = try #require(history.detail.selectedFile)
        await history.showBlame(for: file)?.value
        try await assertAndSaveRevision("blame", in: window, expectsIncoming: false)
        let rows = try #require(history.blame.lines)
        let table = try #require(window.window.contentView?.descendants(of: NSTableView.self).first {
            $0.numberOfColumns == 5 && $0.numberOfRows == rows.count
        })
        #expect(table.numberOfRows > 70)
        let first = try #require(rows.first)
        #expect(first.revision == 1)
        let codeColumn = try #require(table.tableColumns.last)
        let codeWidth = (first.code as NSString).size(withAttributes: [.font: DesignType.appKitCode(12)]).width
        #expect(codeColumn.width >= codeWidth + DesignMetrics.medium)
        let secondaryFont: [NSAttributedString.Key: Any] = [.font: DesignType.appKitSecondary]
        let authorWidth = try #require(rows.compactMap(\.author).map {
            ($0 as NSString).size(withAttributes: secondaryFont).width
        }.max())
        let dateWidth = try #require(rows.compactMap(\.date).map {
            (DesignFormat.historyDate($0) as NSString).size(withAttributes: secondaryFont).width
        }.max())
        #expect(table.tableColumns[2].width >= authorWidth)
        #expect(table.tableColumns[3].width >= dateWidth)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        await window.layout()
        await history.detail.waitForDetail()
        #expect(history.blame.version == nil)
        #expect(history.selection == [1])
        #expect(FileManager.default.fileExists(atPath: fixture.workingCopy.path))
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesRevisionDetailAndPathsTree(dark: Bool) async throws {
        let (copy, app, expected, fixture) = try await revisionWorkspace()
        let detail = copy.history.detail
        copy.history.setSelection([expected.base])
        await detail.waitForDetail()
        await detail.compare.waitForContent()
        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
        defer { window.close() }
        try await assertAndSaveRevision("revision-detail", in: window)
        let content = try #require(window.window.contentView)
        let paths = try #require(content.descendants(of: RevisionPathsTable.self).first)
        #expect(paths.numberOfRows == 3)
        #expect(detail.files.commonDirectory == "app/src/main")
        #expect(detail.files.roots.allSatisfy { !$0.directory.contains("app/src/main") })
        let filename = ChangePath(expected.moved).name
        let cell = try #require(paths.descendants(of: RevisionFileCell.self).first { $0.nameField.stringValue == filename })
        #expect(cell.nameField.frame.width >= cell.nameField.intrinsicContentSize.width - 0.5)
        let grid = try #require(content.descendants(of: AlignedTextGridView.self).first)
        #expect(grid.panes.count == 2)
        #expect(grid.panes.map { $0.textView.accessibilityLabel() } == ["r126", "r127"])

        await detail.setStyle(.tree)?.value
        try await assertAndSaveRevision("revision-paths-tree", in: window)
        #expect(paths.numberOfRows == 5)
        #expect(detail.files.roots.contains { $0.name == "java/com/example/commerce/orders/services/expiration/internal/jobs" })
        let treeCell = try #require(paths.descendants(of: RevisionFileCell.self).first { $0.nameField.stringValue == filename })
        #expect(treeCell.nameField.frame.width >= treeCell.nameField.intrinsicContentSize.width - 0.5)
        window.window.setFrame(NSRect(origin: window.window.frame.origin, size: DesignMetrics.windowMinimum), display: true)
        await window.layout()
        #expect(treeCell.nameField.frame.width >= treeCell.nameField.intrinsicContentSize.width - 0.5)
        await detail.setFileFilter("LockConfig")?.value
        await window.layout()
        #expect(detail.files.pathCount == 1)
        #expect(detail.selectedFile?.localPath == ChangePath(expected.moved))
        #expect(FileManager.default.fileExists(atPath: fixture.workingCopy.path))
    }

    @Test func historyPagesAndDetailsStayWithinMainActorBudget() async throws {
        let (copy, app, expected, fixture) = try await revisionWorkspace(small: false)
        // Each pane has its own host, as the columns of the main window do.
        let list = WindowSnapshot(HistoryPane(copy: copy, app: app).frame(width: DesignMetrics.contentIdeal),
                                  appearance: .light, orderForCapture: false)
        defer { list.close() }
        await list.layoutContent()
        #expect(!list.window.isVisible)
        let table = try #require(list.window.contentView?.descendants(of: HistoryListTable.self).first)
        #expect(table.numberOfRows > 0)
        let paging = MainActorHeartbeat()
        await copy.history.loadNextPage()?.value
        await list.layoutContent()
        let pageGap = try #require(await paging.stop())
        #expect(expected.head == 1_000)
        #expect(copy.history.revisions.count == 200)

        // The budget covers reading a revision while the list stays live. The detail views are timed below.
        let reading = MainActorHeartbeat()
        copy.history.setSelection([expected.base - 2])
        await copy.history.detail.waitForDetail()
        await copy.history.detail.compare.waitForContent()
        await list.layoutContent()
        let readGap = try #require(await reading.stop())
        #expect(copy.history.detail.compare.display != nil)

        let detail = WindowSnapshot(RevisionDetailPane(copy: copy, app: app), appearance: .light, orderForCapture: false)
        defer { detail.close() }
        // The first selection after mounting builds the detail views once. Later selections reuse them.
        let (mountGap, grid, paths) = try await open(expected.base, in: copy, list: list, detail: detail)
        #expect(grid.panes.count == 2)
        let nativeTexts = grid.panes.map(\.textView)
        let (detailGap, nextGrid, nextPaths) = try await open(expected.base - 1, in: copy, list: list, detail: detail)
        #expect(copy.history.detail.entry?.revision?.number == expected.base - 1)
        #expect(nextGrid === grid)
        #expect(nextPaths === paths)
        #expect(zip(nextGrid.panes.map(\.textView), nativeTexts).allSatisfy { $0 === $1 })
        if PerformanceBudget.isIsolated {
            #expect(pageGap <= .milliseconds(50))
            #expect(readGap <= .milliseconds(50))
        }
        print("M3 history: longest main-actor gaps — paging \(pageGap), revision read \(readGap); "
              + "detail views: first \(mountGap), next \(detailGap)")
        #expect(FileManager.default.fileExists(atPath: fixture.workingCopy.path))
    }

    @Test func revisionFilesLayoutAllowsDraggingDownRegardlessOfRowCount() {
        let twoFiles = RevisionFilesLayout(rowCount: 2, rowHeight: 28, availableHeight: 700, rememberedHeight: nil)
        #expect(twoFiles.defaultHeight == 56)
        #expect(twoFiles.height == 56)
        #expect(twoFiles.maximum == 510)
        #expect(twoFiles.clamped(twoFiles.height + 240) == 296)

        let draggedTwoFiles = RevisionFilesLayout(rowCount: 2, rowHeight: 28, availableHeight: 700, rememberedHeight: 360)
        #expect(draggedTwoFiles.height == 360)

        let manyFiles = RevisionFilesLayout(rowCount: 40, rowHeight: 28, availableHeight: 700, rememberedHeight: nil)
        #expect(manyFiles.defaultHeight == 224)
        #expect(manyFiles.maximum == 510)
        #expect(manyFiles.clamped(manyFiles.height + 250) == 474)
        #expect(manyFiles.clamped(900) == 510)
        #expect(manyFiles.clamped(10) == 56)

        let tinyPane = RevisionFilesLayout(rowCount: 2, rowHeight: 28, availableHeight: 210, rememberedHeight: nil)
        #expect(tinyPane.minimum <= tinyPane.maximum)
        #expect(tinyPane.height >= tinyPane.minimum)
        #expect(tinyPane.height <= tinyPane.maximum)
    }

    private func open(_ revision: Int, in copy: WorkingCopyModel, list: WindowSnapshot, detail: WindowSnapshot) async throws
        -> (Duration, AlignedTextGridView, RevisionPathsTable) {
        let heartbeat = MainActorHeartbeat()
        copy.history.setSelection([revision])
        await copy.history.detail.waitForDetail()
        await copy.history.detail.compare.waitForContent()
        await list.layoutContent()
        await detail.layoutContent()
        let content = try #require(detail.window.contentView)
        let grid = try #require(content.descendants(of: AlignedTextGridView.self).first)
        await grid.waitForLayoutPreparation()
        let gap = try #require(await heartbeat.stop())
        return (gap, grid, try #require(content.descendants(of: RevisionPathsTable.self).first))
    }
}

@MainActor
func revisionWorkspace(small: Bool = true) async throws -> (WorkingCopyModel, AppModel, HistoryFixtureExpected, Fixture) {
    let fixture = try await Sandbox().fixture(.history, small: small)
    let expected: HistoryFixtureExpected = try fixture.expected()
    let app = try await appWithFixtures([fixture])
    let copy = try #require(app.selected)
    copy.setMode(.history)
    await copy.history.waitForPage()
    // Keep the disposable checkout alive for every read after this helper returns.
    return (copy, app, expected, fixture)
}

@MainActor
func assertAndSaveRevision(_ name: String, in window: WindowSnapshot, includingSheet: Bool = false,
                           expectsIncoming: Bool = true) async throws {
    await window.layout()
    if let grid = window.window.contentView?.descendants(of: AlignedTextGridView.self).first {
        await grid.waitForLayoutPreparation()
    }
    let png = try await window.save(name, milestone: "M3", includingSheet: includingSheet)
    try assertHistoryPNG(png)
    if expectsIncoming {
        let scroll = try #require(historyTable(in: window).enclosingScrollView)
        #expect(try window.bannerDefects(above: scroll, in: includingSheet ? nil : png).isEmpty)
    }
}
