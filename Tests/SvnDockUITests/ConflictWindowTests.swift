import AppKit
import SvnDockFeatures
import SvnDockShared
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct ConflictWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesChangesWithoutConflictCopies(_ dark: Bool) async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.conflicts)
        try Data("notes".utf8).write(to: fixture.workingCopy.appendingPathComponent("notes.mine"))
        let location = SharedLocation(paths: sandbox.paths)
        let registration = RegisteredWorkingCopy(id: UUID(), path: fixture.workingCopy.path, name: "Conflicts", order: 0)
        try await WorkingCopyRegistry(location: location).save([registration])
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory, sharedChanges: NoBadgeNotification())
        await app.start()
        let copy = try #require(app.selected)
        #expect(copy.counts?.conflicts == 4)
        #expect(copy.counts?.unversioned == 1)
        let badges = try #require(location.readBadgeSnapshot(for: copy.id))
        #expect(badges.items.filter { $0.status == .unversioned }.map(\.path) == ["notes.mine"])
        copy.changes.setSelection([ChangePath("src/Invoice.java")])
        await copy.conflict.waitForDescription()

        let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
        defer { window.close() }
        try await window.save("changes-conflicts", milestone: "M6")
        let outline = try #require(window.window.contentView?.descendants(of: ChangesOutlineTable.self).first)
        #expect(outline.numberOfRows == 7)
        #expect(outline.selectedRow > 0)
    }

    @Test func capturesConflictDescription() async throws {
        let fixture = try await Sandbox().fixture(.conflicts, interrupted: true)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        let path = ChangePath("src/Invoice.java")
        #expect(copy.changes.hasIncompleteUpdate)
        #expect(copy.counts?.conflicts == 4)
        #expect(copy.changes.toggleIncludes([path]) == nil)
        #expect(copy.commitConflictCount == 4)
        copy.changes.setSelection([path])
        await copy.conflict.waitForDescription()
        let description = try #require(copy.conflict.description)
        #expect(description.path == path)
        #expect(description.sources.map(\.kind) == [.text])
        #expect(description.sources.first?.baseRevision == 1)
        #expect(description.sources.first?.incomingRevision == 2)
        #expect(copy.changes.compare.row == nil)

        for dark in WindowSnapshot.testDarkModes {
            let window = WindowSnapshot(MainWindow(model: app), appearance: dark ? .dark : .light)
            defer { window.close() }
            let png = try await window.save("conflict-description", milestone: "M4")
            let outline = try #require(window.window.contentView?.descendants(of: ChangesOutlineTable.self).first)
            let row = outline.selectedRow
            #expect(row > 0)
            #expect(outline.rect(ofRow: row).height == DesignMetrics.fileRowHeight)
            #expect(outline.rowMenu?(row)?.items.contains { $0.title == ConflictCopy.resolve } == true)
            let scroll = try #require(outline.enclosingScrollView)
            #expect(try window.bannerDefects(above: scroll, in: png).isEmpty)
            let image = try #require(NSBitmapImageRep(data: Data(contentsOf: png)))
            #expect(window.window.frame.size == NSSize(width: 1440, height: 900))
            #expect(image.pixelsWide == Int(window.window.frame.width * window.window.backingScaleFactor))
            #expect(image.pixelsHigh == Int(window.window.frame.height * window.window.backingScaleFactor))
        }

        await copy.update()?.value
        #expect(!copy.changes.hasIncompleteUpdate)
    }
}

private struct NoBadgeNotification: SharedChangePosting {
    func postChange() {}
}
