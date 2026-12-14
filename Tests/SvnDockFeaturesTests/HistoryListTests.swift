import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
struct HistoryListTests {
    @Test func returningToHistoryAfterCommitRefreshesOnceAndPreservesTheAnchor() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let history = copy.history
        copy.setMode(.history)
        await history.waitForPage()
        try #require(history.revisions.map(\.number) == [1])
        let anchor = HistoryScrollAnchor(item: .revision(1), offset: 7)
        history.setSelection([1])
        history.rememberScroll(anchor)
        copy.setMode(.changes)
        await copy.changes.onlyCommitPaths([ChangePath("semi;colon.txt")])?.value
        copy.changes.setCommitMessage("Save a local edit")
        await copy.commit()?.value
        try #require(copy.lastCommitResult == .committed(.init(revision: 2, count: 1, verified: false)))
        #expect(!history.isLoading)
        #expect(history.revisions.map(\.number) == [1])

        copy.setMode(.history)
        await history.waitForPage()
        #expect(history.revisions.map(\.number) == [2, 1])
        #expect(history.selection == [1])
        #expect(history.scrollAnchor == anchor)
        copy.setMode(.changes)
        copy.setMode(.history)
        #expect(!history.isLoading)
    }

    @Test func refreshKeepsTheLastLoadedAnchorWhenTheServerAddsRevisions() async throws {
        let fixture = try await Sandbox().fixture(.history, small: true)
        let expected: HistoryFixtureExpected = try fixture.expected()
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        copy.setMode(.history)
        let history = copy.history
        await history.waitForPage()
        let oldest = try #require(history.revisions.last?.number)
        let anchor = HistoryScrollAnchor(item: .revision(oldest), offset: 7)
        history.rememberScroll(anchor)
        history.setSelection([oldest])

        let outside = fixture.repository.appendingPathComponent("outside-the-checkout").absoluteString
        let inside = fixture.repository.appendingPathComponent("trunk/new-directory").absoluteString
        _ = try await fixture.svn(["mkdir", "-m", "outside checkout scope", "--", outside])
        _ = try await fixture.svn(["mkdir", "-m", "new scoped revision", "--", inside])
        await history.refresh()?.value
        #expect(history.revisions.first?.number == expected.head + 2)
        #expect(!history.revisions.contains { $0.number == expected.head + 1 })
        #expect(history.incomingCount == 4)
        #expect(history.revisions.contains { $0.number == oldest })
        #expect(history.scrollAnchor == anchor)
        #expect(history.selection == [oldest])
    }

    @Test func paginatesOneThousandFixtureRevisionsAndRetriesTheSameCursor() async throws {
        let fixture = try await Sandbox().fixture(.history)
        let expected: HistoryFixtureExpected = try fixture.expected()
        let failure = HistoryPageFailure()
        let client = try SvnClient(executableURL: SVNExecutableLocator().locate(),
                                   configDirectory: fixture.sandbox.configDirectory,
                                   log: DefaultSvnLog(directory: fixture.sandbox.paths.logs), runner: failure)
        let app = try await historyApp(fixture, client: client)
        let copy = try #require(app.selected)
        let history = copy.history

        copy.setMode(.history)
        await history.waitForPage()
        #expect(expected.head == 1_000)
        #expect(history.revisions.map(\.number) == Array((901...1_000).reversed()))
        #expect(history.incomingCount == 3)
        #expect(history.items.prefix(5).map(\.id) == [
            .revision(1_000), .revision(999), .revision(998), .workingCopy, .revision(997)
        ])

        await failure.failNext()
        await history.loadNextPage()?.value
        let issue = try #require(copy.issues.first { $0.action == .history })
        #expect(issue.reason == .network)
        #expect(history.revisions.count == 100)
        #expect(history.hasMore)
        #expect(app.canRecover(issue, for: copy))
        await app.recover(issue, for: copy)?.value
        #expect(copy.issues.isEmpty)
        #expect(history.revisions.map(\.number) == Array((801...1_000).reversed()))
        for _ in 0..<8 { await history.loadNextPage()?.value }
        #expect(history.revisions.map(\.number) == Array((1...1_000).reversed()))
        #expect(!history.hasMore)
        #expect(history.loadNextPage() == nil)
    }
}

@MainActor
func historyApp(_ fixture: Fixture, client: SvnClient) async throws -> AppModel {
    let paths = fixture.sandbox.paths
    try await WorkingCopyRegistry(location: .init(paths: paths)).save([
        .init(id: UUID(), path: fixture.workingCopy.path, name: "order-service", order: 0)
    ])
    let app = AppModel(paths: paths, client: client)
    await app.start()
    return app
}

private actor HistoryPageFailure: ProcessRunning {
    private var shouldFail = false

    func failNext() { shouldFail = true }

    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        if invocation.arguments.first == "log", shouldFail {
            shouldFail = false
            return .init(terminationStatus: 1, terminationReason: .exit, standardOutput: Data(),
                         standardError: Data("svn: E170013: Connection unavailable for fixture\n".utf8))
        }
        return try await ProcessRunner().run(invocation)
    }
}
