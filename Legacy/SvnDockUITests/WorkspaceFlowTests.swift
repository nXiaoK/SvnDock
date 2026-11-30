import XCTest

final class WorkspaceFlowTests: XCTestCase {
    @MainActor
    func testSelectPreviewAndOpenCommit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        defer { app.terminate() }
        let file = app.descendants(matching: .any)["status.guides/install.md"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 15))
        file.click()
        let preview = app.descendants(matching: .any)["inspector.fileHeader"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        let commit = app.buttons["workspace.commit"]
        XCTAssertTrue(commit.isEnabled)
        commit.click()
        XCTAssertTrue(app.textViews["commit.message"].waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Commit form after selecting a file"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons.matching(identifier: "关闭并保留草稿").firstMatch.click()
        XCTAssertTrue(commit.waitForExistence(timeout: 5))
    }
}
