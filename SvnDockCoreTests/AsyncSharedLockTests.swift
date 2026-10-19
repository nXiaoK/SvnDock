import Darwin
import Foundation
import XCTest
@testable import SvnDockCore

final class AsyncSharedLockTests: XCTestCase {
    func testBadgeLockWaitYieldsActorAndCancellationPreservesRegistry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-badge-lock-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FinderSharedStore(directoryURL: directory)
        let original = WorkingCopy(localPath: directory.appendingPathComponent("original"))
        try await store.writeRegisteredRoots([original])
        let lease = try TestFileLease(url: directory.appendingPathComponent("badge-snapshot.lock"))
        defer { lease.release() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { lease.release() }
        let pending = Task { try await store.writeRegisteredRoots([WorkingCopy(localPath: directory.appendingPathComponent("replacement"))]) }
        try await Task.sleep(for: .milliseconds(50))
        let start = Date()
        let existing = try await store.loadRegisteredRoots()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "A waiting filesystem lease must yield the actor")
        XCTAssertEqual(existing.roots.map(\.id), [original.id])
        pending.cancel()
        do {
            try await pending.value
            XCTFail("Cancelled lock wait must not publish its registry change")
        } catch is CancellationError { }
        lease.release()
        let after = try await store.loadRegisteredRoots()
        XCTAssertEqual(after.roots.map(\.id), [original.id])
    }

    func testQueueLockWaitYieldsActorAndCanBeCancelled() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SvnDock-queue-lock-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = try FinderCommandQueueCoordinator(directoryURL: directory)
        try await coordinator.prepareDirectories()
        let lease = try TestFileLease(url: directory.appendingPathComponent("command-state.lock"))
        defer { lease.release() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { lease.release() }
        let pending = Task { try await coordinator.location(of: UUID()) }
        try await Task.sleep(for: .milliseconds(50))
        let start = Date()
        try await coordinator.prepareDirectories()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "Queue actor must remain available while its file lock is held")
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("Cancelled queue lock wait must throw")
        } catch is CancellationError { }
    }
}

private final class TestFileLease: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32?

    init(url: URL) throws {
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        guard svnDockFlock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw POSIXError(.EWOULDBLOCK)
        }
        self.descriptor = descriptor
    }

    func release() {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor else { return }
        self.descriptor = nil
        _ = svnDockFlock(descriptor, LOCK_UN)
        close(descriptor)
    }

    deinit { release() }
}
