import AppKit
import Observation
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct CommitWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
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
            await app.selected?.waitForCommitOptions()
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
                window.window.makeFirstResponder(nil)
                await window.layoutContent()
            }
        }
        await app.flushDrafts()
        #expect(FileManager.default.fileExists(atPath: sandbox.root.path))
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesCommitProgressAndSuccess(dark: Bool) async throws {
        let appearance: WindowSnapshot.Appearance = dark ? .dark : .light
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.eolNoise, small: true)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let changes = copy.changes
        let message = "保留仓库换行符，提交服务校验"
        changes.setCommitMessage(message)
        await copy.waitForCommitOptions()
        #expect(copy.lineEndingPreview.eligibleCount == 3)
        #expect(changes.keepsRepositoryLineEndings)

        let gate = try CommitHookGate(fixture, phase: .beforeCommit)
        let ready = gate.observe()
        defer { ready.task.cancel() }
        let window = WindowSnapshot(MainWindow(model: app), appearance: appearance)
        defer { window.close() }
        await window.layout()
        let content = try #require(window.window.contentView)
        let editor = try #require(content.descendants(of: CommitMessageTextView.self).first)
        #expect(editor.isEditable)
        let write = try #require(copy.commit())
        defer { copy.stopWrite() }
        _ = try await firstEvent(in: ready.events)
        while copy.operation?.stage != .awaitingServer {
            let (updated, announce) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
            withObservationTracking { _ = copy.operation } onChange: { announce.yield(true) }
            _ = try await firstEvent(in: updated)
        }
        try await window.save("commit-progress", milestone: "M2")
        #expect(copy.operation?.processed == 4)
        #expect(copy.operation?.total == 4)
        #expect(copy.operation?.canStop == true)
        #expect(editor.string == message)
        #expect(!editor.isEditable)
        let outline = try #require(content.descendants(of: ChangesOutlineTable.self).first)
        #expect(outline.isEnabled)
        let boxes = outline.descendants(of: NSButton.self).filter { $0.accessibilityLabel() == "纳入提交" }
        #expect(!boxes.isEmpty)
        #expect(boxes.allSatisfy { !$0.isEnabled })
        #expect(app.activity.running.contains { $0.action == .commit && $0.write?.total == 4 })

        try await gate.allowCommit()
        await write.value
        try await window.save("commit-success", milestone: "M2")
        let summary = try #require(copy.shownCommitSummary)
        #expect(summary.revision == 2)
        #expect(summary.count == 4)
        #expect(CommitResultPane(copy: copy, summary: summary).title == "已提交为 r2")
        #expect(editor.isEditable)
        #expect(editor.string.isEmpty)
        #expect(changes.recentCommitMessages == [message])
        #expect(copy.counts?.lineEndings == 100)
        #expect(copy.lineEndingPreview.eligibleCount == 0)
        await copy.showHistory(at: summary.revision)?.value
        #expect(copy.mode == .history)
        #expect(copy.history.selection == [summary.revision])
        await app.flushDrafts()
        #expect(FileManager.default.fileExists(atPath: sandbox.root.path))
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesRecoverableOutOfDateCommit(dark: Bool) async throws {
        let appearance: WindowSnapshot.Appearance = dark ? .dark : .light
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.incoming)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        await copy.changes.onlyCommitPaths([ChangePath("docs/page0.md")])?.value
        copy.changes.didFocusCommitMessage(try #require(copy.changes.commitFocusRequest))
        copy.changes.setCommitMessage("修改页面标题")
        await copy.commit()?.value
        let issue = try #require(copy.issues.first)
        #expect(issue.reason == .outOfDate)
        #expect(copy.canRecover(issue))
        #expect(issue.recovery.map(IssueCopy.recovery) == "更新后重试")
        #expect(copy.changes.checkedCount == 1)
        let window = WindowSnapshot(MainWindow(model: app), appearance: appearance)
        defer { window.close() }
        try await window.save("commit-out-of-date", milestone: "M2")
        try await window.save("issue-out-of-date", milestone: "M2")
        let editor = try #require(window.window.contentView?.descendants(of: CommitMessageTextView.self).first)
        #expect(editor.string == "修改页面标题")
        #expect(editor.isEditable)
        #expect(copy.lastCommitResult == .notCommitted(verified: false))

        copy.dismissIssue(issue)
        copy.dismissCommitNotice()
        let parent = ChangePath("draft")
        let child = ChangePath("draft/page2.md")
        _ = try await fixture.svn(["copy", "--", "docs", parent.value])
        try Data("# Revised page\n".utf8).write(to: fixture.workingCopy.appendingPathComponent(child.value))
        await copy.refresh()
        await copy.changes.onlyCommitPaths([child])?.value
        copy.changes.setCommitMessage("修改副本中的页面标题")
        await copy.waitForCommitOptions()
        #expect(copy.changes.commitBlock == .missingParent(parent))
        #expect(!copy.canCommit)
        #expect(copy.changes.checkedCount == 1)
        try await window.save("commit-missing-parent", milestone: "M2")
        #expect(editor.string == "修改副本中的页面标题")

        let reviewed = ChangePath("docs/page1.md")
        await copy.changes.onlyCommitPaths([reviewed])?.value
        copy.changes.setCommitMessage("补充页面说明")
        await copy.waitForCommitOptions()
        _ = try await fixture.svn(["delete", "--force", "--", reviewed.value])
        try #require(copy.changes.sections.first { $0.kind == .changes }?.rows.first { $0.path == reviewed }?.status == .modified)
        let commit = try #require(copy.commit())
        await commit.value
        let changed = try #require(copy.issues.first { $0.action == .commit && $0.reason == .changedOnDisk })
        #expect(changed.recovery == .editAndRetry)
        #expect(IssueCopy.compactMessage(changed) == "请重新核对提交范围")
        #expect(copy.lastCommitResult == .notCommitted(verified: false))
        #expect(copy.changes.sections.first { $0.kind == .changes }?.rows.first { $0.path == reviewed }?.status == .deleted)
        try await window.save("commit-status-changed", milestone: "M2")
        #expect(editor.string == "补充页面说明")
        #expect(editor.isEditable)
        await app.flushDrafts()
        #expect(FileManager.default.fileExists(atPath: sandbox.root.path))
    }
}
