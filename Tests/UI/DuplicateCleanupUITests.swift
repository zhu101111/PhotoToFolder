import XCTest

final class DuplicateCleanupUITests: XCTestCase {
    #if targetEnvironment(simulator)
    func testPreviewKeepsSelectionAndCleanupAsksForConfirmation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--media-preview-3", "--screen-cleanup-folder", "--test-controls",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { app.terminate() }

        let cleanup = app.buttons["duplicates.cleanup"]
        XCTAssertTrue(cleanup.waitForExistence(timeout: 30))
        XCTAssertTrue(cleanup.isHittable)
        XCTAssertTrue(cleanup.isEnabled)
        let preview = app.buttons.matching(identifier: "duplicates.preview").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        preview.tap()
        XCTAssertTrue(app.descendants(matching: .any)["preview.photo"].waitForExistence(timeout: 15))
        app.buttons["duplicates.closePreview"].tap()
        XCTAssertTrue(cleanup.waitForExistence(timeout: 10))
        cleanup.tap()
        XCTAssertTrue(app.buttons["永久删除 3 项"].waitForExistence(timeout: 10))
        app.buttons["取消"].tap()
        XCTAssertTrue(cleanup.waitForExistence(timeout: 10))
        app.buttons["取消勾选"].tap()
        XCTAssertFalse(cleanup.isEnabled)
        app.buttons["选中多余副本"].tap()
        XCTAssertTrue(cleanup.isEnabled)
        cleanup.tap()
        XCTAssertTrue(app.buttons["永久删除 8 项"].waitForExistence(timeout: 10))
        app.buttons["取消"].tap()
    }
    #endif
}
