import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
struct PreviewStorageTests {
    @Test func previewImportsTheLegacyRegistryAndWritesOnlyItsOwnDirectories() async throws {
        let sandbox = try Sandbox()
        let fixture = try await sandbox.fixture(.unicode)
        let support = sandbox.paths.applicationSupport
        let files = FileManager.default
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        let id = UUID()
        let registrations = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "roots": [["id": id.uuidString, "path": fixture.workingCopy.path, "displayName": "unicode"]]
        ])
        let registry = support.appendingPathComponent("registered-roots.json")
        try registrations.write(to: registry)
        let draftDirectory = support.appendingPathComponent("CommitDrafts", isDirectory: true)
        try files.createDirectory(at: draftDirectory, withIntermediateDirectories: false)
        let drafts = draftDirectory.appendingPathComponent("draft.json")
        let draft = Data("legacy fixture draft\n".utf8)
        try draft.write(to: drafts)
        let paths = AppPaths(applicationSupport: support)
        let identity = SvnDockIdentity(appIdentifier: "org.example.fixture.preview", urlScheme: "fixture-preview", phase: .preview)
        let app = AppModel(paths: paths, svnConfigDirectory: sandbox.configDirectory, finderIdentity: identity)
        await app.start()

        #expect(app.selected?.id == id)
        #expect(app.selected?.counts?.changes == 8)
        #expect(Set(try files.contentsOfDirectory(atPath: support.path)) == ["Shared", "State", "registered-roots.json", "CommitDrafts"])
        #expect(try Data(contentsOf: registry) == registrations)
        #expect(try Data(contentsOf: drafts) == draft)
        #expect(files.fileExists(atPath: paths.stateFile(for: id).path))
        #expect(files.fileExists(atPath: paths.state.appendingPathComponent("activity.json").path))
        let log = try String(contentsOf: paths.state.appendingPathComponent("Logs/svn.log"), encoding: .utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let commands = try log.split(separator: "\n").map { try decoder.decode(SvnLogEntry.self, from: Data($0.utf8)) }
        let config = sandbox.configDirectory.path
        #expect(!files.fileExists(atPath: paths.state.appendingPathComponent("svn-config").path))
        #expect(commands.contains { $0.command == "status" })
        #expect(commands.allSatisfy { $0.arguments.contains(config) })
    }

    @Test func productionStartupRecordsTheBackupPathOnceAcrossRestarts() async throws {
        let sandbox = try Sandbox()
        let support = sandbox.paths.applicationSupport
        let drafts = support.appendingPathComponent("CommitDrafts", isDirectory: true)
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        let content = Data("fixture draft\n".utf8)
        try content.write(to: drafts.appendingPathComponent("uncommitted.txt"))
        let identity = SvnDockIdentity(appIdentifier: "org.example.fixture", urlScheme: "fixture", phase: .production)
        let app = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory, finderIdentity: identity)
        await app.start()
        let record = try #require(app.activity.records.first { $0.action == .archiveLegacyData })
        let backup = support.appendingPathComponent("Legacy-0.5-backup", isDirectory: true)
        #expect(record.detail == backup.path)
        #expect(record.result == .succeeded)
        #expect(try Data(contentsOf: backup.appendingPathComponent("CommitDrafts/uncommitted.txt")) == content)
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: false)
        try Data("later fixture draft".utf8).write(to: drafts.appendingPathComponent("later.txt"))

        let reopened = AppModel(paths: sandbox.paths, svnConfigDirectory: sandbox.configDirectory, finderIdentity: identity)
        await reopened.start()
        #expect(reopened.loadState == .ready)
        #expect(reopened.activity.records.filter { $0.action == .archiveLegacyData }.map(\.id) == [record.id])
        #expect(FileManager.default.fileExists(atPath: drafts.appendingPathComponent("later.txt").path))
    }
}
