import Foundation
import SvnDockShared
import Testing
import TestSupport

struct FinderSharedFilesTests {
    @Test func badgeSnapshotUsesVersionedByteSortedPairsAndPrivateFiles() throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let id = UUID()
        let snapshot = BadgeSnapshot(workingCopyID: id, root: sandbox.root.path, generatedAt: Date(timeIntervalSince1970: 50),
                                     items: [.init("é", .added), .init("a", .aggregateModified), .init("z", .modified)],
                                     opaque: ["cache"], directories: ["a"], showsClean: false)
        try location.writeBadgeSnapshot(snapshot)
        let file = location.badgeFile(for: id)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(json["schemaVersion"] as? Int == 3)
        #expect(json["generatedAt"] as? String == "1970-01-01T00:00:50Z")
        #expect(json["items"] as? [[String]] == [["a", "m"], ["z", "M"], ["é", "A"]])
        #expect(location.readBadgeSnapshot(for: id) == snapshot)
        try expectMode(location.directory, 0o700)
        try expectMode(file.deletingLastPathComponent(), 0o700)
        try expectMode(file, 0o600)

        var newer = json
        newer["schemaVersion"] = 4
        let data = try JSONSerialization.data(withJSONObject: newer)
        try data.write(to: file)
        #expect(location.readBadgeSnapshot(for: id) == nil)
        #expect(try Data(contentsOf: file) == data)

        var malformed = json
        malformed["items"] = [["../outside", "M"]]
        try JSONSerialization.data(withJSONObject: malformed).write(to: file)
        #expect(location.readBadgeSnapshot(for: id) == nil)
    }

    @Test func inboxWritesAndConsumesCommandsOnceAndBoundsReads() throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let root = sandbox.root.path
        let command = FinderCommand(kind: .ignore, root: root, paths: [root + "/file.tmp"],
                                    createdAt: Date(timeIntervalSince1970: 50), ignoreBy: .fileExtension)
        let inbox = FinderInbox(location: location)
        try inbox.write(command)
        #expect(try inbox.pendingIDs() == [command.id])
        let file = location.commandFile(for: command.id)
        try expectMode(file, 0o600)
        try expectMode(file.deletingLastPathComponent(), 0o700)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(json["schemaVersion"] as? Int == 2)
        #expect(json["kind"] as? String == "ignore")
        #expect(try inbox.consume(command.id) == command)
        #expect(try inbox.pendingIDs().isEmpty)
        #expect(try inbox.consume(command.id) == nil)

        var invalid = json
        invalid["schemaVersion"] = 3
        try JSONSerialization.data(withJSONObject: invalid).write(to: file)
        #expect(throws: FinderInbox.Failure.invalidDocument) { try inbox.consume(command.id) }
        #expect(!FileManager.default.fileExists(atPath: file.path))

        let oversized = FinderCommand(kind: .commit, root: root, paths: [String(repeating: "x", count: FinderInbox.maximumBytes)])
        #expect(throws: FinderInbox.Failure.tooLarge) { try inbox.write(oversized) }
        try Data(count: FinderInbox.maximumBytes + 1).write(to: file)
        #expect(throws: FinderInbox.Failure.tooLarge) { try inbox.consume(command.id) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func commandURLsRecognizeOnlyTheConfiguredSchemeAndExactRoutes() throws {
        let identity = SvnDockIdentity(appIdentifier: "org.example.fixture", urlScheme: "fixture-preview", phase: .preview)
        let id = UUID()
        #expect(identity.sharedChangeNotification == "org.example.fixture.shared.changed")
        for route in [FinderRoute.command(id), .open(id), .open(nil)] {
            let url = try #require(route.url(using: identity))
            #expect(FinderRoute(url: url, identity: identity) == route)
        }
        for suffix in ["command/\(id)/extra", "command/\(id)?x=1", "open?root=no", "open?root=\(id)&root=\(id)",
                       "open#fragment", "user@open", "open:99", "other"] {
            let url = try #require(URL(string: "fixture-preview://\(suffix)"))
            #expect(FinderRoute(url: url, identity: identity) == nil)
        }
    }

    @Test func publishesRegistryChangesOnlyAfterWritingAndReadersNeverImportLegacy() async throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let notices = AsyncStream<Void>.makeStream()
        let notifier = RecordingNotifier(notices.continuation)
        let registry = WorkingCopyRegistry(location: location, notifier: notifier)
        #expect(try WorkingCopyRegistry.readPublished(at: location).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: location.directory.path))
        let entry = RegisteredWorkingCopy(id: UUID(), path: sandbox.root.path, name: "夹具", order: 0)
        try await registry.save([entry])
        try await firstEvent(in: notices.stream)
        #expect(try WorkingCopyRegistry.readPublished(at: location) == [entry])
        try expectMode(location.registryFile, 0o600)
    }

    private func expectMode(_ url: URL, _ mode: Int) throws {
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == mode)
    }
}

private struct RecordingNotifier: SharedChangePosting {
    let continuation: AsyncStream<Void>.Continuation

    init(_ continuation: AsyncStream<Void>.Continuation) { self.continuation = continuation }
    func postChange() { continuation.yield(()) }
}
