import Foundation
import SvnDockCore
#if !SVNDOCK_APP_SMOKE
@testable import SvnDockApp
#endif

@MainActor
enum MetadataLifecycleRegressionChecks {
    static func run() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("svndock-metadata-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let shared = try FinderSharedStore(directoryURL: temporary.appendingPathComponent("shared"))
        let copies = (0..<10).map { index in
            WorkingCopy(name: "fixture-\(index)", localPath: temporary.appendingPathComponent("wc-\(index)"),
                        repositoryURL: URL(string: "https://svn.example.test/repository/trunk"),
                        repositoryRootURL: URL(string: "https://svn.example.test/repository"),
                        repositoryUUID: "fixture", revision: 12)
        }
        for copy in copies { try FileManager.default.createDirectory(at: copy.localPath, withIntermediateDirectories: true) }
        try await shared.writeRegisteredRoots(copies)
        let cache = WorkingCopyMetadataCache(url: shared.directoryURL.appendingPathComponent("app-working-copy-metadata-v1.json"))
        try cache.save(copies)
        let runner = MetadataInfoFixtureRunner()
        let service = try CoreSvnDockService(sharedStore: shared,
            executableLocator: SVNExecutableLocator(candidatePaths: ["/usr/bin/true"]), processRunner: runner)
        let cached = try await service.loadRegisteredWorkingCopies()
        try check(cached.count == copies.count && cached.allSatisfy { $0.repositoryUUID == "fixture" && $0.revision == 12 },
                  "registration loading restores cached identity without waiting for svn info")
        try check(await runner.infoCalls == 0, "registration loading never starts serial metadata processes")
        let store = SvnDockStore(service: service)
        await store.startIfNeeded()
        try await RegressionWait.until(timeout: .seconds(5), interval: .milliseconds(1),
                                       timeoutError: Failure("metadata requests did not start")) {
            await runner.pendingCount == 3
        }
        try check(store.hasLoadedStatus && !store.isInteractionBlocked,
                  "workspace interaction starts while metadata processes remain pending")
        await runner.releaseAll()
        await store.workspaceMetadata.waitUntilReady()
        try check(await runner.maximumConcurrent == 3, "metadata refresh limits process concurrency to three")
        try check(store.workingCopies.allSatisfy { $0.revision == 43 } && store.metadataWarningsByWorkingCopyID.isEmpty,
                  "background completion updates every cached revision without blocking startup")
        let removed = cached[0]
        try await service.unregisterWorkingCopy(id: removed.id)
        let calls = await runner.infoCalls
        do {
            _ = try await service.refreshWorkingCopyMetadata(for: removed)
            throw Failure("retired identity was revived")
        } catch is SvnDockServiceError {}
        try check(await runner.infoCalls == calls, "retired registrations fail before another SVN process starts")
        try check(try cache.load()[removed.id] == nil, "unregistration removes the matching metadata cache record")
        let restarted = try CoreSvnDockService(sharedStore: shared,
            executableLocator: SVNExecutableLocator(candidatePaths: ["/usr/bin/true"]), processRunner: runner)
        let restored = try await restarted.loadRegisteredWorkingCopies()
        try check(restored.count == 9 && restored.allSatisfy { $0.revision == 43 },
                  "new service instances reuse successful metadata and preserve removals")
        print("Metadata lifecycle checks passed: cached startup, three concurrent reads, persistence and retired IDs")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
    private struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }
}

private actor MetadataInfoFixtureRunner: ProcessRunning {
    private(set) var infoCalls = 0
    private(set) var maximumConcurrent = 0
    private var active = 0
    private var shouldHold = true
    private var pending: [CheckedContinuation<Void, Never>] = []
    var pendingCount: Int { pending.count }

    func releaseAll() {
        shouldHold = false
        let continuations = pending
        pending = []
        for continuation in continuations { continuation.resume() }
    }

    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        let xml: String
        if invocation.arguments.first == "info" {
            infoCalls += 1
            active += 1
            maximumConcurrent = max(maximumConcurrent, active)
            if shouldHold { await withCheckedContinuation { pending.append($0) } }
            defer { active -= 1 }
            xml = """
            <info><entry path="." kind="dir" revision="43">
            <url>https://svn.example.test/repository/trunk</url>
            <repository><root>https://svn.example.test/repository</root><uuid>fixture</uuid></repository>
            <wc-info><wcroot-abspath>\(invocation.currentDirectoryURL!.path)</wcroot-abspath><schedule>normal</schedule></wc-info>
            </entry></info>
            """
        } else {
            xml = "<status><target path=\".\"></target></status>"
        }
        return ProcessResult(terminationStatus: 0, terminationReason: .exit,
                             standardOutput: Data(xml.utf8), standardError: Data())
    }
}
