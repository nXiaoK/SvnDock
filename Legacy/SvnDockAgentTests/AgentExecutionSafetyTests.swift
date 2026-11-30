import Foundation
@_spi(Testing) import SvnDockCore
import XCTest
@testable import SvnDockAgent

final class AgentExecutionSafetyTests: XCTestCase {
    func testReadOnlyAuthenticationFailureIsRejectedWithoutMutationOrSecrets() async throws {
        let fixture = try await Fixture(mode: .preflightFailure("svn: E170013: connection\nsvn: E215004: password=secret"))
        defer { fixture.remove() }
        let command = try await fixture.enqueue()
        let summary = await fixture.processor.processAvailableCommands()
        XCTAssertEqual(summary.rejected, 1)
        XCTAssertEqual(summary.quarantined, 0)
        let invocations = await fixture.runner.commands
        XCTAssertEqual(invocations, ["info", "info"])
        let location = try await fixture.coordinator.location(of: command.id)
        XCTAssertEqual(location, .completed(.rejected))
        let diagnostic = try XCTUnwrap(fixture.queue.existingDiagnostic(for: command.id))
        XCTAssertTrue(diagnostic.summary.contains("authentication"))
        XCTAssertFalse(diagnostic.summary.contains("secret"))
        XCTAssertFalse(diagnostic.retryable)
    }

    func testConnectionFailureAfterMutationStartsRemainsUncertain() async throws {
        let fixture = try await Fixture(mode: .mutationFailure("svn: E170013: connection closed after a partial update"))
        defer { fixture.remove() }
        let command = try await fixture.enqueue()
        let summary = await fixture.processor.processAvailableCommands()
        XCTAssertEqual(summary.rejected, 0)
        XCTAssertEqual(summary.quarantined, 1)
        let invocations = await fixture.runner.commands
        XCTAssertEqual(invocations, ["info", "info", "update"])
        let location = try await fixture.coordinator.location(of: command.id)
        XCTAssertEqual(location, .uncertain)
    }

    func testRetiredRegistrationIsRejectedAgainInsideTheExecutionLease() async throws {
        let fixture = try await Fixture(mode: .success)
        defer { fixture.remove() }
        let request = FinderCommand(kind: .update, paths: [fixture.root.path], workingCopyRoot: fixture.root.path)
        let validated = try AgentCommandValidator().validate(request, registeredRoots: fixture.queue.loadRegisteredRoots())
        _ = try await fixture.shared.unregister(id: fixture.copy.id)
        do {
            try await fixture.executor.execute(validated)
            XCTFail("A retired registration must not reach the mutation runner")
        } catch let error as AgentExecutionError {
            if case .preExecutionRejected = error { } else { XCTFail("Expected a safe pre-execution rejection") }
        }
        let invocations = await fixture.runner.commands
        XCTAssertTrue(invocations.isEmpty)
    }

    func testFailureAdvicePrioritizesSpecificSVNCodes() {
        XCTAssertEqual(SVNFailureCategory(standardError: "E170013 then E230001"), .serverCertificate)
        XCTAssertEqual(SVNFailureCategory(standardError: "E170013 then E215004"), .authentication)
        XCTAssertEqual(SVNFailureCategory(standardError: "E155004"), .workingCopyLocked)
        XCTAssertNil(SVNFailureCategory(standardError: "unknown localized error").guidance)
    }

    private final class Fixture {
        let directory: URL
        let root: URL
        let copy: WorkingCopy
        let shared: FinderSharedStore
        let queue: AgentQueueStore
        let coordinator: FinderCommandQueueCoordinator
        let runner: ScriptedRunner
        let executor: SvnDockCoreCommandExecutor
        let processor: FinderCommandQueueProcessor

        init(mode: ScriptedRunner.Mode) async throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-agent-safety-\(UUID())")
            root = directory.appendingPathComponent("wc")
            try FileManager.default.createDirectory(at: root.appendingPathComponent(".svn"), withIntermediateDirectories: true)
            copy = WorkingCopy(localPath: root)
            shared = try FinderSharedStore(directoryURL: directory)
            try await shared.writeRegisteredRoots([copy])
            queue = try AgentQueueStore(baseDirectoryURL: directory)
            try queue.prepareDirectories()
            coordinator = try FinderCommandQueueCoordinator(directoryURL: directory)
            let acquiredLease = try await coordinator.acquireConsumerLease(for: .agent)
            let lease = try XCTUnwrap(acquiredLease)
            runner = ScriptedRunner(root: root, mode: mode)
            executor = try SvnDockCoreCommandExecutor(baseDirectoryURL: directory,
                executableURL: URL(fileURLWithPath: "/usr/bin/true"), runner: runner)
            processor = try FinderCommandQueueProcessor(store: queue, coordinator: coordinator,
                consumerLease: lease, executor: executor)
        }

        func enqueue() async throws -> FinderCommand {
            let command = FinderCommand(kind: .update, paths: [root.path], workingCopyRoot: root.path)
            _ = try await shared.enqueue(command)
            return command
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    private actor ScriptedRunner: ProcessRunning {
        enum Mode: Sendable { case preflightFailure(String), mutationFailure(String), success }
        let root: URL
        let mode: Mode
        var commands: [String] = []

        init(root: URL, mode: Mode) { self.root = root; self.mode = mode }

        func run(_ invocation: ProcessInvocation) async throws -> ProcessResult {
            let command = invocation.arguments[0]
            commands.append(command)
            if command == "info" {
                if invocation.arguments.contains("--revision"), case let .preflightFailure(message) = mode {
                    return result(status: 1, error: message)
                }
                return result(output: "<info><entry path=\".\" kind=\"dir\" revision=\"1\"><url>https://svn.example.test/repository</url><repository><root>https://svn.example.test/repository</root><uuid>fixture</uuid></repository><wc-info><wcroot-abspath>\(root.path)</wcroot-abspath></wc-info></entry></info>")
            }
            if command == "update", case let .mutationFailure(message) = mode {
                return result(status: 1, output: "U    partial.txt\n", error: message)
            }
            return result(output: command == "status" ? "<status><target path=\".\"/></status>" : "")
        }

        private func result(status: Int32 = 0, output: String = "", error: String = "") -> ProcessResult {
            .init(terminationStatus: status, terminationReason: .exit,
                  standardOutput: Data(output.utf8), standardError: Data(error.utf8))
        }
    }
}
