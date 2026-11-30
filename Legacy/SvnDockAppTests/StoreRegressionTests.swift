import XCTest

final class StoreRegressionTests: XCTestCase {
    func testPendingPresentationReleasesWorkspaceSafely() async throws {
        try await StoreRegressionChecks.pendingPresentationReleasesWorkspaceSafely()
    }
    func testSyntheticGroupCannotExpandCommitScope() async throws {
        try await StoreRegressionChecks.syntheticGroupCannotExpandCommitScope()
    }
    func testExternalRefreshDoesNotWaitForPresentation() async throws {
        try await StoreRegressionChecks.externalRefreshDoesNotWaitForPresentation()
    }
    func testBackgroundRefreshPreservesReadingState() async throws {
        try await StoreRegressionChecks.backgroundRefreshPreservesReadingState()
    }
    func testDiffEncodingChangesReuseOriginalBytes() async throws {
        try await StoreRegressionChecks.diffEncodingChangesReuseOriginalBytes()
    }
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
