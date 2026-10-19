import Foundation
#if !SVNDOCK_APP_SMOKE
@testable import SvnDockApp
#endif

@MainActor
enum PresentationCoordinatorRegressionChecks {
    static func run() async throws {
        let coordinator = PresentationCoordinator()
        var windows = 0
        var dismissed: [SvnDockActivePresentation] = []
        coordinator.willPresent = { windows += 1 }
        coordinator.didDismiss = { dismissed.append($0) }
        coordinator.set(.commit, isPresented: true)
        coordinator.set(.checkout, isPresented: true)
        try check(coordinator.active == .commit && windows == 1,
                  "a second presentation cannot replace the active confirmation")
        coordinator.set(.commit, isPresented: false)
        try check(!coordinator.isBlocking && dismissed == [.commit], "sheet dismissal is owned by the coordinator")
        coordinator.set(.missingDeletion, isPresented: true)
        coordinator.set(.missingDeletion, isPresented: false)
        coordinator.set(.checkout, isPresented: true)
        try check(coordinator.active == nil && coordinator.isBlocking && dismissed == [.commit],
                  "native alert dismissal preserves the captured action until its button callback completes")
        try await RegressionWait.until(timeout: .seconds(5), interval: .milliseconds(1),
                                       timeoutError: Failure("native alert did not finish dismissing")) {
            !coordinator.isBlocking
        }
        try check(dismissed == [.commit, .missingDeletion] && windows == 2,
                  "deferred native alert cleanup runs once and rejects intervening presentations")
        print("Presentation coordinator checks passed: single authority, native action ordering and lifecycle callbacks")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
    private struct Failure: Error { let message: String; init(_ message: String) { self.message = message } }
}
