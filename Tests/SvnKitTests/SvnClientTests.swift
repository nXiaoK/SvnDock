import Foundation
@testable import SvnKit
import Testing
import TestSupport

struct SvnClientTests {
    @Test func generatesDefaultConfigArgumentsForProductionAndPrivateArgumentsForTests() throws {
        let sandbox = try Sandbox()
        let tool = sandbox.root.appendingPathComponent("svn")
        let log = DefaultSvnLog(directory: sandbox.paths.logs)
        let repository = try #require(URL(string: "https://svn.example.test/fixture"))
        let arguments = ["info", "--xml", "--", repository.absoluteString + "@HEAD"]
        let defaultClient = SvnClient(executableURL: tool, log: log)
        let fixtureClient = SvnClient(executableURL: tool, configDirectory: sandbox.configDirectory, log: log)
        // Only prepare commands here. Running svn in tests requires a private configuration.
        let invocation = defaultClient.invocation(arguments, directory: sandbox.root)
        let production = try defaultClient.configure(invocation, credentials: nil, remember: false, username: nil)
        let fixture = try fixtureClient.configure(invocation, credentials: nil, remember: false, username: nil)
        #expect(production.arguments.contains("--non-interactive"))
        #expect(!production.arguments.contains("--config-dir"))
        #expect(fixture.arguments.contains("--config-dir"))
        #expect(fixture.arguments.contains(sandbox.configDirectory.path))
        #expect(try defaultClient.interactiveRepositoryInfo(at: repository) == [tool.path, "info", "--", arguments[3]])
    }

    @Test func mapsStableCodesAndPrefersUnderlyingCauses() {
        let cases: [(Int, SvnError.Kind)] = [
            (155011, .outOfDate), (160028, .outOfDate), (170004, .outOfDate),
            (155015, .conflicted), (170001, .authenticationRequired), (215004, .authenticationRequired),
            (170013, .network), (175002, .network), (60, .network), (61, .network),
            (230001, .certificateUntrusted), (155004, .workingCopyLocked), (155037, .workingCopyLocked),
            (165001, .hookRejected), (160035, .lockedByOther), (160037, .lockedByOther),
            (195022, .lockedByOther), (155007, .notAWorkingCopy), (175013, .forbidden),
            (155021, .workingCopyFormatUnsupported), (155036, .workingCopyFormatUnsupported)
        ]
        for (code, kind) in cases {
            #expect(SvnError.classify([code], suppliedCredentials: false) == kind)
        }
        #expect(SvnError.classify([170013, 215004], suppliedCredentials: true) == .authenticationFailed)
        #expect(SvnError.classify([170013, 230001], suppliedCredentials: false) == .certificateUntrusted)
        #expect(SvnError.errorCodes(in: "svn: E000060: detail\nsvn: E175002: detail") == [60, 175002])
        #expect(SvnError.classify([999999], suppliedCredentials: false) == .other)
    }

    @Test func realUnsupportedVersionAndMissingExecutableHaveTypedErrors() async throws {
        let sandbox = try Sandbox()
        let tool = sandbox.root.appendingPathComponent("fixture-svn")
        try Data("#!/bin/sh\nprintf '1.9.12\\n'\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let log = DefaultSvnLog(directory: sandbox.paths.logs)
        let locator = SVNExecutableLocator(candidatePaths: [tool.path])
        await withSvnError(.unsupportedVersion) {
            _ = try await SvnClient.detect(
                locator: locator, environment: [:], configDirectory: sandbox.configDirectory,
                log: log, directory: sandbox.root
            )
        }
        await withSvnError(.executableMissing) {
            _ = try await SvnClient.detect(
                locator: .init(candidatePaths: []), environment: [:], configDirectory: sandbox.configDirectory,
                log: log, directory: sandbox.root
            )
        }
        #expect(await log.entries().count == 1)
    }

    @Test func realOutOfDateCommitAndNonWorkingCopy() async throws {
        let fixture = try await Sandbox().fixture(.incoming)
        let log = DefaultSvnLog(directory: fixture.sandbox.paths.logs)
        let client = try makeClient(fixture.sandbox, log: log)
        #expect(try await client.version(in: fixture.sandbox.root) >= .minimum)
        let copy = WorkingCopy(localPath: fixture.workingCopy)
        let path = try RelativePath("docs/page0.md")
        await withSvnError(.outOfDate, codes: [155011, 160028]) {
            _ = try await client.run(.commit(paths: [path.value], message: "out-of-date fixture", keepLocks: false, depth: .empty),
                                     in: copy, paths: [path], network: true)
        }
        await withSvnError(.notAWorkingCopy, codes: [155007]) {
            _ = try await client.info(in: WorkingCopy(localPath: fixture.sandbox.root))
        }
        let entries = await log.entries()
        #expect(entries.map(\.command) == ["version", "commit", "info"])
        #expect(entries.map(\.exitCode) == [0, 1, 1])
        #expect(entries.allSatisfy { $0.duration >= 0 })
    }

    @Test func realAuthenticationRejectsWrongPasswordWithoutLoggingCredentials() async throws {
        let fixture = try await Sandbox().fixture(.unicode)
        let log = DefaultSvnLog(directory: fixture.sandbox.paths.logs)
        let client = try makeClient(fixture.sandbox, log: log)
        try await fixture.withSvnserve { url in
            await withSvnError(.authenticationRequired) {
                _ = try await client.repositoryInfo(at: url, directory: fixture.sandbox.root)
            }
            await withSvnError(.authenticationFailed) {
                _ = try await client.repositoryInfo(at: url, directory: fixture.sandbox.root,
                                                   credentials: .init(username: "fixture", password: "definitely-wrong"))
            }
            let info = try await client.repositoryInfo(at: url, directory: fixture.sandbox.root,
                                                      credentials: .init(username: "fixture", password: "fixture-password"))
            #expect(info.repositoryUUID != nil)
        }
        let disk = try String(contentsOf: fixture.sandbox.paths.logs.appendingPathComponent("svn.log"), encoding: .utf8)
        #expect(disk.contains("authenticationFailed"))
        #expect(!disk.contains("definitely-wrong"))
        #expect(!disk.contains("fixture-password"))
    }

    @Test func timeoutTerminatesTheProcessAndRecordsTheInvocation() async throws {
        let sandbox = try Sandbox()
        let log = DefaultSvnLog(directory: sandbox.paths.logs)
        let client = SvnClient(executableURL: URL(fileURLWithPath: "/bin/sleep"), configDirectory: sandbox.configDirectory,
                               log: log, networkTimeout: .milliseconds(100), runner: TimeoutFixtureRunner())
        await withSvnError(.timeout) {
            _ = try await client.repositoryInfo(at: try #require(URL(string: "svn://127.0.0.1:1/repo")), directory: sandbox.root)
        }
        let entry = try #require(await log.entries().first)
        #expect(entry.kind == .timeout)
    }

    @Test func redactsDiagnosticSecretsAndSummarizesLargeSelections() async throws {
        let sandbox = try Sandbox()
        let log = DefaultSvnLog(directory: sandbox.paths.logs)
        let runner = FailingFixtureRunner()
        let client = try makeClient(sandbox, log: log, runner: runner)
        let paths = try (1...6).map { try RelativePath("synthetic-selection-\($0)") }
        let result: Result<SvnInvocationResult, SvnError>
        do {
            result = .success(try await client.execute(
                .init(executableURL: client.executableURL,
                      arguments: ["info", "--", "https://fixture:fixture-password@example.test/repo"] + paths.map(\.value)),
                paths: paths, credentials: .init(username: "fixture", password: "fixture-password")
            ))
        } catch {
            result = .failure(error)
        }
        guard case let .failure(error) = result else { Issue.record("Expected a command failure"); return }
        #expect(!error.detail.contains("fixture-password"))
        #expect(!error.detail.contains("fixture@"))
        let entry = try #require(await log.entries().first)
        #expect(entry.arguments.last == "<6 paths>")
        #expect(!entry.arguments.joined().contains("synthetic-selection"))
        #expect(!entry.arguments.joined().contains("fixture-password"))
        #expect(entry.standardOutputTail?.contains("https://example.test/repo") == true)
        #expect(entry.standardOutputTail?.contains("fixture-password") == false)
        #expect(entry.standardErrorTail?.contains("fixture-password") == false)
    }

    @Test func rotatesLogsAndKeepsOnlyTheMostRecent500Records() async throws {
        let sandbox = try Sandbox()
        let log = DefaultSvnLog(directory: sandbox.paths.logs, maximumFileSize: 2048)
        for index in 0..<510 {
            await log.record(.init(id: UUID(), workingCopyID: nil, command: "status", arguments: [String(index)],
                                   startedAt: .now, duration: 0, exitCode: 0, codes: [], kind: nil,
                                   activityID: nil, standardOutputTail: nil, standardErrorTail: nil))
        }
        let entries = await log.entries()
        #expect(entries.count == 500)
        #expect(entries.first?.arguments == ["10"])
        #expect(entries.last?.arguments == ["509"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.paths.logs.path).count == 5)
    }
}

func makeClient(_ sandbox: Sandbox, log: any SvnLog, runner: any ProcessRunning = ProcessRunner()) throws -> SvnClient {
    try SvnClient(executableURL: SVNExecutableLocator().locate(), configDirectory: sandbox.configDirectory,
                  log: log, runner: runner)
}

func withSvnError(_ expected: SvnError.Kind, codes: [Int] = [],
                  _ body: () async throws -> Void) async {
    do {
        try await body()
        Issue.record("Expected \(expected)")
    } catch let error as SvnError {
        #expect(error.kind == expected)
        #expect(Set(codes).isSubset(of: Set(error.codes)))
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

private struct TimeoutFixtureRunner: ProcessRunning {
    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        try await ProcessRunner().run(.init(executableURL: invocation.executableURL, arguments: ["10"],
                                           currentDirectoryURL: invocation.currentDirectoryURL))
    }
}

private struct FailingFixtureRunner: ProcessRunning {
    func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
        .init(terminationStatus: 1, terminationReason: .exit,
              standardOutput: Data("https://fixture:fixture-password@example.test/repo".utf8),
              standardError: Data("svn: E215004: fixture-password https://fixture:fixture-password@example.test/repo".utf8))
    }
}
