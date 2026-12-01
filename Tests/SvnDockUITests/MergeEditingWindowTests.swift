import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct MergeEditingWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesInlineMergeEditor(dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.mergeLayout, small: true)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let model = try await openMerge(copy, at: "src/Rules.txt")
        let window = WindowSnapshot(MergeWindowContent(copy: copy), appearance: dark ? .dark : .light)
        defer { window.close() }
        let grid = try await mergeGrid(in: window)
        let initialBlock = try #require(model.currentBlock)
        let actions = try #require(grid.mergeControls?.rows[initialBlock])
        actions.bar.edit.performClick(nil)
        await model.waitForLayout()
        _ = try await mergeGrid(in: window)
        let editor = try #require(grid.mergeControls?.editor)
        #expect(editor.text.string.contains("use local policy"))
        #expect(grid.panes[1].frame.contains(editor.frame))
        let edited = try #require(model.display?.blocks[initialBlock].editorRows)
        let native = grid.panes[1].textView
        let top = native.convert(native.rowFrame(edited.lowerBound), to: grid).minY
        #expect(abs(editor.frame.minY - top) <= 1)
        try assertAlignment(grid, display: try #require(model.display))
        try await captureMerge("merge-block-edit", in: window)

        #expect(editor.text.isEditable)
        #expect(model.blockEdit?.block == initialBlock)
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesFreeMergeEditor(dark: Bool) async throws {
        let fixture = try await Sandbox().fixture(.mergeLayout, small: true)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let model = try await openMerge(copy, at: "src/Rules.txt")
        let window = WindowSnapshot(MergeWindowContent(copy: copy), appearance: dark ? .dark : .light)
        defer { window.close() }
        _ = try await mergeGrid(in: window)
        model.setMode(.free)
        await model.waitForEditor()
        let original = try #require(model.freeEdit?.result)
        #expect(original.contains("<<<<<<< .mine"))
        #expect(original.contains("||||||| .base"))
        #expect(original.contains(">>>>>>> .theirs"))
        #expect(model.hasConflictMarkers)
        await window.layout()
        let resultEditor = try #require(window.window.contentView?.descendants(of: MergeEditorScrollView.self)
            .first { $0.text.isEditable })
        #expect(resultEditor.text.string == original)
        try await captureMerge("merge-free-edit", in: window)

        let panes = try #require(window.window.contentView?.descendants(of: FreeMergePanes.self).first)
        let editors = panes.descendants(of: MergeEditorScrollView.self)
        #expect(editors.count == 3)
        #expect(editors.filter { $0.text.isEditable }.count == 1)
        #expect(editors.allSatisfy { panes.bounds.contains($0.frame) })

        let save = try #require(copy.saveConflict())
        await save.value
        let problem = try #require(model.saveProblem)
        #expect(MergeCopy.saveProblem(problem) == "结果中仍有冲突标记。请删除它们后再保存。")
        await window.layout()
        let gap = DesignMetrics.comparePaneHeaderHeight + DesignMetrics.paneSeparator
        #expect(try window.bannerDefects(above: panes, gap: gap).isEmpty)
    }
}
