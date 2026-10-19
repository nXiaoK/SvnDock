import Foundation
#if !SVNDOCK_APP_SMOKE
@testable import SvnDockApp
#endif

@MainActor
enum OperationCoordinatorRegressionChecks {
    static func run() async throws {
        let coordinator = OperationCoordinator()
        let first = UUID()
        let second = UUID()
        let write = coordinator.begin(.updating, detail: "first", for: [first])
        let read = coordinator.begin(.refreshing, detail: "second", for: [second])
        try check(coordinator.isMutating(first) && !coordinator.isMutating(second),
                  "a mutation belongs only to its captured working copy")
        coordinator.finish(read)
        try check(coordinator.operationsByWorkingCopyID[first]?.kind == .updating,
                  "finishing a second copy's scan cannot clear the first copy's update")
        coordinator.finish(write)
        try check(!coordinator.hasAnyMutation, "the last lease releases mutation availability")

        let operation = Task {
            await coordinator.runCancellable(for: [first]) {
                do { try await Task.sleep(for: .seconds(30)) } catch {}
                return Task.isCancelled
            }
        }
        try await RegressionWait.until(timeout: .seconds(5), interval: .milliseconds(1),
                                       timeoutError: Failure("cancellable operation did not start")) {
            coordinator.canCancelOperation(for: first)
        }
        coordinator.cancelActiveOperation(for: second)
        coordinator.cancelActiveOperation(for: first)
        try check(await operation.value, "cancellation reaches only the requested operation task")
        try check(!coordinator.canCancelOperation(for: first), "completed task handles are released")

        let gate = AsyncConditionGate()
        var ready = false
        let registered = AsyncStream<Void>.makeStream()
        var didRegister = false
        let waiter = Task {
            try await gate.wait {
                if !didRegister { registered.continuation.yield(()); didRegister = true }
                return ready
            }
        }
        var events = registered.stream.makeAsyncIterator()
        _ = await events.next()
        ready = true
        gate.signal()
        try await waiter.value
        let cancelled = Task {
            try await gate.wait {
                registered.continuation.yield(())
                return false
            }
        }
        _ = await events.next()
        cancelled.cancel()
        do {
            try await cancelled.value
            throw Failure("cancelled state waiter unexpectedly completed")
        } catch is CancellationError {}
        registered.continuation.finish()
        print("Operation coordinator checks passed: per-copy leases, cancellation and event wakeups")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
    private struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }
}
