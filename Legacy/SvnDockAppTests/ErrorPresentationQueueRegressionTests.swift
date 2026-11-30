import XCTest

final class ErrorPresentationQueueRegressionTests: XCTestCase {
    func testErrorPresentationQueue() async throws {
        try await ErrorPresentationQueueRegressionChecks.run()
    }
}
