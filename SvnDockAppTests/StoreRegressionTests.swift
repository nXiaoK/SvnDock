import XCTest

final class StoreRegressionTests: XCTestCase {
    func testSelectionAndTreeSnapshotsRemainStable() async throws {
        try await StoreRegressionChecks.selectionAndTreeSnapshotsRemainStable()
    }
    func testFinderIntegrationFailureRemainsVisibleAndCanRetry() async throws {
        try await StoreRegressionChecks.finderIntegrationFailureRemainsVisibleAndCanRetry()
    }
    func testFailedMetadataPreservesRepositoryIdentity() async throws {
        try await StoreRegressionChecks.failedMetadataPreservesRepositoryIdentity()
    }
    func testFailedStatusCannotAppearCleanOrRetainActions() async throws {
        try await StoreRegressionChecks.failedStatusCannotAppearCleanOrRetainActions()
    }
    func testSelectionCancelsDiff() async throws {
        try await StoreRegressionChecks.selectionCancelsDiff()
    }
    func testDirectoryRetryRejectsOldError() async throws {
        try await StoreRegressionChecks.directoryRetryRejectsOldError()
    }
}
