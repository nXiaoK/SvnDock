import XCTest

final class MetadataLifecycleRegressionTests: XCTestCase {
    func testCachedStartupConcurrencyPersistenceAndRetiredIDs() async throws {
        try await MetadataLifecycleRegressionChecks.run()
    }
}
