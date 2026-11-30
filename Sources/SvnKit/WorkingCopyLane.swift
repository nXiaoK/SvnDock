import Foundation

actor WorkingCopyLane {
    private enum Mode { case read, write }

    private struct Waiter {
        let id: UUID
        let mode: Mode
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var readers = 0
    private var writing = false
    private var queue: [Waiter] = []
    private let didEnqueue: (@Sendable () -> Void)?

    init(didEnqueue: (@Sendable () -> Void)? = nil) { self.didEnqueue = didEnqueue }

    func withRead<Value: Sendable>(_ operation: @Sendable () async throws -> Value) async throws -> Value {
        try await withLease(.read, operation)
    }

    func withWrite<Value: Sendable>(_ operation: @Sendable () async throws -> Value) async throws -> Value {
        try await withLease(.write, operation)
    }

    private func withLease<Value: Sendable>(_ mode: Mode,
                                            _ operation: @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.append(Waiter(id: id, mode: mode, continuation: continuation))
                didEnqueue?()
                admitWaiting()
            }
        } onCancel: {
            Task { await self.cancelWaiting(id) }
        }
        defer {
            switch mode {
            case .read: readers -= 1
            case .write: writing = false
            }
            admitWaiting()
        }
        try Task.checkCancellation()
        return try await operation()
    }

    private func cancelWaiting(_ id: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        queue.remove(at: index).continuation.resume(throwing: CancellationError())
        admitWaiting()
    }

    private func admitWaiting() {
        guard !writing else { return }
        while let first = queue.first {
            switch first.mode {
            case .read:
                guard readers < 4 else { return }
                readers += 1
            case .write:
                guard readers == 0 else { return }
                writing = true
            }
            queue.removeFirst().continuation.resume()
            if writing { return }
        }
    }
}
