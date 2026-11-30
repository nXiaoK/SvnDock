import XCTest

final class PresentationCoordinatorRegressionTests: XCTestCase {
    func testPresentationCoordinator() async throws {
        try await PresentationCoordinatorRegressionChecks.run()
    }
}
