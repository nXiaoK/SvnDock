import Darwin
import Foundation
@testable import SvnDockShared
import Testing
import TestSupport

struct LegacySharedArchiveTests {
    private let files = ["badge-snapshot.json", "badge-snapshot.lock", "command-state.lock",
                         "app-working-copy-metadata-v1.json", "registered-roots.json"]
    private let directories = ["badge-snapshots", "command-queue", "command-app-inbox", "command-processing",
                               "command-receipts", "command-uncertain", "command-dead-letter", "command-failures",
                               "consumer-locks", "operation-locks", "finder-badge-requests", "badge-refresh-dirty", "CommitDrafts"]
    private let production = SvnDockIdentity(appIdentifier: "org.example.fixture", urlScheme: "fixture", phase: .production)

    @Test func archivesExactlyTheAllowlistOnceAndPreservesBytesAndExistingBackup() throws {
        let sandbox = try Sandbox()
        let root = sandbox.paths.applicationSupport
        let manager = FileManager.default
        let existing = root.appendingPathComponent("Legacy-0.5-backup", isDirectory: true)
        try manager.createDirectory(at: existing, withIntermediateDirectories: true)
        let existingFile = existing.appendingPathComponent("registered-roots.json")
        let previous = Data([0x50, 0x00, 0xFF])
        try previous.write(to: existingFile)
        let registryBytes = Data([0x20, 0x20, 0x7B, 0x7D, 0x0A])
        let draftBytes = Data([0xE6, 0x97, 0xA7, 0x0A, 0x0A])
        for name in files + ["keep.json", "command-queue-notes"] {
            try registryBytes.write(to: root.appendingPathComponent(name))
        }
        for name in directories + ["Shared", "State", "other-directory"] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            try draftBytes.write(to: folder.appendingPathComponent("fixture.json"))
        }
        let archive = LegacySharedArchive(location: SharedLocation(paths: sandbox.paths))
        let (_, result) = try archive.run(identity: production) { _, _, registry in
            #expect(registry == registryBytes)
        }
        let report = try #require(result)
        #expect(report.directory.lastPathComponent == "Legacy-0.5-backup-2")
        #expect(Set(report.moved) == Set(files + directories))
        #expect(report.skipped.isEmpty)
        #expect(report.failed.isEmpty)
        #expect(try Data(contentsOf: existingFile) == previous)
        #expect(try Data(contentsOf: report.directory.appendingPathComponent("registered-roots.json")) == registryBytes)
        #expect(try Data(contentsOf: report.directory.appendingPathComponent("CommitDrafts/fixture.json")) == draftBytes)
        #expect(Set(try manager.contentsOfDirectory(atPath: root.path)) == [
            "Shared", "State", "other-directory", "keep.json", "command-queue-notes", "Legacy-0.5-backup", "Legacy-0.5-backup-2"
        ])

        let late = root.appendingPathComponent("registered-roots.json")
        try previous.write(to: late)
        let reopened = LegacySharedArchive(location: SharedLocation(paths: sandbox.paths))
        let (_, repeated) = try reopened.run(identity: production) { _, _, registry in #expect(registry == nil) }
        #expect(repeated == nil)
        #expect(try Data(contentsOf: late) == previous)
        #expect(try Data(contentsOf: report.directory.appendingPathComponent("registered-roots.json")) == registryBytes)
    }

    @Test func neverFollowsSymlinksAndSkipsWrongTypesOrOwnership() throws {
        let sandbox = try Sandbox()
        let root = sandbox.paths.applicationSupport
        let manager = FileManager.default
        let external = sandbox.root.appendingPathComponent("outside", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        try manager.createDirectory(at: external, withIntermediateDirectories: false)
        let sentinel = external.appendingPathComponent("keep")
        let original = Data("outside".utf8)
        try original.write(to: sentinel)
        let wrongFile = root.appendingPathComponent("badge-snapshot.lock", isDirectory: true)
        try manager.createDirectory(at: wrongFile, withIntermediateDirectories: false)
        let topLink = root.appendingPathComponent("command-queue")
        try manager.createSymbolicLink(at: topLink, withDestinationURL: external)
        let backupLink = root.appendingPathComponent("Legacy-0.5-backup")
        try manager.createSymbolicLink(at: backupLink, withDestinationURL: external)
        let legacyDir = root.appendingPathComponent("CommitDrafts", isDirectory: true)
        try manager.createDirectory(at: legacyDir, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: legacyDir.appendingPathComponent("nested-link"), withDestinationURL: external)
        let location = SharedLocation(paths: sandbox.paths)
        let wrongOwner = LegacySharedArchive(location: location, owner: geteuid() &+ 1)
        #expect(throws: POSIXError(.EPERM)) {
            try wrongOwner.run(identity: production) { _, _, _ in Issue.record("Opened storage with the wrong owner") }
        }
        #expect(manager.fileExists(atPath: legacyDir.path))

        let (_, result) = try LegacySharedArchive(location: location).run(identity: production) { _, _, _ in }
        let report = try #require(result)
        #expect(report.moved == ["CommitDrafts"])
        #expect(Set(report.skipped) == ["badge-snapshot.lock", "command-queue"])
        #expect(report.failed.isEmpty)
        #expect(report.directory.lastPathComponent == "Legacy-0.5-backup-2")
        #expect(try manager.destinationOfSymbolicLink(atPath: topLink.path) == external.path)
        #expect(try manager.destinationOfSymbolicLink(atPath: backupLink.path) == external.path)
        let nested = report.directory.appendingPathComponent("CommitDrafts/nested-link")
        #expect(try manager.destinationOfSymbolicLink(atPath: nested.path) == external.path)
        #expect(try Data(contentsOf: sentinel) == original)
        #expect(manager.fileExists(atPath: wrongFile.path))
    }

    @Test func resumesAnInterruptedArchiveAndNeverReplacesAnOccupiedDestination() throws {
        let sandbox = try Sandbox()
        let root = sandbox.paths.applicationSupport
        let backup = root.appendingPathComponent("Legacy-0.5-backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sandbox.paths.state, withIntermediateDirectories: false)
        let progress = Data(#"{"archiveName":"Legacy-0.5-backup","completed":false}"#.utf8)
        try progress.write(to: sandbox.paths.state.appendingPathComponent("legacy-0.5-archive.json"))
        let conflicting = root.appendingPathComponent("badge-snapshot.json")
        let occupied = backup.appendingPathComponent("badge-snapshot.json")
        let previous = Data("previous".utf8)
        let pending = Data("pending".utf8)
        try previous.write(to: occupied)
        try pending.write(to: conflicting)
        try pending.write(to: root.appendingPathComponent("command-state.lock"))
        try previous.write(to: backup.appendingPathComponent("badge-snapshot.lock"))

        let archive = LegacySharedArchive(location: SharedLocation(paths: sandbox.paths))
        let (_, result) = try archive.run(identity: production) { _, _, _ in }
        let report = try #require(result)
        #expect(report.directory == backup)
        #expect(report.failed == ["badge-snapshot.json"])
        #expect(report.moved == ["badge-snapshot.lock", "command-state.lock"])
        #expect(try Data(contentsOf: conflicting) == pending)
        #expect(try Data(contentsOf: occupied) == previous)
        #expect(try Data(contentsOf: backup.appendingPathComponent("command-state.lock")) == pending)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Legacy-0.5-backup-2").path))
    }
}
