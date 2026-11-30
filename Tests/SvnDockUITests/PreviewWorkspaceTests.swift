import AppKit
@testable import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
struct PreviewWorkspaceTests {
    @Test func previewRestoresColumnWidthsWithoutAnAppKitAutosaveName() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.unicode)
        let app = try await appWithFixtures([fixture])
        let first = WindowSnapshot(MainWindow(model: app, restoresColumns: true), appearance: .light)
        defer { first.close() }
        await first.layout()
        let firstSplit = try splitView(in: first)
        #expect(firstSplit.autosaveName == nil)
        #expect(!first.window.isRestorable)
        firstSplit.setPosition(265, ofDividerAt: 0)
        firstSplit.setPosition(675, ofDividerAt: 1)
        await first.layout()
        let desired = try #require(app.columnWidths)
        #expect(desired.sidebar >= 250)
        #expect(desired.content >= 370)
        await app.waitForSavedColumnWidths()
        first.close()

        let reopened = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory)
        await reopened.start()
        #expect(reopened.columnWidths == desired)
        let second = WindowSnapshot(MainWindow(model: reopened, restoresColumns: true), appearance: .light)
        defer { second.close() }
        await second.layout()
        let secondSplit = try splitView(in: second)
        let panes = secondSplit.arrangedSubviews.map(\.frame)
        #expect(abs(panes[0].width - desired.sidebar) <= 1)
        #expect(abs(panes[1].maxX - max(panes[0].maxX, panes[1].minX) - desired.content) <= 1)
        #expect(secondSplit.autosaveName == nil)
        print("M1 Preview restores \(desired.sidebar) pt sidebar and \(desired.content) pt content")
    }

    private func splitView(in window: WindowSnapshot) throws -> NSSplitView {
        try #require(window.window.contentView?.descendants(of: NSSplitView.self).first { $0.arrangedSubviews.count == 3 })
    }
}
