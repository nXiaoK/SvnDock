import Foundation

@MainActor
public final class MainActorHeartbeat {
    private var longest: Duration = .zero
    private var task: Task<Void, Never>?

    public init() {
        task = Task { [weak self] in
            let clock = ContinuousClock()
            var previous = clock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(5)) }
                catch { return }
                let now = clock.now
                if let self { longest = max(longest, previous.duration(to: now)) }
                previous = now
            }
        }
    }

    public func stop() async -> Duration {
        task?.cancel()
        await task?.value
        return longest
    }

    deinit { task?.cancel() }
}
