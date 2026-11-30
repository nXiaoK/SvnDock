import Foundation

/// Replaces a model's pending work. Check cancellation after each suspension
/// before publishing results or passing a state write to storage.
@MainActor
final class LatestTask {
    private var current: Task<Void, Never>?
    private var identifier: UUID?

    @discardableResult
    func start(_ operation: @escaping @MainActor @Sendable () async -> Void) -> Task<Void, Never> {
        current?.cancel()
        let task = Task { await operation() }
        current = task
        identifier = UUID()
        return task
    }

    func wait() async { await current?.value }

    func cancel() { current?.cancel() }

    func stopper(reset: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let task = current
        let id = identifier
        return { [weak self] in
            task?.cancel()
            if self?.identifier == id { reset() }
        }
    }
}

actor RefreshSlots {
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let maximum = 3

    func run(_ operation: @MainActor @Sendable () async -> Void) async {
        if running < maximum {
            running += 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
        defer {
            if waiting.isEmpty {
                running -= 1
            } else {
                waiting.removeFirst().resume()
            }
        }
        guard !Task.isCancelled else { return }
        await operation()
    }
}
