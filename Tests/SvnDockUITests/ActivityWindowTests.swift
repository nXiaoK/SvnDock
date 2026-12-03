import AppKit
@testable import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct ActivityWindowTests {
    @Test func missingFixtureProducesAnInlineIssueAndAnExpandableActivityRecord() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.unicode)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let displaced = fixture.root.appendingPathComponent("displaced-working-copy")
        try FileManager.default.moveItem(at: fixture.workingCopy, to: displaced)
        await copy.refresh()
        #expect(copy.phase == .failed)
        let issue = try #require(copy.issues.first)
        #expect(issue.reason == .workingCopyUnavailable)
        #expect(issue.recovery == .retry)
        let failed = try #require(app.activity.records.first)
        #expect(failed.copyID == copy.id)
        #expect(failed.action == .refresh)
        #expect(failed.result == .failed)
        #expect(failed.commands.contains { $0.command == "info" })
        #expect(failed.commands.contains { !$0.outputTail.isEmpty })
        #expect(app.activity.hasUnreadFailures)

        for appearance in WindowSnapshot.Appearance.allCases {
            app.activity.setPanelPresented(false)
            let window = WindowSnapshot(MainWindow(model: app), appearance: appearance)
            defer { window.close() }
            try await window.save("issue-banner")
            #expect(window.window.attachedSheet == nil)
            #expect(window.window.contentView?.descendants(of: ChangesOutlineTable.self).first?.isEnabled == true)
            app.activity.setPanelPresented(true)
            app.activity.setExpanded(failed.id, expanded: true)
            try await window.save("activity-popover")
            #expect(window.window.childWindows?.isEmpty != false)
            #expect(app.activity.expanded.contains(failed.id))
            #expect(!app.activity.hasUnreadFailures)
        }

        try FileManager.default.moveItem(at: displaced, to: fixture.workingCopy)
        await copy.retry(issue)?.value
        #expect(copy.phase == .idle)
        #expect(copy.issues.isEmpty)
        #expect(app.activity.records.first?.result == .succeeded)
    }

    @Test func finishedOperationsLeaveTheRunningGroupOfAnOpenPanel() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        app.activity.setPanelPresented(true)
        let window = WindowSnapshot(ActivityPanel(center: app.activity), appearance: .light)
        defer { window.close() }
        await window.layout()
        let scope = app.activity.scope(copyID: copy.id, name: copy.name)
        var ids: [UUID] = []
        for _ in 0..<4 {
            ids.append(await scope.begin(.refresh, .classifying, nil, {}))
            await window.layout()
        }
        #expect(spinners(in: window) == 4)
        for id in ids {
            await scope.finish(id, .succeeded, nil)
            await window.layout()
        }
        #expect(app.activity.running.isEmpty)
        #expect(spinners(in: window) == 0)
    }

    private func spinners(in window: WindowSnapshot) -> Int {
        window.window.contentView?.descendants(of: NSProgressIndicator.self).count ?? 0
    }
}
