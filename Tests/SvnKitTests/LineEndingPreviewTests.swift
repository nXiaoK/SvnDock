import Foundation
@testable import SvnKit
import Testing
import TestSupport

struct LineEndingPreviewTests {
    @Test func previewTracksBaseAndPropertyValuesForEachFile() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let log = DefaultSvnLog(directory: fixture.sandbox.paths.logs)
        let engine = try makeEngine(fixture, log: log)
        let first = try RelativePath("docs/page1.md")
        let second = try RelativePath("docs/page2.md")
        let paths = [first, second]
        for path in paths {
            try Data("local\r\n".utf8).write(to: fixture.workingCopy.appendingPathComponent(path.value))
        }
        _ = try await fixture.svn(["propset", "svn:mime-type", "text/plain", "--", first.value])
        #expect(try await engine.previewLineEndingPreservation(paths).eligible == Set(paths))
        _ = try await fixture.svn(["propset", "svn:mime-type", "application/octet-stream", "--", first.value])
        #expect(try await engine.previewLineEndingPreservation(paths).eligible == [second])
        _ = try await fixture.svn(["propdel", "svn:mime-type", "--", first.value])
        _ = try await fixture.svn(["propset", "svn:eol-style", "CRLF", "--", first.value])
        let preview = try await engine.previewLineEndingPreservation(paths)
        #expect(preview.skipped == [first])
        #expect(preview.eligible == [second])

        _ = try await fixture.svn(["commit", "-m", "Change the file BASE", "--", second.value])
        let before = await log.entries().count
        let updated = try await engine.previewLineEndingPreservation(paths)
        #expect(updated.eligible.isEmpty)
        #expect(updated.skipped == [first])
        let cats = await log.entries().dropFirst(before).filter { $0.command == "cat" }
        #expect(cats.map { $0.arguments.last } == [second.value])
    }

    @Test func commitRechecksWorkingBytesAndPropertiesAfterPreview() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let log = DefaultSvnLog(directory: fixture.sandbox.paths.logs)
        let engine = try WorkingCopyEngine(root: fixture.workingCopy, id: UUID(), client: makeClient(fixture.sandbox, log: log),
                                           journalDirectory: fixture.sandbox.root.appendingPathComponent("journal"))
        let first = try RelativePath("docs/page1.md")
        let second = try RelativePath("docs/page2.md")
        let paths = [first, second]
        let working = Data("local\r\n".utf8)
        try working.write(to: fixture.workingCopy.appendingPathComponent(second.value))
        #expect(try await engine.previewLineEndingPreservation(paths).eligible == [second])
        try working.write(to: fixture.workingCopy.appendingPathComponent(first.value))
        _ = try await fixture.svn(["propset", "svn:mime-type", "application/octet-stream", "--", second.value])
        let outcome = await engine.commit(.init(paths: paths, message: "Check line endings", author: "fixture",
                                                keepRepositoryLineEndings: true))
        guard case .committed(let revision) = outcome else { Issue.record("Expected commit"); return }
        let firstBase = try await fixture.svn(["cat", "-r", String(revision), "--", first.value]).standardOutput
        let secondBase = try await fixture.svn(["cat", "-r", String(revision), "--", second.value]).standardOutput
        #expect(firstBase == Data("local\n".utf8))
        #expect(secondBase == working)
        #expect(try Data(contentsOf: fixture.workingCopy.appendingPathComponent(first.value)) == working)
    }

    @Test func commitRejectsMimeChangeWhileReadingBaseAndRestoresWorkingBytes() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let first = try RelativePath("docs/page1.md")
        let second = try RelativePath("docs/page2.md")
        let paths = [first, second]
        let working = Data("local\r\n".utf8)
        for path in paths {
            try working.write(to: fixture.workingCopy.appendingPathComponent(path.value))
        }
        // Both MIME values report modified properties, so a status check alone cannot detect the edit.
        _ = try await fixture.svn(["propset", "svn:mime-type", "text/plain", "--", second.value])
        let runner = MimeChangeDuringBaseRead(fixture: fixture, reading: first, changing: second)
        let log = DefaultSvnLog(directory: fixture.sandbox.paths.logs)
        let client = try makeClient(fixture.sandbox, log: log, runner: runner)
        let engine = WorkingCopyEngine(root: fixture.workingCopy, id: UUID(), client: client,
                                       journalDirectory: fixture.sandbox.root.appendingPathComponent("journal"))
        let expected = try await engine.targetStatus(paths).mapValues(CommitChange.init)
        let outcome = await engine.commit(.init(paths: paths, message: "Preserve text endings", author: "fixture",
                                                keepRepositoryLineEndings: true, expected: expected))
        if case .failed(let error) = outcome {
            #expect(error.kind == .changedOnDisk)
        } else {
            Issue.record("Expected the MIME change to stop the commit")
        }
        for path in paths {
            #expect(try Data(contentsOf: fixture.workingCopy.appendingPathComponent(path.value)) == working)
        }
        let mime = try await fixture.svn(["propget", "--strict", "svn:mime-type", "--", second.value])
        #expect(mime.standardOutputString == "application/octet-stream")
        #expect(await log.entries().allSatisfy { $0.command != "commit" })
        let head = try await fixture.svn(["info", "--show-item", "revision", "--", fixture.repository.absoluteString])
        #expect(head.standardOutputString.trimmingCharacters(in: .whitespacesAndNewlines) == "2")
    }
}

private struct MimeChangeDuringBaseRead: ProcessRunning {
    let fixture: Fixture
    let reading: RelativePath
    let changing: RelativePath

    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        let result = try await ProcessRunner().run(invocation)
        if invocation.arguments.first == "cat", invocation.arguments.last == reading.value {
            _ = try await fixture.svn(["propset", "svn:mime-type", "application/octet-stream", "--", changing.value])
        }
        return result
    }
}
