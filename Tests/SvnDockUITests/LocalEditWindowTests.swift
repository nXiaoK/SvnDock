import AppKit
import Observation
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct LocalEditWindowTests {
    @Test func capturesMissingSectionAndRevertLight() async throws { try await captureMissing(dark: false) }
    @Test func capturesMissingSectionAndRevertDark() async throws { try await captureMissing(dark: true) }
    @Test func capturesHoveredRevertAndUndoLight() async throws { try await captureHoveredRevert(dark: false) }
    @Test func capturesHoveredRevertAndUndoDark() async throws { try await captureHoveredRevert(dark: true) }

    private func captureMissing(dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.missing)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let path = ChangePath("lib/vendor")
        copy.changes.setExpanded(.section(.missing), to: true)
        copy.changes.setSelection([path])
        await copy.changes.compare.waitForContent()
        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
        defer { window.close() }
        try await window.save("missing-section", milestone: "M2")
        let outline = try #require(window.window.contentView?.descendants(of: ChangesOutlineTable.self).first)
        #expect(outline.numberOfRows == 3)
        #expect(outline.rect(ofRow: 1).height == DesignMetrics.fileRowHeight)
        let menu = try #require(outline.rowMenu?(1))
        #expect(menu.items.contains { $0.title == "标记为删除…" })
        #expect(menu.items.contains { $0.title == "从磁盘恢复…" })
        #expect(outline.rowMenu?(2)?.items.contains { $0.title == "清理缺失的新增记录…" } == true)

        try await copy.confirmRestoreMissingForSnapshot(path)
        let added = fixture.workingCopy.appendingPathComponent("lib/vendor/pkg00/module00.py")
        try Data("fixture local edit\n".utf8).write(to: added)
        await copy.refresh()
        let file = ChangePath("lib/vendor/pkg00/module00.py")
        copy.changes.setSelection([file])
        await copy.changes.compare.waitForContent()
        copy.performLocal(.revert, at: [file])
        let request = try #require(copy.localConfirmation)
        #expect(request.itemCount == 1)
        #expect(LocalEditCopy.warning(request.action).contains("无法撤销"))
        try await window.save("revert-confirm", milestone: "M2", includingSheet: true)
        #expect(window.window.frame.size == NSSize(width: 1440, height: 900))
        let sheet = try #require(window.window.attachedSheet)
        #expect(sheet.frame.width >= DesignMetrics.contentIdeal)
        copy.cancelLocalConfirmation()
        await window.layout()
        #expect(try Data(contentsOf: added) == Data("fixture local edit\n".utf8))
    }

    private func captureHoveredRevert(dark: Bool) async throws {
        struct Expected: Decodable { let contentChanged: [String] }
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let expected: Expected = try fixture.expected()
        let path = ChangePath(try #require(expected.contentChanged.first))
        let file = fixture.workingCopy.appendingPathComponent(path.value)
        let bytes = try Data(contentsOf: file)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        copy.changes.setSelection([path])
        await copy.changes.compare.waitForContent()
        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
        defer { window.close() }
        await window.layout()
        let grid = try #require(window.window.contentView?.descendants(of: AlignedTextGridView.self).first)
        let display = try #require(copy.changes.compare.display)
        let hunk = try #require(display.changes.first)
        let pane = try #require(grid.panes.last)
        let row = pane.textView.convert(pane.textView.rowFrame(hunk.lowerBound), to: grid)
        grid.updateHunkHover(at: NSPoint(x: grid.bounds.midX, y: row.midY))
        let button = try #require(grid.hunkRevertButton)
        #expect(button.title == "还原此块")
        #expect(!button.isHidden)
        #expect(grid.bounds.contains(button.frame))
        try await window.save("hunk-revert-hover", milestone: "M2")

        let undoManager = try #require(window.window.undoManager)
        let (completed, signal) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        withObservationTracking { _ = copy.hunkUndoID } onChange: { signal.yield(true) }
        button.performClick(nil)
        _ = try await firstEvent(in: completed)
        while copy.operation != nil {
            let (changes, activity) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
            withObservationTracking { _ = copy.operation } onChange: { activity.yield(true) }
            _ = try await firstEvent(in: changes)
        }
        await window.layout()
        #expect(try Data(contentsOf: file) != bytes)
        #expect(undoManager.canUndo)
        undoManager.undo()
        while copy.operation != nil {
            let (changes, activity) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
            withObservationTracking { _ = copy.operation } onChange: { activity.yield(true) }
            _ = try await firstEvent(in: changes)
        }
        #expect(try Data(contentsOf: file) == bytes)
        #expect(copy.hunkUndoID == nil)
    }
}

private extension WorkingCopyModel {
    func confirmRestoreMissingForSnapshot(_ path: ChangePath) async throws {
        performLocal(.restoreMissing, at: [path])
        await confirmLocal(try #require(localConfirmation))?.value
    }
}
