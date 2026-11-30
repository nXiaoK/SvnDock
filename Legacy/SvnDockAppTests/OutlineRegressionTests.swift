import AppKit
import SwiftUI
import XCTest
@testable import SvnDockApp

final class OutlineRegressionTests: XCTestCase {
    @MainActor
    func testStatusRemainsReadableInActiveAndInactiveSelection() throws {
        let entry = SvnDockStatusEntry(workingCopyID: UUID(), relativePath: "file.swift", nodeKind: .file, status: .modified)
        let item = StatusOutlineView.Item(path: entry.relativePath)
        item.node = .init(path: entry.relativePath, name: entry.fileName, entry: entry, children: [], itemCount: 1)
        let cell = StatusOutlineView.StatusCell()
        cell.configure(item)
        let status = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "M" })
        cell.backgroundStyle = .emphasized
        cell.setSelected(true)
        XCTAssertEqual(status.textColor, .alternateSelectedControlTextColor)
        cell.backgroundStyle = .normal
        XCTAssertEqual(status.textColor, .labelColor)
        cell.setSelected(false)
        XCTAssertEqual(status.textColor, NSColor(SvnDockTheme.modified))
    }

    @MainActor
    func testVirtualizedTreeKeepsAllRowsAndNativeDisclosure() throws {
        _ = NSApplication.shared
        let copyID = UUID()
        let entries = (0..<2_100).map {
            SvnDockStatusEntry(workingCopyID: copyID, relativePath: "src/file-\($0).swift", nodeKind: .file, status: .modified)
        }
        var selected = Set<String>()
        var collapsed = Set<String>()
        var groupPath: String?
        let view = StatusOutlineView(tree: SvnDockStatusTree(entries: entries), revision: 1, isFlat: false,
            selectedIDs: Binding(get: { selected }, set: { selected = $0 }),
            presentationGroupPath: Binding(get: { groupPath }, set: { groupPath = $0 }),
            collapsedPaths: Binding(get: { collapsed }, set: { collapsed = $0 }),
            canExpand: { _ in false }, expand: { _ in }, directoryNotice: { _ in nil },
            open: { _ in }, menu: { _ in NSMenu() })
        let coordinator = view.makeCoordinator()
        let outline = StatusOutlineView.Outline()
        let column = NSTableColumn(identifier: .init("path"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.update(outline)
        XCTAssertEqual(outline.numberOfRows, 2_101)
        let parent = try XCTUnwrap(outline.item(atRow: 0))
        XCTAssertTrue(coordinator.outlineView(outline, shouldSelectItem: parent))
        outline.collapseItem(parent)
        XCTAssertEqual(outline.numberOfRows, 1)
        XCTAssertTrue(collapsed.contains("src"))
        outline.expandItem(parent)
        XCTAssertEqual(outline.numberOfRows, 2_101)
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        XCTAssertEqual(selected.count, 1)
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertTrue(selected.isEmpty)
        XCTAssertEqual(groupPath, "src")
        XCTAssertEqual(outline.selectionHighlightStyle, .regular)
    }
}
