import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct LineEndingRefreshTests {
    @Test func refreshReusesUnchangedLineEndingPreviews() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let names = (0..<30).map { "sample-\($0).txt" }
        for name in names {
            try Data("first\n".utf8).write(to: fixture.workingCopy.appendingPathComponent(name))
        }
        _ = try await fixture.svn(["add", "--"] + names)
        _ = try await fixture.svn(["commit", "-m", "Import text files", "--"] + names)
        for name in names {
            try Data("second\n".utf8).write(to: fixture.workingCopy.appendingPathComponent(name))
        }

        let sandbox = fixture.sandbox
        let log = TestSvnLog()
        let client = try makeClient(sandbox, log: log)
        try await WorkingCopyRegistry(location: .init(paths: sandbox.paths)).save([
            .init(id: UUID(), path: fixture.workingCopy.path, name: "preview", order: 0)
        ])
        let app = AppModel(paths: sandbox.paths, client: client)
        await app.start()
        let copy = try #require(app.selected)
        await copy.waitForCommitOptions()
        #expect(copy.changes.checkedCount == 32)
        #expect(copy.lineEndingPreview.eligibleCount == 0)
        let cold = await log.commands
        #expect(cold.count { $0 == "proplist" } == 1)
        #expect(cold.count { $0 == "cat" } == 32)

        let duration = await ContinuousClock().measure {
            await copy.refresh()
            await copy.waitForCommitOptions()
        }
        let warm = await log.commands.dropFirst(cold.count)
        print("Warm refresh of 32 text edits including line-ending preview: \(duration), commands: \(warm)")
        #expect(warm.count { $0 == "proplist" } == 1)
        #expect(!warm.contains("cat"))

        let before = await log.commands.count
        try Data("third\r\n".utf8).write(to: fixture.workingCopy.appendingPathComponent(names[0]))
        await copy.refresh()
        await copy.waitForCommitOptions()
        #expect(copy.lineEndingPreview.eligible == [ChangePath(names[0])])
        let incremental = await log.commands.dropFirst(before)
        #expect(incremental.count { $0 == "cat" } == 1)
        #expect(incremental.count { $0 == "proplist" } == 1)
    }
}
