import Foundation
import SvnDockShared
import Testing
import TestSupport

struct RegistryTests {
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
