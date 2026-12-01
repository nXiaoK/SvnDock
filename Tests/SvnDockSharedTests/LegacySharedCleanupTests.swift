import Darwin
import Foundation
@testable import SvnDockShared
import Testing
import TestSupport

struct LegacySharedCleanupTests {
    private let files = ["badge-snapshot.json", "badge-snapshot.lock", "command-state.lock",
                         "app-working-copy-metadata-v1.json", "registered-roots.json"]
    private let directories = ["badge-snapshots", "command-queue", "command-app-inbox", "command-processing",
                               "command-receipts", "command-uncertain", "command-dead-letter", "command-failures",
                               "consumer-locks", "operation-locks", "finder-badge-requests", "badge-refresh-dirty", "CommitDrafts"]
    private let fixtureProduction = SvnDockIdentity(appIdentifier: "org.example.fixture", urlScheme: "fixture-scheme",
                                                    phase: .production)

    @Test func removesExactlyTheOwnedAllowlistAfterImportAndIsIdempotent() throws {
        let sandbox = try Sandbox()
        let root = sandbox.paths.applicationSupport
        let manager = FileManager.default
        let appOnly = ["Shared", "State", "other-directory"]
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let data = Data("fixture".utf8)
        for name in files + ["keep.json", "command-queue-notes"] {
            try data.write(to: root.appendingPathComponent(name))
        }
        for name in directories + appOnly {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            try data.write(to: folder.appendingPathComponent("fixture.json"))
        }
        let cleanup = LegacySharedCleanup(location: SharedLocation(paths: sandbox.paths))
        let report = cleanup.removeIfMigrated(identity: fixtureProduction, registryImported: true)
        #expect(report.state == .completed)
        #expect(Set(report.removed) == Set(files + directories))
        #expect(report.skipped.isEmpty)
        #expect(report.failed.isEmpty)
        #expect(Set(try manager.contentsOfDirectory(atPath: root.path)) == Set(appOnly + ["keep.json", "command-queue-notes"]))
        let next = cleanup.removeIfMigrated(identity: fixtureProduction, registryImported: true)
        #expect(next.state == .completed)
        #expect(next.removed.isEmpty)
    }

    @Test func neverFollowsSymlinksAndSkipsWrongTypesOrOwnership() throws {
        let sandbox = try Sandbox()
        let root = sandbox.paths.applicationSupport
        let manager = FileManager.default
        let external = sandbox.root.appendingPathComponent("outside", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        try manager.createDirectory(at: external, withIntermediateDirectories: false)
        let sentinel = external.appendingPathComponent("keep")
        try Data("outside".utf8).write(to: sentinel)
        let wrongFile = root.appendingPathComponent("badge-snapshot.lock", isDirectory: true)
        try manager.createDirectory(at: wrongFile, withIntermediateDirectories: false)
        let topLink = root.appendingPathComponent("command-queue")
        try manager.createSymbolicLink(at: topLink, withDestinationURL: external)
        let legacyDir = root.appendingPathComponent("CommitDrafts", isDirectory: true)
        try manager.createDirectory(at: legacyDir, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: legacyDir.appendingPathComponent("nested-link"), withDestinationURL: external)
        let location = SharedLocation(paths: sandbox.paths)
        let wrongOwner = LegacySharedCleanup(location: location, owner: geteuid() &+ 1)
        let rejected = wrongOwner.removeIfMigrated(identity: fixtureProduction, registryImported: true)
        #expect(rejected.state == .parentUnavailable)
        #expect(manager.fileExists(atPath: legacyDir.path))

        let report = LegacySharedCleanup(location: location).removeIfMigrated(identity: fixtureProduction, registryImported: true)
        #expect(report.removed == ["CommitDrafts"])
        #expect(Set(report.skipped) == ["badge-snapshot.lock", "command-queue"])
        #expect(report.failed.isEmpty)
        #expect(try manager.destinationOfSymbolicLink(atPath: topLink.path) == external.path)
        #expect(try Data(contentsOf: sentinel) == Data("outside".utf8))
        #expect(manager.fileExists(atPath: wrongFile.path))
    }

    @Test func previewAndUnfinishedRegistryImportPreserveAllLegacyData() throws {
        let sandbox = try Sandbox()
        let root = sandbox.paths.applicationSupport
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("registered-roots.json")
        let draft = root.appendingPathComponent("CommitDrafts")
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: false)
        let data = Data("legacy registry fixture".utf8)
        try data.write(to: file)
        let cleanup = LegacySharedCleanup(location: SharedLocation(paths: sandbox.paths))
        let preview = SvnDockIdentity(appIdentifier: "org.example.fixture.preview", urlScheme: "fixture-preview", phase: .preview)
        let mislabeled = SvnDockIdentity(appIdentifier: preview.appIdentifier, urlScheme: preview.urlScheme, phase: .production)
        #expect(cleanup.removeIfMigrated(identity: preview, registryImported: true).state == .previewIdentity)
        #expect(cleanup.removeIfMigrated(identity: mislabeled, registryImported: true).state == .previewIdentity)
        #expect(cleanup.removeIfMigrated(identity: fixtureProduction, registryImported: false).state == .registryNotImported)
        #expect(try Data(contentsOf: file) == data)
        #expect(FileManager.default.fileExists(atPath: draft.path))
    }
}
