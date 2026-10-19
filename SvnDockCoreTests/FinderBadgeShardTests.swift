import Foundation
import XCTest
@_spi(Testing) @testable import SvnDockCore

final class FinderBadgeShardTests: XCTestCase {
    func testLegacyMigrationAndSingleRootRefreshPreserveOtherShardBytes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-shards-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FinderSharedStore(directoryURL: directory)
        let first = WorkingCopy(localPath: URL(fileURLWithPath: "/tmp/shard-first"))
        let second = WorkingCopy(localPath: URL(fileURLWithPath: "/tmp/shard-second"))
        try await store.writeRegisteredRoots([first, second])
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.writeBadgeSnapshot(.init(entries: [first.canonicalPath + "/file": .modified],
            entryOwners: [first.canonicalPath + "/file": first.id],
            directEntries: [first.canonicalPath + "/file": .modified], perRootUpdatedAt: [first.canonicalPath: timestamp]))
        try await store.replaceBadgeEntries(forWorkingCopyID: second.id, underWorkingCopyRoot: second.canonicalPath,
                                           with: [second.canonicalPath + "/other": .added])
        let shardURL = directory.appendingPathComponent("badge-snapshots/\(first.id.uuidString.lowercased()).json")
        let original = try Data(contentsOf: shardURL)
        let attributes = try FileManager.default.attributesOfItem(atPath: shardURL.path)
        let manifestURL = directory.appendingPathComponent(FinderSharedSchema.badgeSnapshotFileName)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        XCTAssertEqual(manifest["schemaVersion"] as? Int, 2)
        XCTAssertNil(manifest["entries"])
        let shard = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        let records = try XCTUnwrap(shard["entries"] as? [[String]])
        XCTAssertEqual(records, [["file", "modified", "modified"]])
        XCTAssertNil(shard["entryOwners"])
        try await store.replaceBadgeEntries(forWorkingCopyID: second.id, underWorkingCopyRoot: second.canonicalPath,
                                           with: [second.canonicalPath + "/other": .conflicted])
        XCTAssertEqual(try Data(contentsOf: shardURL), original)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: shardURL.path)[.systemFileNumber] as? NSNumber,
                       attributes[.systemFileNumber] as? NSNumber)
        let combined = try await store.loadBadgeSnapshot()
        XCTAssertEqual(combined.entries[first.canonicalPath + "/file"], .modified)
        XCTAssertEqual(combined.perRootUpdatedAt?[first.canonicalPath], timestamp)
        XCTAssertEqual(combined.entries[second.canonicalPath + "/other"], .conflicted)
        try await store.writeBadgeSnapshot(.init(entries: [first.canonicalPath + "/file": .clean],
            perRootUpdatedAt: [first.canonicalPath: timestamp]))
        try await store.replaceBadgeEntries(forWorkingCopyID: second.id, underWorkingCopyRoot: second.canonicalPath,
                                           with: [:])
        let ownerless = try await store.loadBadgeSnapshot()
        XCTAssertNil(ownerless.perRootUpdatedAt?[first.canonicalPath])
    }

    func testShardTraversalAndSymlinkAreRejected() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-shard-boundary-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FinderSharedStore(directoryURL: directory)
        let root = WorkingCopy(localPath: URL(fileURLWithPath: "/tmp/shard-boundary"))
        try await store.writeRegisteredRoots([root])
        try await store.replaceBadgeEntries(forWorkingCopyID: root.id, underWorkingCopyRoot: root.canonicalPath, with: [:])
        let shardURL = directory.appendingPathComponent("badge-snapshots/\(root.id.uuidString.lowercased()).json")
        let original = try Data(contentsOf: shardURL)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        object["entries"] = [["../outside", "clean"]]
        try JSONSerialization.data(withJSONObject: object).write(to: shardURL, options: .atomic)
        do {
            _ = try await store.loadBadgeSnapshot()
            XCTFail("A shard must never escape its registered root")
        } catch FinderSharedStoreError.badgePathOutsideWorkingCopy { }
        try FileManager.default.removeItem(at: shardURL)
        let elsewhere = directory.appendingPathComponent("elsewhere.json")
        try original.write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: shardURL, withDestinationURL: elsewhere)
        do {
            _ = try await store.loadBadgeSnapshot()
            XCTFail("A shard symlink must not be followed")
        } catch { }
    }
}
