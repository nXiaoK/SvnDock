import Foundation
import SvnDockCore
import XCTest
@testable import SvnDockApp

final class StatusMappingTests: XCTestCase {
    func testStatusMappingPreservesRawPathsSwitchedAncestorsAndConflictMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-status-map-\(UUID())")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("branch"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rawPath = "branch/caf\u{e9}.txt"
        try Data("hello\n".utf8).write(to: root.appendingPathComponent(rawPath))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("branch"))
        let copy = WorkingCopy(localPath: root)
        let entries: [StatusEntry] = [
            .init(path: "branch", kind: .directory, status: .normal, isSwitched: true),
            .init(path: root.path + "/" + rawPath, kind: .file, status: .modified,
                  propertyStatus: .unknown("future-state"), repositoryStatus: .modified, revision: 7, changelist: "review"),
            .init(path: "properties.txt", kind: .file, status: .normal, propertyStatus: .modified),
            .init(path: "conflict.txt", kind: .file, status: .conflicted, propertyStatus: .conflicted, isTreeConflicted: true),
            .init(path: "missing", status: .missing, revision: 6),
            .init(path: "link", kind: .directory, status: .modified),
            .init(path: "ignored", status: .ignored),
            .init(path: "remote-only.txt", status: .normal, repositoryStatus: .added)
        ]
        let listing = StatusListingSnapshot(entries: entries,
            missingInfoByPath: [root.appendingPathComponent("missing").path: .init(schedule: "delete", kind: .directory)],
            finderBadgeWarning: "fixture warning")
        let snapshot = try await SvnDockStatusMapper.status(listing, in: copy)
        XCTAssertEqual(snapshot.entries.count, 5)
        XCTAssertEqual(snapshot.finderBadgeWarning, "fixture warning")
        let changed = try XCTUnwrap(snapshot.entries.first { $0.relativePath == rawPath })
        XCTAssertEqual(Array(changed.relativePath.utf8), Array(rawPath.utf8))
        XCTAssertEqual(changed.switchedAncestorPath, "branch")
        XCTAssertEqual(changed.fileSize, 6)
        XCTAssertEqual(changed.workingCopyRevision, 7)
        XCTAssertEqual(changed.changelist, "review")
        XCTAssertTrue(changed.hasPropertyChanges, "Unknown property states must remain ineligible for cached text comparisons")
        XCTAssertEqual(changed.repositoryStatus, .modified)
        let properties = try XCTUnwrap(snapshot.entries.first { $0.relativePath == "properties.txt" })
        XCTAssertEqual(properties.status, .modified)
        XCTAssertTrue(properties.hasPropertyChanges)
        XCTAssertEqual(snapshot.entries.first { $0.relativePath == "conflict.txt" }?.conflictKinds, [.text, .property, .tree])
        let missing = try XCTUnwrap(snapshot.entries.first { $0.relativePath == "missing" })
        XCTAssertEqual(missing.nodeKind, .directory)
        XCTAssertEqual(missing.workingCopySchedule, "delete")
        let link = try XCTUnwrap(snapshot.entries.first { $0.relativePath == "link" })
        XCTAssertTrue(link.isSymbolicLink)
        XCTAssertEqual(link.nodeKind, .file)
        XCTAssertFalse(link.hasPropertyChanges)
    }

    func testDirectoryMappingKeepsMissingRowsAndNaturalOrderingWithoutExpandingScope() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-directory-map-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = WorkingCopy(localPath: root)
        let rawName = "caf\u{e9}.txt"
        let children = ["file10.txt", rawName, "file2.txt", "folder"].map { name in
            DirectoryDiskChild(fileURL: root.appendingPathComponent(name), isDirectory: name == "folder",
                               isSymbolicLink: false, fileSize: 4, modifiedAt: nil)
        }
        let listing = DirectoryListingSnapshot(directoryURL: root, diskChildren: children, statusEntries: [
            .init(path: rawName, kind: .file, status: .normal, propertyStatus: .unknown("future-state")),
            .init(path: "gone", status: .deleted, revision: 4),
            .init(path: "nested/outside.txt", status: .modified),
            .init(path: ".svn", kind: .directory, status: .unversioned)
        ], missingInfoByPath: [root.appendingPathComponent("gone").path: .init(schedule: "delete", kind: .directory)])
        let entries = try await SvnDockStatusMapper.directory(listing, in: copy)
        XCTAssertEqual(entries.map(\.relativePath), ["folder", "gone", rawName, "file2.txt", "file10.txt"])
        XCTAssertEqual(Array(try XCTUnwrap(entries.first { $0.relativePath == rawName }).relativePath.utf8), Array(rawName.utf8))
        XCTAssertTrue(try XCTUnwrap(entries.first { $0.relativePath == rawName }).hasPropertyChanges)
        XCTAssertEqual(entries.first { $0.relativePath == "gone" }?.workingCopySchedule, "delete")
        XCTAssertEqual(entries.first { $0.relativePath == "folder" }?.status, .unversioned)
    }

    func testLargeMappingYieldsCallingActorAndPropagatesCancellation() async throws {
        let copy = WorkingCopy(localPath: URL(fileURLWithPath: "/tmp/svndock-mapping-fixture"))
        let listing = StatusListingSnapshot(entries: (0..<100_000).map {
            .init(path: "missing-\($0).txt", kind: .file, status: .modified)
        }, missingInfoByPath: [:], finderBadgeWarning: nil)
        let started = AsyncStream<Void>.makeStream()
        let client = MappingClient(started: started.continuation)
        let pending = Task { try await client.map(listing, in: copy) }
        for await _ in started.stream { break }
        let finished = await client.hasFinished()
        XCTAssertFalse(finished, "A large mapping must release the calling actor for unrelated requests")
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("Cancelling a refresh must not publish its computed snapshot")
        } catch is CancellationError { }
    }
}

private actor MappingClient {
    let started: AsyncStream<Void>.Continuation
    private var finished = false

    init(started: AsyncStream<Void>.Continuation) { self.started = started }

    func map(_ listing: StatusListingSnapshot, in copy: WorkingCopy) async throws -> SvnDockStatusSnapshot {
        started.yield()
        defer { finished = true }
        return try await SvnDockStatusMapper.status(listing, in: copy)
    }

    func hasFinished() -> Bool { finished }
}
