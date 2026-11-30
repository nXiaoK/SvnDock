import Foundation
import XCTest
@_spi(Testing) @testable import SvnDockCore

final class FinderCommandDiagnosticsTests: XCTestCase {
    func testDismissedUncertainRequestRetainsReplayBarrier() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-dismissal-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FinderSharedStore(directoryURL: directory)
        let coordinator = try FinderCommandQueueCoordinator(directoryURL: directory)
        let command = FinderCommand(kind: .update, paths: ["/tmp/private-working-copy"], workingCopyRoot: "/tmp/private-working-copy")
        _ = try await store.enqueue(command)
        let claimed = try await coordinator.claimCommand(id: command.id, as: .application)
        let claim = try XCTUnwrap(claimed)
        let executing = try await coordinator.markExecuting(claim)
        try await coordinator.quarantine(executing)
        let records = try await coordinator.diagnostics()
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.kind, .uncertain)
        try await coordinator.dismissDiagnostic(id: record.id)
        let remaining = try await coordinator.diagnostics()
        XCTAssertTrue(remaining.isEmpty)
        _ = try await store.enqueue(command)
        let replay = try await coordinator.claimCommand(id: command.id, as: .agent)
        XCTAssertNil(replay)
        let barrier = directory.appendingPathComponent("command-uncertain/\(command.id.uuidString.lowercased()).dismissed.json")
        let text = try String(contentsOf: barrier, encoding: .utf8)
        XCTAssertFalse(text.contains("private-working-copy"))
    }

    func testReceiptRetentionPreservesDeduplicationAndSkipsBarrierDiagnostics() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-receipt-retention-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FinderSharedStore(directoryURL: directory)
        let coordinator = try FinderCommandQueueCoordinator(directoryURL: directory)
        let command = FinderCommand(kind: .cleanup, paths: ["/tmp/wc"], workingCopyRoot: "/tmp/wc")
        _ = try await store.enqueue(command)
        let claimed = try await coordinator.claimCommand(id: command.id, as: .agent)
        let claim = try XCTUnwrap(claimed)
        let executing = try await coordinator.markExecuting(claim)
        try await coordinator.acknowledge(executing, outcome: .completed)
        let removed = try await coordinator.pruneReceipts(olderThan: Date().addingTimeInterval(1))
        XCTAssertEqual(removed, 1)
        _ = try await store.enqueue(command)
        let replay = try await coordinator.claimCommand(id: command.id, as: .application)
        XCTAssertNil(replay)
        let records = try await coordinator.diagnostics()
        XCTAssertTrue(records.isEmpty)
    }

    func testMalformedDeadLetterIsListedAndDismissedWithoutDecodingPayload() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-dead-letter-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = try FinderCommandQueueCoordinator(directoryURL: directory)
        try await coordinator.prepareDirectories()
        let url = directory.appendingPathComponent("command-dead-letter/\(UUID().uuidString.lowercased()).invalid.json")
        try Data("not-json password=secret".utf8).write(to: url)
        let records = try await coordinator.diagnostics()
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.kind, .deadLetter)
        XCTAssertFalse(record.explanation.contains("secret"))
        try await coordinator.dismissDiagnostic(id: record.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
