import XCTest

final class FinderPathIndexRegressionTests: XCTestCase {
    func testIndexedFinderScopeAndLargeSnapshotRouting() throws {
        try FinderPathIndexRegressionChecks.run()
    }
}
