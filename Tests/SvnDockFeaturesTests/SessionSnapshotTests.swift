import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct SessionSnapshotTests {
    @Test func restoresTheWorkingCopyBeforeAnOperationAndCanUndoTheRestore() async throws {
        let fixture = try await Sandbox().fixture(.missing)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let missing = ChangePath("lib/vendor")
        let before = try await status(fixture)

        copy.performLocal(.markDeleted, at: [missing])
        await copy.confirmLocal(try #require(copy.localConfirmation))?.value
        let deleted = try await status(fixture)
        #expect(deleted != before)
        let later = fixture.workingCopy.appendingPathComponent("later.txt")
        try Data("written after the operation\n".utf8).write(to: later)
        let record = try #require(app.activity.records.first { $0.action == .markDeleted })
        #expect(app.canRestoreSnapshot(record))

        await app.restoreSnapshot(record)?.value
        #expect(copy.issues.isEmpty)
        #expect(try await status(fixture) == before)
        #expect(!FileManager.default.fileExists(atPath: later.path))

        let restore = try #require(app.activity.records.first { $0.action == .restoreSnapshot })
        #expect(restore.result == .succeeded)
        await app.restoreSnapshot(restore)?.value
        #expect(copy.issues.isEmpty)
        #expect(FileManager.default.fileExists(atPath: later.path))
        let undone = try await status(fixture)
        #expect(undone.contains("later.txt"))
        #expect(undone.replacingOccurrences(of: "?       later.txt\n", with: "") == deleted)

        await copy.performLocal(.cleanup)?.value
        #expect(copy.issues.isEmpty)
        #expect(app.activity.records.first?.action == .cleanup)
    }

    @Test func keepsSnapshotsOnlyForTheRunningSession() async throws {
        let fixture = try await Sandbox().fixture(.missing)
        let directory = fixture.sandbox.paths.state.appendingPathComponent("Snapshots", isDirectory: true)
        let earlier = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: true)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.performLocal(.cleanup)?.value
        let record = try #require(app.activity.records.first { $0.action == .cleanup })
        #expect(app.canRestoreSnapshot(record))
        try await Task.sleep(for: .milliseconds(200))
        let sessions = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(sessions.count == 1)
        #expect(!sessions.contains(earlier.lastPathComponent))

        await app.discardSessionSnapshots()
        #expect(!app.canRestoreSnapshot(record))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func purgesRecordedExternalContainersFromEarlierSessions() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SvnDock-SnapPurge-\(UUID().uuidString)", isDirectory: true)
        let snapshotsBase = root.appendingPathComponent("Snapshots", isDirectory: true)
        let earlierSession = snapshotsBase.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let externalContainer = root.appendingPathComponent("ExternalContainer", isDirectory: true)
        try FileManager.default.createDirectory(at: earlierSession, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalContainer, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let manifest = earlierSession.appendingPathComponent("external-containers.json")
        try JSONEncoder().encode([externalContainer.path]).write(to: manifest)

        let store = SessionSnapshotStore(base: snapshotsBase)
        await store.purgeEarlierSessions()
        #expect(!FileManager.default.fileExists(atPath: earlierSession.path))
        #expect(!FileManager.default.fileExists(atPath: externalContainer.path))
    }

    @Test func retainsExternalContainerManifestWhenVolumeIsUnmounted() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SvnDock-SnapUnmounted-\(UUID().uuidString)", isDirectory: true)
        let snapshotsBase = root.appendingPathComponent("Snapshots", isDirectory: true)
        let earlierSession = snapshotsBase.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let localClone = earlierSession.appendingPathComponent("local-clone", isDirectory: true)
        try FileManager.default.createDirectory(at: localClone, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let unmountedPath = "/Volumes/SvnDock-Unmounted-\(UUID().uuidString)/container"
        let manifest = earlierSession.appendingPathComponent("external-containers.json")
        try JSONEncoder().encode([unmountedPath]).write(to: manifest)

        let store = SessionSnapshotStore(base: snapshotsBase)
        await store.purgeEarlierSessions()
        #expect(!FileManager.default.fileExists(atPath: localClone.path))
        #expect(FileManager.default.fileExists(atPath: manifest.path))
        let retained = try JSONDecoder().decode([String].self, from: Data(contentsOf: manifest))
        #expect(retained == [unmountedPath])
    }

    @Test func restoresRevisionsAndConflictsFromBeforeAnUpdate() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let page = fixture.workingCopy.appendingPathComponent("docs/page9.md")
        try Data("local page\n".utf8).write(to: page)
        let before = try await state(fixture)

        await copy.update()?.value
        let updated = try await state(fixture)
        #expect(updated != before)
        #expect(updated.contains("C"))
        #expect(copy.latestUpdate != nil)
        let record = try #require(app.activity.records.first { $0.action == .update })
        #expect(app.canRestoreSnapshot(record))

        await app.restoreSnapshot(record)?.value
        #expect(copy.issues.isEmpty)
        #expect(copy.latestUpdate == nil)
        #expect(try await state(fixture) == before)
        #expect(try String(contentsOf: page, encoding: .utf8) == "local page\n")
    }

    @Test func takesNoSnapshotForAnUpdateThatChangesNothing() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)

        await copy.update()?.value
        let first = try #require(app.activity.records.first { $0.action == .update })
        #expect(app.canRestoreSnapshot(first))
        let current = try await state(fixture)

        await copy.update()?.value
        let second = try #require(app.activity.records.first { $0.action == .update })
        #expect(second.id != first.id)
        #expect(second.result == .succeeded)
        #expect(!app.canRestoreSnapshot(second))
        #expect(app.canRestoreSnapshot(first))
        #expect(try await state(fixture) == current)
    }

    @Test func snapshotsAnUpToDateCopyWhoseMissingFilesTheUpdateRestores() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.update()?.value
        let page = fixture.workingCopy.appendingPathComponent("docs/page9.md")
        try FileManager.default.removeItem(at: page)
        await copy.refresh()

        await copy.update()?.value
        let record = try #require(app.activity.records.first { $0.action == .update })
        #expect(app.canRestoreSnapshot(record))
        #expect(FileManager.default.fileExists(atPath: page.path))
    }

    @Test func checksEveryServerAfterLaunchWithoutUpdating() async throws {
        let sandbox = try Sandbox()
        async let behind = sandbox.fixture(.incoming)
        async let other = sandbox.fixture(.missing)
        let (fixture, current) = try await (behind, other)
        let app = try await writeFixtureApp([fixture, current])
        let before = try await state(fixture)
        #expect(app.workingCopies.allSatisfy { $0.incoming == nil })

        await app.checkServersAfterLaunch()
        let copy = try #require(app.workingCopies.first)
        #expect(copy.incoming?.count == 3)
        #expect((copy.incoming?.pendingRevisions ?? 0) > 0)
        #expect(app.workingCopies.last?.incoming?.count == 0)
        #expect(app.workingCopies.last?.incoming?.pendingRevisions == nil)
        #expect(try await state(fixture) == before)
        #expect(!app.activity.records.contains { $0.action == .update })
    }

    @Test func refusesToRestoreWhenTheCurrentStateCannotBeSaved() async throws {
        let fixture = try await Sandbox().fixture(.missing)
        let directory = fixture.sandbox.paths.state.appendingPathComponent("Snapshots", isDirectory: true)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.performLocal(.cleanup)?.value
        let record = try #require(app.activity.records.first { $0.action == .cleanup })
        #expect(app.canRestoreSnapshot(record))
        let later = fixture.workingCopy.appendingPathComponent("later.txt")
        try Data("written after the operation\n".utf8).write(to: later)
        let session = try #require(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: session.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: session.path) }

        await app.restoreSnapshot(record)?.value
        #expect(!copy.issues.isEmpty)
        #expect(FileManager.default.fileExists(atPath: later.path))
        #expect(app.activity.records.first { $0.action == .restoreSnapshot }?.result == .failed)
    }

    @Test func restoresTheOldestRetainedSnapshot() async throws {
        let fixture = try await Sandbox().fixture(.missing)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        for _ in 0..<SessionSnapshotStore.perCopyLimit { await copy.performLocal(.cleanup)?.value }
        let oldest = try #require(app.activity.records.last { $0.action == .cleanup })
        #expect(app.canRestoreSnapshot(oldest))
        let later = fixture.workingCopy.appendingPathComponent("later.txt")
        try Data("written after the operation\n".utf8).write(to: later)

        await app.restoreSnapshot(oldest)?.value
        #expect(copy.issues.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: later.path))
    }

    @Test func doesNotRestoreAParentOfAnotherRegisteredCopy() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.missing)
        let nested = try await sandbox.fixture(.incoming)
        let inner = fixture.workingCopy.appendingPathComponent("inner", isDirectory: true)
        try FileManager.default.moveItem(at: nested.workingCopy, to: inner)
        try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).save([
            .init(id: UUID(), path: fixture.workingCopy.path, name: "outer", order: 0),
            .init(id: UUID(), path: inner.path, name: "inner", order: 1)
        ])
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory, localCommitAuthor: "fixture")
        await app.start()
        let outer = try #require(app.workingCopies.first { $0.name == "outer" })
        let innerCopy = try #require(app.workingCopies.first { $0.name == "inner" })
        await outer.performLocal(.cleanup)?.value
        await innerCopy.performLocal(.cleanup)?.value
        let outerRecord = try #require(app.activity.records.first { $0.action == .cleanup && $0.copyID == outer.id })
        let innerRecord = try #require(app.activity.records.first { $0.action == .cleanup && $0.copyID == innerCopy.id })
        #expect(app.activity.restorable.contains(outerRecord.id))
        #expect(!app.canRestoreSnapshot(outerRecord))
        #expect(app.canRestoreSnapshot(innerRecord))
    }

    private func state(_ fixture: Fixture) async throws -> String {
        let info = try await fixture.svn(["info", "-R", "--show-item", "last-changed-revision"]).standardOutput
        let revisions = try await fixture.svn(["info", "-R", "--show-item", "revision"]).standardOutput
        return try await status(fixture) + String(decoding: revisions + info, as: UTF8.self)
    }

    private func status(_ fixture: Fixture) async throws -> String {
        String(decoding: try await fixture.svn(["status"]).standardOutput, as: UTF8.self)
    }
}
