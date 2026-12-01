import Foundation
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct NonTextConflictTests {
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
