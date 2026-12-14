import Foundation
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct NonTextConflictTests {
    @Test func rollsBackPropertyEditsAndRetriesWithoutReopeningTheConflict() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let name = "docs/page3.md"
        let other = fixture.root.appendingPathComponent("other")
        _ = try await fixture.sandbox.svn(["propset", "key", "incoming", "--", name], in: other)
        _ = try await fixture.sandbox.svn(["propset", "svn:eol-style", "CRLF", "--", name], in: other)
        _ = try await fixture.sandbox.svn(["commit", "-m", "Incoming properties", "--", name], in: other)
        _ = try await fixture.svn(["propset", "key", "mine", "--", name])
        _ = try await fixture.svn(["propset", "svn:eol-style", "LF", "--", name])
        _ = try await fixture.svn(["update", "--accept", "postpone", "--", name])

        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let path = ChangePath(name)
        copy.showConflict(path)
        await copy.conflict.waitForDescription()
        copy.openConflictResolution()
        await copy.merge.waitForContent()
        copy.merge.chooseProperty("key", as: .theirs)
        copy.merge.chooseProperty("svn:eol-style", as: .custom)
        copy.merge.editProperty("svn:eol-style", value: "invalid")
        try #require(copy.canSaveConflict)
        await copy.saveConflict()?.value
        #expect(copy.merge.saveProblem != nil)
        #expect(try await fixture.svn(["propget", "--strict", "key", "--", name]).standardOutputString == "mine")
        #expect(copy.changes.isConflicted(path))

        copy.merge.editProperty("svn:eol-style", value: "LF")
        await copy.saveConflict()?.value
        #expect(!copy.merge.isPresented)
        #expect(!copy.changes.isConflicted(path))
        #expect(try await fixture.svn(["propget", "--strict", "key", "--", name]).standardOutputString == "incoming")
    }

    @Test func canApplyAnIncomingTreeDeletionAfterConfirmation() async throws {
        let fixture = try await Sandbox().fixture(.conflicts)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let path = ChangePath("src/Removed.java")
        copy.showConflict(path)
        await copy.conflict.waitForDescription()
        copy.openConflictResolution()
        await copy.merge.waitForContent()
        let file = fixture.workingCopy.appendingPathComponent(path.value)
        let before = try Data(contentsOf: file)
        copy.merge.chooseTree(.takeIncomingDeletion)
        #expect(copy.canSaveConflict)
        #expect(copy.saveConflict() == nil)
        #expect(copy.merge.confirmation == .removeTreeFile)
        #expect(try Data(contentsOf: file) == before)
        let task = try #require(copy.confirmTreeConflictDeletion())
        await task.value
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!copy.changes.isConflicted(path))
        #expect(!copy.merge.isPresented)
    }
}
