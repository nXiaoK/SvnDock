import Foundation
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
struct HistoryWriteTests {
    @Test(arguments: [false, true])
    func reversesARevisionLocallyAndReportsAnyConflicts(makeConflict: Bool) async throws {
        let fixture = try await Sandbox().fixture(.history, small: true)
        let expected: HistoryFixtureExpected = try fixture.expected()
        if makeConflict {
            let file = fixture.workingCopy.appendingPathComponent(expected.moved)
            let contents = try String(contentsOf: file, encoding: .utf8)
            try Data(contents.replacingOccurrences(of: "return input;", with: "return localOverride;").utf8).write(to: file)
        }
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.showHistory(at: expected.base)?.value
        await copy.history.detail.waitForDetail()
        copy.requestReverseRevision()
        let prompt = try #require(copy.historyConfirmation)
        #expect(prompt.fileCount == 3)
        #expect(copy.operation == nil)
        await (try #require(copy.confirmHistoryWrite(prompt))).value

        if makeConflict {
            #expect(copy.issues.first { $0.action == .reverseRevision }?.reason == .conflicted(1))
            #expect(copy.counts?.conflicts == 1)
            #expect(copy.historyWriteNotice == nil)
        } else {
            #expect(copy.issues.isEmpty)
            #expect(copy.historyWriteNotice?.changedCount == 3)
            #expect(copy.mode == .history)
            let statuses = try await fixture.svn(["status", "--xml"])
            let entries = try SVNXMLParser.parseStatus(statuses.standardOutput, workingCopyURL: fixture.workingCopy)
            #expect(Set(entries.filter { [.modified, .deleted].contains($0.status) }.map(\.path)) == Set(expected.detailPaths))
        }
        let head = try await fixture.svn(["info", "--show-item", "revision", "-r", "HEAD", "--", fixture.repository.absoluteString])
        #expect(head.standardOutputString.trimmingCharacters(in: .whitespacesAndNewlines) == String(expected.head))
    }

    @Test func restoresOnlyTheSelectedLiteralFileAndItsPropertiesAndRejectsDirtyContent() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let relative = "at@sign.txt"
        let file = fixture.workingCopy.appendingPathComponent(relative)
        let sibling = fixture.workingCopy.appendingPathComponent("semi;colon.txt")
        let siblingBytes = try Data(contentsOf: sibling)
        _ = try await fixture.svn(["propset", "fixture:owner", "team-b", "--", relative + "@"])
        _ = try await fixture.svn(["commit", "-m", "historical property and text", "--", relative + "@"])
        _ = try await fixture.svn(["update"])
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        await copy.showHistory(at: 2)?.value
        await copy.history.detail.waitForDetail()
        let row = try #require(copy.history.detail.selectedFile)
        #expect(row.localPath?.value == relative)

        copy.requestHistoryRestore(row, before: true)
        let plan = try #require(copy.historyConfirmation)
        #expect(plan.fileCount == 1)
        try Data("late local edit\n".utf8).write(to: file)
        await (try #require(copy.confirmHistoryWrite(plan))).value
        #expect(copy.issues.first { $0.action == .restoreHistoryFile }?.reason == .changedOnDisk)
        #expect(try Data(contentsOf: file) == Data("late local edit\n".utf8))
        _ = try await fixture.svn(["revert", "--", relative + "@"])
        _ = try await fixture.svn(["propset", "fixture:local", "keep-local", "--", relative + "@"])
        copy.requestHistoryRestore(row, before: true)
        let propertyPlan = try #require(copy.historyConfirmation)
        await (try #require(copy.confirmHistoryWrite(propertyPlan))).value
        #expect(copy.issues.first { $0.action == .restoreHistoryFile }?.reason == .changedOnDisk)
        let localProperty = try await fixture.svn(["propget", "--strict", "fixture:local", "--", relative + "@"])
        #expect(localProperty.standardOutputString == "keep-local")
        _ = try await fixture.svn(["revert", "--", relative + "@"])
        copy.requestHistoryRestore(row, before: true)
        let retry = try #require(copy.historyConfirmation)
        await (try #require(copy.confirmHistoryWrite(retry))).value
        #expect(try Data(contentsOf: file) == Data("v1\n".utf8))
        #expect(try Data(contentsOf: sibling) == siblingBytes)
        #expect(copy.historyWriteNotice?.changedCount == 1)
        let properties = try await fixture.svn(["proplist", "--", relative + "@"])
        #expect(!properties.standardOutputString.contains("fixture:owner"))
        #expect(!properties.standardOutputString.contains("svn:mergeinfo"))
        let base = try await fixture.svn(["info", "--show-item", "revision", "--", relative + "@"])
        #expect(base.standardOutputString.trimmingCharacters(in: .whitespacesAndNewlines) == "2")
    }

    @Test func restoresBinaryBytesAndUsesTheSourceOfARename() async throws {
        let fixture = try await Sandbox().fixture(.history, small: true)
        let expected: HistoryFixtureExpected = try fixture.expected()
        _ = try await fixture.svn(["update", "-r", String(expected.head)])
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        for (revision, path, source, sourceRevision, before) in [
            (expected.moveRevision, expected.moved, expected.source, expected.sourceRevision, true),
            (expected.moveRevision, expected.moved, expected.moved, expected.moveRevision, false),
            (expected.base + 1, expected.binaryPath, expected.binaryPath, expected.base, true)
        ] {
            await copy.showHistory(at: revision)?.value
            await copy.history.detail.waitForDetail()
            let change = try #require(copy.history.detail.entry?.changes.first { $0.localPath == ChangePath(path) })
            copy.requestHistoryRestore(change, before: before)
            let plan = try #require(copy.historyConfirmation)
            await (try #require(copy.confirmHistoryWrite(plan))).value
            let url = fixture.repository.appendingPathComponent("trunk/" + source).absoluteString
            let historical = try await fixture.svn(["cat", "--", url + "@" + String(sourceRevision)]).standardOutput
            #expect(try Data(contentsOf: fixture.workingCopy.appendingPathComponent(path)) == historical)
            #expect(copy.historyWriteNotice?.changedCount == 1)
            _ = try await fixture.svn(["revert", "--", path])
        }
    }
}
