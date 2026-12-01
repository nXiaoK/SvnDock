import Foundation
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct FileHistoryTests {
    @Test func followsRenamedFileAndJumpsFromBlameToItsHistoricalPath() async throws {
        let fixture = try await Sandbox().fixture(.history, small: true)
        let expected: HistoryFixtureExpected = try fixture.expected()
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let history = copy.history
        await copy.showFileHistory(ChangePath(expected.moved))?.value
        #expect(history.scope?.path == ChangePath(expected.moved))
        #expect(history.revisions.map(\.number) == expected.fileRevisions)
        #expect(history.selection == [expected.base + 2])

        history.setSelection([expected.base])
        await history.detail.waitForDetail()
        let file = try #require(history.detail.selectedFile)
        #expect(file.localPath == ChangePath(expected.moved))
        await history.showBlame(for: file)?.value
        let lines = try #require(history.blame.lines)
        #expect(lines.count > 70)
        #expect(lines.map(\.number) == Array(1...lines.count))
        #expect(lines.allSatisfy { $0.revision != nil && $0.author != nil && $0.date != nil })
        let changed = try #require(lines.first { $0.code.contains("tryLock") })
        #expect(changed.revision == expected.base)
        let ancestor = try #require(lines.first { $0.revision == 1 })
        #expect(ancestor.recency < changed.recency)
        await history.followBlame(ancestor)?.value
        await history.detail.waitForDetail()
        #expect(history.blame.version == nil)
        #expect(history.selection == [1])
        #expect(history.detail.selectedFile?.localPath == ChangePath(expected.source))

        history.setSearchText("过期任务")
        await history.submitSearch()?.value
        #expect(history.revisions.map(\.number) == [expected.base + 2, expected.base, 4, 2])
        await history.clearScope()?.value
        #expect(history.revisions.count == 100)
    }
}
