import CompareKit
import Foundation
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct RevisionDetailTests {
    @Test func keepsThePreviousLayoutOnlyWhileTheNextRevisionLoads() async throws {
        let fixture = try await Sandbox().fixture(.history, small: true)
        let expected: HistoryFixtureExpected = try fixture.expected()
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let detail = copy.history.detail
        copy.setMode(.history)
        await copy.history.waitForPage()
        copy.history.setSelection([expected.base])
        await detail.waitForDetail()
        await detail.compare.waitForContent()
        let file = try #require(detail.selectedFile)
        #expect(detail.compare.display != nil)
        #expect(copy.canReverseRevision)

        copy.history.setSelection([expected.base - 1])
        // The previous revision only holds the views in place. Nothing can act on it.
        #expect(detail.isLoading)
        #expect(detail.entry == nil && detail.selectedFile == nil)
        #expect(detail.layoutEntry?.revision?.number == expected.base)
        #expect(detail.layoutFile?.id == file.id)
        #expect(detail.compare.display == nil && detail.compare.layoutDisplay != nil)
        #expect(!copy.canReverseRevision)
        await detail.waitForDetail()
        #expect(detail.entry?.revision?.number == expected.base - 1)
        #expect(detail.layoutEntry?.revision?.number == expected.base - 1)
        #expect(detail.layoutFile?.id == detail.selectedFile?.id)

        copy.history.setSelection([])
        #expect(detail.layoutEntry == nil && detail.layoutFile == nil)
        #expect(detail.compare.row == nil)
    }

    @Test func comparesCopyAndMoveSourcesAndHandlesNonTextHistory() async throws {
        let fixture = try await Sandbox().fixture(.history, small: true)
        let expected: HistoryFixtureExpected = try fixture.expected()
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let detail = copy.history.detail

        for (number, path, isMove) in [(expected.copyRevision, expected.copy, false),
                                       (expected.moveRevision, expected.moved, true)] {
            await copy.showHistory(at: number)?.value
            await detail.waitForDetail()
            let change = try #require(detail.entry?.changes.first { $0.localPath == ChangePath(path) })
            #expect(change.origin?.path == ChangePath("trunk/" + expected.source))
            #expect(change.origin?.revision == expected.sourceRevision)
            #expect(change.isMove == isMove)
            detail.selectFile(change.id)
            await detail.compare.waitForContent()
            let display = try #require(detail.compare.display)
            let source = fixture.repository.appendingPathComponent("trunk/" + expected.source).absoluteString
            let data = try await fixture.svn(["cat", "--", source + "@" + String(expected.sourceRevision)]).standardOutput
            #expect(display.base?.encoded() == data)
            #expect(display.working != nil)
        }

        await copy.showHistory(at: expected.propertyRevision)?.value
        await detail.waitForDetail()
        await detail.compare.waitForContent()
        guard case .properties(let properties) = detail.compare.content else {
            Issue.record("Expected a historical property comparison")
            return
        }
        #expect(properties == [.init(name: "owner", base: nil, working: .text("order-team"))])

        await copy.showHistory(at: expected.base + 1)?.value
        await detail.waitForDetail()
        let binary = try #require(detail.entry?.changes.first { $0.localPath == ChangePath(expected.binaryPath) })
        detail.selectFile(binary.id)
        await detail.compare.waitForContent()
        guard case .binary(let before, let after) = detail.compare.content else {
            Issue.record("Expected historical binary content")
            return
        }
        #expect(before?.byteCount == 256)
        #expect(after?.byteCount == 512)
        #expect(before?.modifiedAt != nil)
        #expect(after?.modifiedAt != nil)
        let deleted = try #require(detail.entry?.changes.first { $0.localPath == ChangePath(expected.deletedPath) })
        detail.selectFile(deleted.id)
        await detail.compare.waitForContent()
        #expect(detail.compare.display?.base?.lines.first == "# 旧版部署指南")
        #expect(detail.compare.display?.working == nil)

        await copy.showHistory(at: expected.base)?.value
        await detail.waitForDetail()
        #expect(detail.entry?.message == expected.detailMessage)
        let addedPath = expected.detailPaths[1]
        let added = try #require(detail.entry?.changes.first { $0.localPath == ChangePath(addedPath) })
        detail.selectFile(added.id)
        await detail.compare.waitForContent()
        #expect(detail.compare.display?.base == nil)
        #expect(detail.compare.display?.working != nil)
        var patch: String?
        await detail.copyPatch { patch = $0 }?.value
        #expect(patch?.contains("lock.tryLock") == true)

        let changed = try #require(detail.entry?.changes.first { $0.localPath == ChangePath(expected.moved) })
        let diskFile = fixture.workingCopy.appendingPathComponent(expected.moved)
        let local = try Data(contentsOf: diskFile) + Data("// fixture-only work\n".utf8)
        try local.write(to: diskFile)
        detail.selectFile(changed.id)
        detail.toggleWorkingCopyComparison()
        await detail.compare.waitForContent()
        #expect(detail.compare.display?.working?.encoded() == local)
    }
}
