public enum EventWaitError: Error {
    case timedOut
    case streamEnded
}

/// Waits for a synchronization point. The timeout only stops a hung test; a fully loaded parallel round
/// can keep the main actor busy for many seconds, so it is not a timed check.
public func firstEvent<Value: Sendable>(
    in stream: AsyncStream<Value>, timeout: Duration = .seconds(60)
) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            guard let value = await iterator.next() else { throw EventWaitError.streamEnded }
            return value
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw EventWaitError.timedOut
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else { throw EventWaitError.streamEnded }
        return value
    }
}
