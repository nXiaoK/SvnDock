import XCTest
@testable import SvnDockCore

final class SVNPathTests: XCTestCase {
    func testLexicalContainmentPreservesComponentBoundaries() {
        XCTAssertTrue(SVNPath.contains("/wc", under: "/wc"))
        XCTAssertTrue(SVNPath.contains("/wc/folder/file", under: "/wc"))
        XCTAssertFalse(SVNPath.contains("/wc-other/file", under: "/wc"))
        XCTAssertFalse(SVNPath.contains("/WC/file", under: "/wc"))
        XCTAssertTrue(SVNPath.contains("/wc/文本@name", under: "/wc/"))
        XCTAssertFalse(SVNPath.contains("/wc", under: "/wc/"))
    }

    func testRootAndRelativePathSemanticsRemainExplicit() {
        XCTAssertTrue(SVNPath.contains("/wc/file", under: "/"))
        XCTAssertFalse(SVNPath.contains("wc/file", under: "/"))
        XCTAssertTrue(SVNPath.contains("folder/file", under: "folder"))
        XCTAssertFalse(SVNPath.contains("folder-other/file", under: "folder"))
        XCTAssertTrue(SVNPath.contains("./file", under: "."))
        XCTAssertFalse(SVNPath.contains("file", under: "."))
    }
}
