import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct LocalEditTests {
    @Test func groupsMissingRootsAndDeletesRestoresOrClearsTheScheduledAddition() async throws {
        let fixture = try await Sandbox().fixture(.missing)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let missing = ChangePath("lib/vendor")
        let pending = ChangePath("pending.txt")
        let firstFile = fixture.workingCopy.appendingPathComponent("lib/vendor/pkg00/module00.py")
        #expect(copy.changes.sections.first { $0.kind == .missing }?.rows.map(\.path) == [missing, pending])
        #expect(copy.localTargets(.markDeleted, at: [missing, pending]) == [missing])
        #expect(copy.localTargets(.clearMissingAddition, at: [missing, pending]) == [pending])

        copy.performLocal(.markDeleted, at: [missing])
        let deleting = try #require(copy.localConfirmation)
        #expect(deleting.itemCount == 46)
        #expect(!FileManager.default.fileExists(atPath: firstFile.path))
        let delete = try #require(copy.confirmLocal(deleting))
        await delete.value
        #expect(copy.changes.sections.first { $0.kind == .changes }?.rows.first { $0.path == missing }?.status == .deleted)

        copy.performLocal(.revert, at: [missing])
        await copy.confirmLocal(try #require(copy.localConfirmation))?.value
        #expect(FileManager.default.fileExists(atPath: firstFile.path))

        try FileManager.default.removeItem(at: fixture.workingCopy.appendingPathComponent(missing.value))
        await copy.refresh()
        copy.performLocal(.restoreMissing, at: [missing])
        await copy.confirmLocal(try #require(copy.localConfirmation))?.value
        #expect(FileManager.default.fileExists(atPath: firstFile.path))

        copy.performLocal(.clearMissingAddition, at: [pending])
        await copy.confirmLocal(try #require(copy.localConfirmation))?.value
        #expect(copy.changes.sections.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.workingCopy.appendingPathComponent(pending.value).path))
        await copy.performLocal(.cleanup)?.value
        #expect(copy.issues.isEmpty)
    }

    @Test func addsUnversionedDirectoryAndAppliesBatchedIgnoreRules() async throws {
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let doc = fixture.workingCopy.appendingPathComponent("module-00")
        for name in ["temp[1].cache", "temp2.cache", "scratch"] {
            try Data("fixture\n".utf8).write(to: doc.appendingPathComponent(name))
        }
        let ignoredDirectory = doc.appendingPathComponent("ignored-folder/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: ignoredDirectory, withIntermediateDirectories: true)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let added = ChangePath("module-00/notes")
        let scratch = ChangePath("module-00/scratch")
        let folder = ChangePath("module-00/ignored-folder")
        let extensions = Set(["temp[1].cache", "temp2.cache"].map { ChangePath("module-00/" + $0) })
        await copy.performLocal(.add, at: [added])?.value
        let child = ChangePath("module-00/notes/todo-0.txt")
        #expect(copy.changes.sections.first { $0.kind == .changes }?.rows.first { $0.path == child }?.status == .added)
        #expect(copy.changes.outline.commitScope.paths.contains(child))
        await copy.performLocal(.ignoreItem, at: [scratch])?.value
        await copy.performLocal(.ignoreExtension, at: extensions)?.value
        await copy.performLocal(.ignoreDirectory, at: [folder])?.value
        #expect(copy.changes.sections.first { $0.kind == .unversioned } == nil)
        #expect(copy.issues.isEmpty)
        let result = try await fixture.svn(["propget", "svn:ignore", "module-00"]).standardOutputString
        #expect(Set(result.split(whereSeparator: \.isNewline)) == ["*.cache", "scratch", "ignored-folder"])
    }

    @Test func ignoresSelectedPendingFilesAndDirectoryWithoutRemovingTheirContent() async throws {
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let project = ChangePath("fixture-project")
        let cache = ChangePath(project.value + "/local artifacts")
        let payload = ChangePath(cache.value + "/cache.data")
        let log = ChangePath(project.value + "/src/generated[1]@file.log")
        let retained = ChangePath(project.value + "/src/keep.log")
        let content = Data("fixture content\n".utf8)
        for path in [payload, log, retained] {
            let file = fixture.workingCopy.appendingPathComponent(path.value)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: file)
        }
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.performLocal(.add, at: [project])?.value
        copy.changes.setShowIgnored(true)
        await copy.refresh()
        #expect(copy.localTargets(.ignoreItem, at: [cache, log, payload]) == [cache, log, payload])
        #expect(copy.localTargets(.ignoreExtension, at: [cache, log]) == [log])

        copy.performLocal(.ignoreItem, at: [cache, log])
        let confirmation = try #require(copy.localConfirmation)
        #expect(confirmation.includesAdditions)
        #expect(confirmation.itemCount == 3)
        copy.cancelLocalConfirmation()
        #expect(copy.changes.outline.commitScope.paths.isSuperset(of: [cache, log, payload, retained]))

        // Selecting a directory and its descendant only needs the parent rule.
        copy.performLocal(.ignoreItem, at: [cache, payload, log])
        await copy.confirmLocal(try #require(copy.localConfirmation))?.value
        let ignored = Set(copy.changes.sections.first { $0.kind == .ignored }?.rows.map(\.path) ?? [])
        #expect(ignored == [cache, log])
        #expect(copy.issues.isEmpty)
        #expect(copy.changes.outline.commitScope.paths.isDisjoint(with: [cache, log, payload]))
        #expect(copy.changes.outline.commitScope.paths.contains(retained))
        #expect(try bytes([payload, log, retained], in: fixture) == [content, content, content])

        copy.openIgnoreRules(parentOf: log)
        let editor = try #require(copy.ignoreRulesEditor)
        await copy.loadIgnoreRules(editor)
        guard case .loaded(let text) = editor.content else { Issue.record("Parent rules did not load"); return }
        #expect(text == "generated[[]1]@file.log\n")
        await copy.saveIgnoreRules("", for: editor, cancelPendingAdditions: false)?.value
        #expect(copy.ignoreRulesEditor == nil)
        #expect(copy.changes.sections.first { $0.kind == .unversioned }?.rows.contains { $0.path == log } == true)
        #expect(copy.changes.sections.first { $0.kind == .ignored }?.rows.map(\.path) == [cache])
        #expect(try bytes([log], in: fixture) == [content])
    }

    @Test func revertsOnlySelectedFilesAndRevalidatesNoiseBeforeRestoringLineEndings() async throws {
        struct Expected: Decodable { let contentChanged: [String] }
        let fixture = try await Sandbox().fixture(.eolNoise)
        let expected: Expected = try fixture.expected()
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let paths = expected.contentChanged.map(ChangePath.init)
        let before = try bytes(paths, in: fixture)
        let two = Set(paths.prefix(2))
        copy.changes.setSelection(two)
        copy.performLocal(.revert, at: copy.changes.selection)
        let request = try #require(copy.localConfirmation)
        #expect(request.itemCount == 2)
        #expect(try bytes(paths, in: fixture) == before)
        await copy.confirmLocal(request)?.value
        let after = try bytes(paths, in: fixture)
        for index in paths.indices { #expect((before[index] != after[index]) == two.contains(paths[index])) }

        let noise = try #require(copy.changes.sections.first { $0.kind == .lineEndings }?.rows.prefix(2))
        let good = try #require(noise.first?.path)
        let stale = try #require(noise.last?.path)
        let goodURL = fixture.workingCopy.appendingPathComponent(good.value)
        let staleURL = fixture.workingCopy.appendingPathComponent(stale.value)
        let goodBefore = try Data(contentsOf: goodURL)
        copy.performLocal(.restoreLineEndings, at: [good, stale, paths[2]])
        let restore = try #require(copy.localConfirmation)
        #expect(restore.itemCount == 2)
        let outside = try Data(contentsOf: staleURL) + Data("// new actual edit\n".utf8)
        try outside.write(to: staleURL)
        await copy.confirmLocal(restore)?.value
        #expect(copy.issues.first?.reason == .changedOnDisk)
        #expect(try Data(contentsOf: goodURL) == goodBefore)
        #expect(try Data(contentsOf: staleURL) == outside)

        copy.performLocal(.restoreLineEndings, at: [good])
        await copy.confirmLocal(try #require(copy.localConfirmation))?.value
        let base = try await fixture.svn(["cat", "-r", "BASE", "--", good.value]).standardOutput
        #expect(try Data(contentsOf: goodURL) == base)
    }

    @Test func revertsExactlyOneHunkAndUndoesExactBytesWhileRejectingExternalChanges() async throws {
        struct Expected: Decodable { let contentChanged: [String] }
        let fixture = try await Sandbox().fixture(.eolNoise, small: true)
        let expected: Expected = try fixture.expected()
        let path = ChangePath(try #require(expected.contentChanged.first))
        let file = fixture.workingCopy.appendingPathComponent(path.value)
        let before = try String(contentsOf: file, encoding: .utf8)
        let second = before.replacingOccurrences(of: "public class", with: "public final class")
        #expect(second != before)
        try Data(second.utf8).write(to: file)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        copy.changes.setSelection([path])
        await copy.changes.compare.waitForContent()
        let display = try #require(copy.changes.compare.display)
        #expect(display.changes.count == 2)
        let edit = try #require(copy.revertHunk(0, from: display.id))
        await edit.value
        let reverted = try String(contentsOf: file, encoding: .utf8)
        #expect(reverted == before)
        #expect(!reverted.contains("\r"))
        #expect(copy.canUndoHunk(for: path))
        await copy.undoHunk()?.value
        #expect(try Data(contentsOf: file) == Data(second.utf8))
        #expect(copy.undoHunk() == nil)

        await copy.changes.compare.waitForContent()
        let stale = try #require(copy.changes.compare.display)
        // Change just the identity that was observed when the comparison loaded.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 50)], ofItemAtPath: file.path)
        await copy.revertHunk(0, from: stale.id)?.value
        #expect(copy.issues.first?.reason == .changedOnDisk)
        #expect(try Data(contentsOf: file) == Data(second.utf8))
    }

    private func bytes(_ paths: [ChangePath], in fixture: Fixture) throws -> [Data] {
        try paths.map { try Data(contentsOf: fixture.workingCopy.appendingPathComponent($0.value)) }
    }
}
