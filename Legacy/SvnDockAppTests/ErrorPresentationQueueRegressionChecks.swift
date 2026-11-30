import Foundation
#if !SVNDOCK_APP_SMOKE
@testable import SvnDockApp
#endif

@MainActor
enum ErrorPresentationQueueRegressionChecks {
    static func run() async throws {
        let store = SvnDockStore(service: MockSvnDockService())
        var first = SvnDockUserFacingError(title: "Mutation failed", message: "Original failure")
        let second = SvnDockUserFacingError(title: "Refresh failed", message: "Follow-up failure")
        let third = SvnDockUserFacingError(title: "Finder failed", message: "Queue recovery failure")
        store.presentedError = first
        store.presentedError = second
        store.presentedError = third
        try check(store.presentedError?.id == first.id, "a follow-up failure cannot overwrite the original alert")
        first.message = "Updated original failure"
        store.presentedError = first
        store.presentedError = second
        try check(store.presentedError?.message == first.message, "updating an existing error preserves its identity and order")

        store.presentedError = nil
        try check(store.presentedError == nil && store.hasPendingErrors && store.hasBlockingPresentation,
                  "the alert dismissal gap keeps the interaction gate closed while errors remain queued")
        store.presentedError = nil
        try await RegressionWait.until(timeout: .seconds(5), interval: .milliseconds(1), timeoutError: Failure("second alert was not promoted")) {
            store.presentedError?.id == second.id
        }
        store.dismissError(id: third.id)
        try check(store.presentedError?.id == second.id, "removing a queued recovery error cannot dismiss an unrelated alert")
        store.presentedError = nil
        try check(!store.hasPendingErrors && !store.hasBlockingPresentation,
                  "duplicate writes do not replay errors and the last dismissal releases interaction")

        var queue: ErrorPresentationQueue? = ErrorPresentationQueue()
        queue?.present(first)
        queue?.present(second)
        queue?.dismissCurrent()
        weak var releasedQueue = queue
        defer { releasedQueue = nil }
        queue = nil
        await Task.yield()
        try check(releasedQueue == nil, "pending alert promotion does not retain its released owner")
        print("Error presentation queue checks passed: ordered failures, duplicate IDs, recovery removal and dismissal gates")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
    private struct Failure: Error { let message: String; init(_ message: String) { self.message = message } }
}
