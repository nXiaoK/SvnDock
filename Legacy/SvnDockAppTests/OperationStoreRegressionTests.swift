import XCTest

final class OperationStoreRegressionTests: XCTestCase {
    func testIndependentWorkingCopiesRemainUsable() async throws {
        try await OperationStoreRegressionChecks.independentWorkingCopiesRemainUsable()
    }
    func testUpdateAllRefreshesEveryAttemptedCopy() async throws {
        try await OperationStoreRegressionChecks.updateAllRefreshesEveryAttemptedCopy()
    }
    func testUpdateAllRetainsIndividualResults() async throws {
        try await OperationStoreRegressionChecks.updateAllRetainsIndividualResults()
    }

    func testCancelledUpdateStopsRemainingCopies() async throws {
        try await OperationStoreRegressionChecks.cancelledUpdateStopsRemainingCopies()
    }

    func testCommitOutcomesReflectExecutionCertainty() async throws {
        try await OperationStoreRegressionChecks.commitOutcomesReflectExecutionCertainty()
    }
}
