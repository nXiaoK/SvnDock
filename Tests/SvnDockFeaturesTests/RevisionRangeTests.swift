import Foundation
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct RevisionRangeTests {
    @Test func comparesEachChangedFileAtTheTwoSelectedEndpoints() async throws {
        let fixture = try await Sandbox().fixture(.history, small: true)
        let expected: HistoryFixtureExpected = try fixture.expected()
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        copy.setMode(.history)
        await copy.history.waitForPage()
        let older = expected.base - 1
        let newer = expected.base + 2
        copy.history.setSelection([newer, older])
        let detail = copy.history.detail
        await detail.waitForDetail()
        let entry = try #require(detail.entry)
        #expect(entry.range?.older == older)
        #expect(entry.range?.newer == newer)
        #expect(Set(entry.changes.compactMap { $0.localPath?.value }) ==
            Set(expected.detailPaths + [expected.deletedPath, expected.binaryPath]))

        for change in entry.changes {
            #expect(change.before?.revision == (change.status == .added ? nil : older))
            #expect(change.after?.revision == (change.status == .deleted ? nil : newer))
            detail.selectFile(change.id)
            await detail.compare.waitForContent()
            if change.localPath?.value == expected.binaryPath {
                guard case .binary(let before, let after) = detail.compare.content else {
                    Issue.record("Expected binary range content")
                    continue
                }
                #expect(before?.byteCount == 256)
                #expect(after?.byteCount == 512)
            } else {
                let display = try #require(detail.compare.display)
                #expect((display.base == nil) == (change.status == .added))
                #expect((display.working == nil) == (change.status == .deleted))
                if change.localPath?.value == expected.moved {
                    #expect(display.base?.lines.contains { $0.contains("lock.tryLock") } == false)
                    #expect(display.working?.lines.contains { $0.contains("return record(") } == true)
                }
            }
        }
        copy.history.setSelection([newer])
        await detail.waitForDetail()
        #expect(detail.entry?.revision?.number == newer)
        #expect(detail.entry?.range == nil)
    }
}
