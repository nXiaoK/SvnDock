import Foundation

@MainActor
enum RegressionWait {
    static func until(timeout: Duration, interval: Duration,
                      timeoutError: @autoclosure () -> any Error,
                      _ condition: @MainActor () async throws -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while try await !condition() {
            guard clock.now < deadline else { throw timeoutError() }
            try await Task.sleep(for: interval)
        }
    }
}
