import AppKit
import SvnDockFeatures
@testable import SvnDockUI
import Testing
import TestSupport

@MainActor
@Suite(.serialized)
struct OtherConflictWindowTests {
    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesAndResolvesBinaryConflict(dark: Bool) async throws {
        let path = "assets/logo.bin"
        let (fixture, copy) = try await openOtherConflict(at: path)
        let model = copy.merge
        guard case .binary(let versions) = model.otherConflict else {
            Issue.record("Expected a binary conflict")
            return
        }
        #expect(versions.mine.byteCount == 2048)
        #expect(versions.theirs.byteCount == 2048)
        #expect(versions.mine.modifiedAt != nil)
        #expect(versions.theirs.modifiedAt != nil)
        #expect(!copy.canSaveConflict)
        model.chooseBinary(.theirs)
        try await captureOtherConflict("conflict-binary", copy: copy, dark: dark)
        #expect(copy.canSaveConflict)
        await copy.saveConflict()?.value
        let expected = Data((0..<8).flatMap { _ in (0...255).reversed().map(UInt8.init) })
        #expect(try Data(contentsOf: fixture.workingCopy.appendingPathComponent(path)) == expected)
        #expect(!copy.changes.isConflicted(ChangePath(path)))
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesAndResolvesPropertyConflict(dark: Bool) async throws {
        let path = "config/app.properties"
        let (fixture, copy) = try await openOtherConflict(at: path)
        let model = copy.merge
        guard case .properties(let properties) = model.otherConflict else {
            Issue.record("Expected a property conflict")
            return
        }
        #expect(properties.map(\.name) == ["owner"])
        #expect(properties.first?.mine == .text("team-c"))
        #expect(properties.first?.theirs == .text("team-b"))
        #expect(!copy.canSaveConflict)
        model.chooseProperty("owner", as: .custom)
        model.editProperty("owner", value: "team-reviewed")
        try await captureOtherConflict("conflict-property", copy: copy, dark: dark)
        await copy.saveConflict()?.value
        #expect(try await fixture.svn(["propget", "--strict", "owner", "--", path]).standardOutputString == "team-reviewed")
        #expect(!FileManager.default.fileExists(atPath: fixture.workingCopy.appendingPathComponent(path + ".prej").path))
        #expect(!copy.changes.isConflicted(ChangePath(path)))
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesAndResolvesTreeConflict(dark: Bool) async throws {
        let path = "src/Removed.java"
        let (fixture, copy) = try await openOtherConflict(at: path)
        let model = copy.merge
        guard case .tree(let tree) = model.otherConflict else {
            Issue.record("Expected a tree conflict")
            return
        }
        #expect(tree.isPresent)
        #expect(tree.isScheduledAddition)
        #expect(tree.allowsIncomingDeletion)
        #expect(model.details?.sources.first?.localChange == .edit)
        #expect(model.details?.sources.first?.incomingChange == .delete)
        #expect(!copy.canSaveConflict)
        model.chooseTree(.keepWorking)
        try await captureOtherConflict("conflict-tree", copy: copy, dark: dark)
        let file = fixture.workingCopy.appendingPathComponent(path)
        let before = try Data(contentsOf: file)
        await copy.saveConflict()?.value
        #expect(try Data(contentsOf: file) == before)
        #expect(!copy.changes.isConflicted(ChangePath(path)))
        #expect(copy.changes.sections.contains { $0.rows.contains { $0.path == ChangePath(path) && $0.status == .added } })
    }

    @Test(arguments: WindowSnapshot.testDarkModes)
    func capturesAndResolvesLocalObstruction(dark: Bool) async throws {
        let path = "docs/page9.md"
        let fixture = try await Sandbox().fixture(.incoming)
        let file = fixture.workingCopy.appendingPathComponent(path)
        try Data("local page\n".utf8).write(to: file)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        await copy.update()?.value
        copy.showConflict(.init(path))
        await copy.conflict.waitForDescription()
        copy.openConflictResolution()
        await copy.merge.waitForContent()
        let model = copy.merge
        guard case .tree(let tree) = model.otherConflict else {
            Issue.record("Expected a tree conflict")
            return
        }
        #expect(tree.isLocalObstruction)
        #expect(tree.choices == [.keepLocalOverIncoming])
        model.chooseTree(.keepWorking)
        #expect(!copy.canSaveConflict)
        model.chooseTree(.keepLocalOverIncoming)
        try await captureOtherConflict("conflict-tree-obstruction", copy: copy, dark: dark)
        await copy.saveConflict()?.value
        #expect(try String(contentsOf: file, encoding: .utf8) == "local page\n")
        #expect(!copy.changes.isConflicted(ChangePath(path)))
        #expect(copy.changes.sections.contains { $0.rows.contains { $0.path == ChangePath(path) && $0.status == .modified } })
    }

    private func openOtherConflict(at path: String) async throws -> (Fixture, WorkingCopyModel) {
        let fixture = try await Sandbox().fixture(.conflicts)
        let app = try await appWithFixtures([fixture])
        let copy = try #require(app.selected)
        copy.showConflict(.init(path))
        await copy.conflict.waitForDescription()
        let source = try #require(copy.conflict.description)
        #expect(source.path == ChangePath(path))
        copy.openConflictResolution()
        await copy.merge.waitForContent()
        #expect(copy.merge.details?.path == ChangePath(path))
        return (fixture, copy)
    }

    private func captureOtherConflict(_ name: String, copy: WorkingCopyModel, dark: Bool) async throws {
        let window = WindowSnapshot(MergeWindowContent(copy: copy), appearance: dark ? .dark : .light)
        defer { window.close() }
        try await captureMerge(name, in: window)
    }
}
