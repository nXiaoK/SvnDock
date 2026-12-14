import Foundation
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
struct CommitScopeTests {
    @Test(arguments: [false, true])
    func requiresExplicitSelectionOfCopiedAndReplacedParents(copied: Bool) async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let parent = ChangePath(copied ? "cloned" : "legacy")
        let child = ChangePath(parent.value + "/bom.txt")
        let directory = fixture.workingCopy.appendingPathComponent(parent.value)
        if copied {
            _ = try await fixture.svn(["copy", "--", "legacy", parent.value])
            _ = try await fixture.svn(["propset", "team", "extra", "--", parent.value])
        } else {
            _ = try await fixture.svn(["delete", "--force", "--", parent.value])
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data("new contents\n".utf8).write(to: directory.appendingPathComponent("bom.txt"))
        if !copied { _ = try await fixture.svn(["add", "--", parent.value]) }

        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.changes.onlyCommitPaths([child])?.value
        copy.changes.setCommitMessage("Review one child")
        #expect(copy.changes.checkedCount == 1)
        #expect(copy.changes.commitBlock == .missingParent(parent))
        #expect(copy.commit() == nil)
        let listing = try await fixture.svn(["list", fixture.repository.appendingPathComponent("legacy").absoluteString])
        #expect(listing.standardOutputString.contains("gbk.properties"))

        await copy.changes.setIncluded(true, for: [parent])?.value
        #expect(copy.changes.checkedCount == 2)
        #expect(copy.canCommit)
        await copy.commit()?.value
        #expect(copy.lastCommitResult == .committed(.init(revision: 2, count: 2, verified: false)))
        let log = try await fixture.svn(["log", "--xml", "-v", "-r", "2", fixture.repository.absoluteString])
        let entry = try #require(SVNXMLParser.parseLog(log.standardOutput).first)
        #expect(Set(entry.changedPaths.map(\.path)) == ["/" + parent.value, "/" + child.value])
    }

    @Test func refusesToCommitADeletionMarkedAfterReviewingAModification() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let path = ChangePath("docs/page1.md")
        await copy.changes.onlyCommitPaths([path])?.value
        await copy.waitForCommitOptions()
        copy.changes.setCommitMessage("Edit local page")
        _ = try await fixture.svn(["delete", "--force", "--", path.value])
        try #require(copy.changes.localTarget(at: path)?.row.status == .modified)
        await copy.commit()?.value
        #expect(copy.lastCommitResult == .notCommitted(verified: false))
        #expect(copy.issues.first?.reason == .changedOnDisk)
        #expect(copy.changes.localTarget(at: path)?.row.status == .deleted)
        #expect(copy.changes.commitMessage == "Edit local page")
        let listing = try await fixture.svn(["list", fixture.repository.appendingPathComponent("docs").absoluteString])
        #expect(listing.standardOutputString.contains("page1.md"))
    }
}
