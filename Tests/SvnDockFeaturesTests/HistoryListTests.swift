import Foundation
import SvnDockShared
@testable import SvnDockFeatures
import SvnKit
import Testing
import TestSupport

@MainActor
struct HistoryListTests {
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
