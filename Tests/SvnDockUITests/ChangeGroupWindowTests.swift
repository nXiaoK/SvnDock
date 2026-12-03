import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct ChangeGroupWindowTests {
    @Test func dragAndDropMovesFilesBetweenGroupsAndRendersSnapshot() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let changes = copy.changes

        let realRows = try #require(changes.sections.first { $0.kind == .changes }?.rows)
        #expect(realRows.count >= 3)
        let firstPath = realRows[0].path
        let secondPath = realRows[1].path

        let groupA = try #require(changes.createGroup(named: "登录功能", initialPaths: [firstPath]))
        let groupB = try #require(changes.createGroup(named: "暂不提交"))
        await changes.commitOnlyGroup(groupA.id)?.value
        changes.setCommitMessage("登录功能模块调整")

        // Verify coordinator drag-and-drop moves secondPath into groupB.
        let coordinator = ChangesOutline.Coordinator(copy: copy)
        let scroll = coordinator.makeScrollView()
        let outline = try #require(scroll.documentView as? ChangesOutlineTable)
        coordinator.update(changes.outline, phase: changes.phase, selection: [secondPath],
                           expansion: changes.expansion, tree: false, sectionReveal: nil,
                           checksEnabled: true, increasedContrast: false, onFocusChanged: { _ in })

        let draggedNode = try #require(changes.outline.node(.path(secondPath)))
        let writer = try #require(coordinator.outlineView(outline, pasteboardWriterForItem: draggedNode))
        let pasteboard = NSPasteboard(name: .init("svndock-test-drag-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.writeObjects([writer])

        let targetNode = try #require(changes.outline.node(.group(groupB.id)))
        let dropInfo = TestDraggingInfo(pasteboard: pasteboard)
        let op = coordinator.outlineView(outline, validateDrop: dropInfo, proposedItem: targetNode, proposedChildIndex: -1)
        #expect(op == .move)
        #expect(coordinator.outlineView(outline, acceptDrop: dropInfo, item: targetNode, childIndex: -1))
        try await Task.sleep(for: .milliseconds(50))
        #expect(changes.committablePaths(inGroup: groupB.id) == [secondPath])

        // Capture visual snapshot of Changes pane with custom groups in Linear dark theme.
        var prefs = app.workspacePreferences
        prefs.theme = .linear
        prefs.appearance = .dark
        app.setWorkspacePreferences(prefs)
        let window = WindowSnapshot(MainWindow(model: app), appearance: .dark)
        defer { window.close() }
        try await window.save("changes-custom-groups-linear", milestone: "ChangeGroups")
    }
}

@MainActor
private final class TestDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 0 }
    var draggingFormation: NSDraggingFormation {
        get { .default }
        set {}
    }
    var animatesToDestination: Bool {
        get { false }
        set {}
    }
    var numberOfValidItemsForDrop: Int {
        get { 1 }
        set {}
    }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
