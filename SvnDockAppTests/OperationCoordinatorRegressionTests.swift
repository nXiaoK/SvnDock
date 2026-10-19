import XCTest

final class OperationCoordinatorRegressionTests: XCTestCase {
    func testPerCopyLifetimesCancellationAndStateWakeups() async throws {
        try await OperationCoordinatorRegressionChecks.run()
    }
}
