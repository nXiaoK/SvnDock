import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct DiffInspectorWindowTests {
    @Test
    func opensIndependentRevisionAndFileWindowsWithoutMutatingMainSelection() async throws {
        let fixture = try await Sandbox().fixture(.history, small: true)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        copy.setMode(.history)
        await copy.history.waitForPage()
        let revisions = copy.history.revisions.prefix(2).map(\.number)
        #expect(revisions.count == 2)
        let firstRev = revisions[0]
        let secondRev = revisions[1]

        // Select firstRev in main window, then open secondRev in an independent window.
        copy.history.setSelection([firstRev])
        await copy.history.detail.waitForDetail()
        await copy.history.detail.compare.waitForContent()

        let manager = DiffInspectorWindows()
        defer { manager.closeAll() }

        manager.openRevision(secondRev, in: copy, app: app)
        #expect(manager.openWindowCount == 1)
        // Re-opening the same revision deduplicates and brings existing window forward.
        manager.openRevision(secondRev, in: copy, app: app)
        #expect(manager.openWindowCount == 1)
        // Main window selection stays untouched.
        #expect(copy.history.selection == [firstRev])

        // Open a standalone history file diff window alongside the revision window.
        let file = try #require(copy.history.detail.selectedFile)
        manager.openHistoryFile(file, from: copy.history.detail, in: copy, app: app)
        #expect(manager.openWindowCount == 2)

        // Closing windows for the working copy cleans up all of its windows.
        manager.closeWindows(for: copy.id)
        #expect(manager.openWindowCount == 0)
    }

    @Test
    func capturesStandaloneRevisionAndFileWindowsInThemes() async throws {
        let sandbox = try Sandbox()
        async let historyFixture = sandbox.fixture(.history, small: true)
        async let changesFixture = sandbox.fixture(.eolNoise)
        let (hFix, cFix) = try await (historyFixture, changesFixture)
        let app = try await appWithFixtures([hFix, cFix])
        let historyCopy = try #require(app.workingCopies.first)
        let changesCopy = try #require(app.workingCopies.last)

        // 1. Standalone Revision Window (Linear Dark, 1280x840)
        historyCopy.setMode(.history)
        await historyCopy.history.waitForPage()
        let rev = try #require(historyCopy.history.revisions.first?.number)
        let standaloneDetail = historyCopy.history.makeStandaloneDetail(revision: rev)
        await standaloneDetail.waitForDetail()
        await standaloneDetail.compare.waitForContent()

        var preferences = app.workspacePreferences
        preferences.theme = .linear
        preferences.appearance = .dark
        app.setWorkspacePreferences(preferences)

        let revisionView = StandaloneRevisionWindowView(copy: historyCopy, app: app, detail: standaloneDetail)
        let revSnapshot = WindowSnapshot(revisionView, appearance: .dark, size: DiffInspectorWindows.defaultSize)
        defer { revSnapshot.close() }
        await revSnapshot.layout()
        let revURL = try await revSnapshot.save("standalone-revision-linear-dark", milestone: "DiffWindows")
        #expect(FileManager.default.fileExists(atPath: revURL.path))

        // 2. Standalone Working-Copy File Diff Window (Vercel Light, 1280x840)
        changesCopy.setMode(.changes)
        await changesCopy.changes.waitForRefresh()
        let modifiedRow = try #require(changesCopy.changes.sections.first { $0.kind == .changes }?.rows.first { $0.status == .modified })
        let standaloneCompare = try #require(changesCopy.changes.makeStandaloneCompare(for: modifiedRow.path))
        await standaloneCompare.waitForContent()

        preferences.theme = .vercel
        preferences.appearance = .light
        app.setWorkspacePreferences(preferences)

        let fileView = StandaloneFileCompareWindowView(copy: changesCopy, app: app, compare: standaloneCompare,
                                                       context: .changes, historyFile: nil)
        let fileSnapshot = WindowSnapshot(fileView, appearance: .light, size: DiffInspectorWindows.defaultSize)
        defer { fileSnapshot.close() }
        await fileSnapshot.layout()
        let fileURL = try await fileSnapshot.save("standalone-file-vercel-light", milestone: "DiffWindows")
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }
}
