import Foundation
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct HistorySearchTests {
    @Test func searchesEveryServerPageByMessageAuthorAndPathAndJumpsByNumber() async throws {
        let fixture = try await Sandbox().fixture(.history)
        let expected: HistoryFixtureExpected = try fixture.expected()
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        copy.setMode(.history)
        await copy.history.waitForPage()
        let history = copy.history
        #expect(!history.revisions.contains { $0.number == expected.lookupRevision })

        for query in [expected.lookupMessage, expected.lookupAuthor, expected.lookupPath] {
            history.setSearchText(query)
            await history.submitSearch()?.value
            #expect(history.revisions.map(\.number) == [expected.lookupRevision])
        }
        await history.clearSearch()?.value
        #expect(history.revisions.count == 100)

        for query in ["r123", "123"] {
            history.setSearchText(query)
            await history.submitSearch()?.value
            #expect(history.selection == [expected.lookupRevision])
            #expect(history.revisions.first?.number == expected.lookupRevision)
            #expect(history.scrollAnchor?.item == .revision(expected.lookupRevision))
            await history.clearSearch()?.value
        }
        history.setSearchText("r9999")
        await history.submitSearch()?.value
        #expect(history.missingRevision == 9999)
        #expect(copy.issues.isEmpty)

        await history.clearSearch()?.value
        let newest = try #require(history.revisions.first)
        let newestDate = try #require(newest.date)
        let author = try #require(newest.author)
        let start = newestDate.addingTimeInterval(-48 * 3600)
        let end = newestDate.addingTimeInterval(-6 * 3600)
        let matching = history.revisions.filter { $0.author == author && (start..<end).contains($0.date ?? .distantPast) }
        try #require(!matching.isEmpty)
        await history.setFilters(.init(author: author, from: start, before: end))?.value
        #expect(history.revisions == matching)
        #expect(history.incomingCount == nil)
    }
}
