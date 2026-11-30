import AppKit
import Observation
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct CommitWindowTests {
    @Test(arguments: [false, true])
    func composerSnapshotsAndNativeCommitRangeControls(dark: Bool) async throws {
        let appearance: WindowSnapshot.Appearance = dark ? .dark : .light
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let app = try await appWithFixtures([fixture])
        let changes = try #require(app.selected?.changes)
        let message = "补充服务的输入校验\n添加新功能示例"
        do {
            let real = try #require(changes.sections.first { $0.kind == .changes })
            if let excluded = real.rows.first(where: { changes.toggleIncludes([$0.path]) == true }) {
                await changes.toggleCommitPaths([excluded.path])?.value
            }
            changes.setSelection([])
            changes.setCommitMessage("")
            let window = WindowSnapshot(MainWindow(model: app), appearance: appearance)
            defer { window.close() }
            try await window.save("composer-disabled", milestone: "M2")
            #expect(changes.commitBlock == .missingMessage)
            #expect(window.window.frame.size == NSSize(width: 1440, height: 900))
            let content = try #require(window.window.contentView)
            let editor = try #require(content.descendants(of: CommitMessageTextView.self).first)
            #expect(editor.string.isEmpty)
            #expect(editor.allowsUndo)
            #expect(!editor.isContinuousSpellCheckingEnabled)
            let nativeOutline = try #require(content.descendants(of: ChangesOutlineTable.self).first)
            #expect(nativeOutline.selectedRowIndexes.isEmpty)
            #expect(nativeOutline.isEnabled)

            changes.setCommitMessage(message)
            try await window.save("composer-ready", milestone: "M2")
            #expect(changes.commitBlock == nil)
            #expect(changes.checkedCount == real.count)
            #expect(editor.string == message)
            let rowIndex = 2
            let cell = try #require(nativeOutline.view(atColumn: 0, row: rowIndex, makeIfNecessary: false))
            let checkbox = try #require(cell.descendants(of: NSButton.self).first { $0.accessibilityLabel() == "纳入提交" })
            #expect(checkbox.isEnabled)
            #expect(checkbox.state == .on)
            let (projected, notify) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
            withObservationTracking { _ = changes.outline.id } onChange: { notify.yield(true) }
            checkbox.performClick(nil)
            _ = try await firstEvent(in: projected)
            try await window.save("changes-excluded-tag", milestone: "M2")
            #expect(nativeOutline.selectedRowIndexes.isEmpty)
            #expect(changes.checkedCount == real.count - 1)
            guard case let .row(row) = changes.outline.roots.first?.children[rowIndex - 1].content else {
                Issue.record("Expected a file row")
                return
            }
            #expect(row.excluded)
            let section = try #require(nativeOutline.view(atColumn: 0, row: 0, makeIfNecessary: false))
            let aggregate = try #require(section.descendants(of: NSButton.self).first { $0.accessibilityLabel() == "纳入提交" })
            #expect(aggregate.state == .mixed)
            #expect(aggregate.isEnabled)

            if appearance == .dark {
                nativeOutline.selectRowIndexes(IndexSet([1, 2]), byExtendingSelection: false)
                let menu = try #require(nativeOutline.rowMenu?(2))
                let index = menu.indexOfItem(withTitle: "仅提交所选…")
                try #require(index >= 0)
                let (updated, announce) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
                withObservationTracking { _ = changes.outline.id } onChange: { announce.yield(true) }
                menu.performActionForItem(at: index)
                _ = try await firstEvent(in: updated)
                await window.layout()
                #expect(changes.checkedCount == 2)
                #expect(nativeOutline.selectedRowIndexes == IndexSet([1, 2]))
                #expect(window.window.firstResponder === editor)
                let scroll = try #require(editor.enclosingScrollView)
                let height = scroll.frame.height
                changes.rememberComposerEditorHeight(Double(height) + 32)
                await window.layout()
                #expect(scroll.frame.height == height + 32)
            }
        }
        await app.flushDrafts()
        #expect(FileManager.default.fileExists(atPath: sandbox.root.path))
    }
}
