import Foundation

/// Wait for state changes without timers. Recheck the condition while adding
/// the continuation so a transition cannot occur between checking and waiting.
@MainActor
final class AsyncConditionGate {
    private struct Waiter {
        let id: UUID
        let condition: @MainActor () -> Bool
        let continuation: CheckedContinuation<Void, Error>
    }
    private var waiters: [Waiter] = []

    func wait(until condition: @escaping @MainActor () -> Bool) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if condition() {
                    continuation.resume()
                } else {
                    waiters.append(.init(id: id, condition: condition, continuation: continuation))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
    }

    func signal() {
        var ready: [Waiter] = []
        waiters.removeAll { waiter in
            guard waiter.condition() else { return false }
            ready.append(waiter)
            return true
        }
        for waiter in ready { waiter.continuation.resume() }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
