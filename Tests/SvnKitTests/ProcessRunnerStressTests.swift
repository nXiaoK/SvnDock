import Foundation
import XCTest
@testable import SvnKit

final class ProcessRunnerStressTests: XCTestCase {
    func testConcurrentFullDuplexProcessesDrainBothOutputStreams() async throws {
        let count = 32
        let input = Data(repeating: 0x61, count: 262_144)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<count {
                group.addTask {
                    let result = try await ProcessRunner().run(ProcessInvocation(
                        executableURL: URL(fileURLWithPath: "/bin/sh"),
                        arguments: ["-c", "head -c 262144 /dev/zero; head -c 262144 /dev/zero >&2; cat >/dev/null"],
                        standardInput: input))
                    guard result.succeeded, result.standardOutput.count == 262_144, result.standardError.count == 262_144 else {
                        throw StressFailure.incompleteOutput
                    }
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(15))
                throw StressFailure.timedOut
            }
            do {
                for _ in 0..<count { try await group.next() }
                group.cancelAll()
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    func testMoreProcessesThanDispatchWorkerThreadsAllFinish() async throws {
        let count = 96
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<count {
                group.addTask {
                    let result = try await ProcessRunner().run(ProcessInvocation(
                        executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 1; printf done"]))
                    guard result.succeeded, result.standardOutputString == "done" else { throw StressFailure.incompleteOutput }
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(30))
                throw StressFailure.timedOut
            }
            do {
                for _ in 0..<count { try await group.next() }
                group.cancelAll()
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    func testStreamingRetainsOnlyRequestedStreamsAndDeliversEveryChunk() async throws {
        for retention in [ProcessOutputRetention.standardError, .none] {
            let counter = StreamCounter()
            let result = try await ProcessRunner().run(ProcessInvocation(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "head -c 2097152 /dev/zero; printf diagnostic >&2"], outputRetention: retention),
                onOutput: { counter.record($0) })
            XCTAssertTrue(result.succeeded)
            XCTAssertTrue(result.standardOutput.isEmpty)
            XCTAssertEqual(result.standardErrorString, retention == .standardError ? "diagnostic" : "")
            XCTAssertEqual(counter.counts.0, 2_097_152)
            XCTAssertEqual(counter.counts.1, "diagnostic".utf8.count)
        }
    }

    func testOutputBoundsStillApplyToUnretainedStreams() async throws {
        do {
            _ = try await ProcessRunner().run(ProcessInvocation(
                executableURL: URL(fileURLWithPath: "/usr/bin/head"), arguments: ["-c", "128", "/dev/zero"],
                outputByteLimit: 32, outputRetention: .none))
            XCTFail("Discarding capture must not bypass the output safety bound")
        } catch let error as ProcessRunnerError {
            XCTAssertEqual(error, .outputLimitExceeded(32))
        }
    }

    private final class StreamCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var stdout = 0
        private var stderr = 0
        func record(_ chunk: ProcessOutputChunk) {
            lock.lock()
            defer { lock.unlock() }
            if chunk.stream == .standardOutput { stdout += chunk.data.count } else { stderr += chunk.data.count }
        }
        var counts: (Int, Int) {
            lock.lock()
            defer { lock.unlock() }
            return (stdout, stderr)
        }
    }

    private enum StressFailure: Error { case incompleteOutput, timedOut }
}
