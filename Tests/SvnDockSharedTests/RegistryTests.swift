import Foundation
import SvnDockShared
import Testing
import TestSupport

struct RegistryTests {
    private let production = SvnDockIdentity(appIdentifier: "org.example.fixture", urlScheme: "fixture", phase: .production)

    @Test func roundTripsV2UsingExplicitDisplayOrder() async throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let registry = WorkingCopyRegistry(location: location)
        let work = sandbox.root.appendingPathComponent("sample-working-copy").path
        let first = RegisteredWorkingCopy(id: UUID(), path: work, name: "项目 A", order: 0)
        let second = RegisteredWorkingCopy(id: UUID(), path: work + "-second", name: "项目 B", order: 1)
        try await registry.save([second, first])

        #expect(try await registry.load() == [first, second])
        let data = try Data(contentsOf: location.registryFile)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["schemaVersion"] as? Int == 2)
        let entries = try #require(json["workingCopies"] as? [[String: Any]])
        #expect(entries.map { $0["name"] as? String } == ["项目 A", "项目 B"])
        #expect(location.directory == sandbox.paths.applicationSupport.appendingPathComponent("Shared", isDirectory: true))
    }

    @Test func missingMalformedAndNewerFilesLeaveTheRegistryUntouched() async throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let registry = WorkingCopyRegistry(location: location)
        #expect(try await registry.loadOrImport().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: location.registryFile.path))

        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        try writeLegacy([], to: location)
        for invalid in ["malformed", #"{"schemaVersion":3,"workingCopies":[]}"#] {
            let data = Data(invalid.utf8)
            try data.write(to: location.registryFile)
            #expect(try await registry.loadOrImport().isEmpty)
            #expect(try Data(contentsOf: location.registryFile) == data)
        }
    }

    @Test func migratesActiveLegacyRootsInOrderOnlyOnce() async throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let registry = WorkingCopyRegistry(location: location)
        let firstID = UUID()
        let secondID = UUID()
        let work = sandbox.root.appendingPathComponent("sample-working-copy").path
        try FileManager.default.createDirectory(at: sandbox.paths.applicationSupport, withIntermediateDirectories: true)
        try writeLegacy([
            ["id": firstID.uuidString, "path": work, "displayName": "旧名称", "enabled": true],
            ["id": UUID().uuidString, "path": work + "-retired", "displayName": "Inactive", "enabled": false],
            ["id": secondID.uuidString, "path": work + "-second"]
        ], to: location)
        let legacy = try Data(contentsOf: location.legacyRegistryFile)

        let imported = try await registry.loadOrImport()
        #expect(imported.map(\.id) == [firstID, secondID])
        #expect(imported.map(\.name) == ["旧名称", "sample-working-copy-second"])
        #expect(imported.map(\.order) == [0, 1])
        #expect(try Data(contentsOf: location.legacyRegistryFile) == legacy)
        try await registry.save([])
        #expect(try await registry.loadOrImport().isEmpty)
    }

    @Test func rejectsUnreadableRegistriesAtStartupAndBeforeSavingAfterMigration() async throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let registry = WorkingCopyRegistry(location: location)
        let entry = RegisteredWorkingCopy(id: UUID(), path: sandbox.root.path, name: "Fixture", order: 0)
        try await registry.save([entry])
        _ = try await registry.loadForStartup(identity: production)
        let valid = try Data(contentsOf: location.registryFile)
        var newer = try #require(try JSONSerialization.jsonObject(with: valid) as? [String: Any])
        newer["schemaVersion"] = 3
        for data in [Data("malformed".utf8), try JSONSerialization.data(withJSONObject: newer)] {
            try data.write(to: location.registryFile)
            for identity in [production, nil] {
                await #expect(throws: WorkingCopyRegistry.Error.invalidEntries) {
                    try await registry.loadForStartup(identity: identity)
                }
            }
            #expect(try WorkingCopyRegistry.readPublished(at: location).isEmpty)
            await #expect(throws: WorkingCopyRegistry.Error.invalidEntries) { try await registry.save([]) }
            #expect(try Data(contentsOf: location.registryFile) == data)
        }
        try valid.write(to: location.registryFile)
        #expect(try await registry.loadForStartup(identity: production).copies == [entry])
    }

    @Test func productionMergesNewLegacyPathsBeforeArchivingAndKeepsThePreviewEntries() async throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let registry = WorkingCopyRegistry(location: location)
        let work = sandbox.root.appendingPathComponent("preview-copy").path
        let previewEntry = RegisteredWorkingCopy(id: UUID(), path: work, name: "Preview name", order: 0)
        try await registry.save([previewEntry])
        let duplicate = ["id": UUID().uuidString, "path": work + "/", "displayName": "Old name"]
        let added = ["id": UUID().uuidString, "path": work + "-added"]
        let reusedID = ["id": previewEntry.id.uuidString, "path": work + "-reused"]
        let disabled = ["id": UUID().uuidString, "path": work + "-disabled", "enabled": false] as [String: Any]
        try writeLegacy([duplicate, added, reusedID, disabled], to: location)
        let legacy = try Data(contentsOf: location.legacyRegistryFile)
        let preview = SvnDockIdentity(appIdentifier: "org.example.fixture.preview", urlScheme: "fixture-preview", phase: .preview)
        let mislabeled = SvnDockIdentity(appIdentifier: preview.appIdentifier, urlScheme: preview.urlScheme, phase: .production)
        for identity in [preview, mislabeled] {
            let result = try await registry.loadForStartup(identity: identity)
            #expect(result.copies == [previewEntry])
            #expect(result.archive == nil)
            #expect(try Data(contentsOf: location.legacyRegistryFile) == legacy)
        }

        let result = try await registry.loadForStartup(identity: production)
        #expect(result.copies.map(\.path) == [work, work + "-added", work + "-reused"])
        #expect(result.copies.first == previewEntry)
        #expect(result.copies.map(\.name) == ["Preview name", "preview-copy-added", "preview-copy-reused"])
        #expect(result.copies.map(\.order) == [0, 1, 2])
        #expect(Set(result.copies.map(\.id)).count == 3)
        #expect(try WorkingCopyRegistry.readPublished(at: location) == result.copies)
        let archive = try #require(result.archive)
        #expect(try Data(contentsOf: archive.directory.appendingPathComponent("registered-roots.json")) == legacy)
        #expect(!FileManager.default.fileExists(atPath: location.legacyRegistryFile.path))
    }

    @Test func preservesBothRegistriesAndDraftsWhenTheMergeCannotComplete() async throws {
        let sandbox = try Sandbox()
        let location = SharedLocation(paths: sandbox.paths)
        let registry = WorkingCopyRegistry(location: location)
        let manager = FileManager.default
        try manager.createDirectory(at: location.directory, withIntermediateDirectories: true)
        let drafts = sandbox.paths.applicationSupport.appendingPathComponent("CommitDrafts", isDirectory: true)
        try manager.createDirectory(at: drafts, withIntermediateDirectories: false)
        let future = Data(#"{"schemaVersion":3,"workingCopies":[]}"#.utf8)
        try future.write(to: location.registryFile)
        try writeLegacy([["id": UUID().uuidString, "path": sandbox.root.path]], to: location)
        let legacy = try Data(contentsOf: location.legacyRegistryFile)
        await #expect(throws: WorkingCopyRegistry.Error.invalidEntries) { try await registry.loadForStartup(identity: production) }
        #expect(try Data(contentsOf: location.registryFile) == future)
        #expect(try Data(contentsOf: location.legacyRegistryFile) == legacy)
        #expect(manager.fileExists(atPath: drafts.path))
        #expect(!manager.fileExists(atPath: sandbox.paths.applicationSupport.appendingPathComponent("Legacy-0.5-backup").path))
    }

    @Test func rejectsRelativeDuplicateAndTraversalEntriesBeforeSaving() async throws {
        let sandbox = try Sandbox()
        let registry = WorkingCopyRegistry(location: SharedLocation(paths: sandbox.paths))
        let entry = RegisteredWorkingCopy(id: UUID(), path: sandbox.root.path, name: "Fixture", order: 0)
        try await registry.save([entry])
        let relative = RegisteredWorkingCopy(id: UUID(), path: "temporary", name: "Fixture", order: 0)
        let escape = RegisteredWorkingCopy(id: UUID(), path: sandbox.root.path + "/../elsewhere", name: "Fixture", order: 0)
        let duplicate = RegisteredWorkingCopy(id: UUID(), path: sandbox.root.path + "/", name: "Fixture alias", order: 1)
        for entries in [[relative], [escape], [entry, duplicate], [entry, entry]] {
            await #expect(throws: WorkingCopyRegistry.Error.invalidEntries) { try await registry.save(entries) }
        }
        #expect(try await registry.load() == [entry])
    }

    private func writeLegacy(_ entries: [[String: Any]], to location: SharedLocation) throws {
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "roots": entries])
            .write(to: location.legacyRegistryFile)
    }
}
