import XCTest

final class ImageScramblerUITests: XCTestCase {
    #if targetEnvironment(simulator)
    func testRoundTripPreviewRestoreAndSaveOptions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--media-preview-3", "--screen-scramble-ready", "--test-controls",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { app.terminate() }

        let status = app.staticTexts["scramble.status"]
        func waitForStatus(_ label: String) {
            let match = NSPredicate(format: "label == %@", label)
            let result = XCTNSPredicateExpectation(predicate: match, object: status)
            XCTAssertEqual(XCTWaiter.wait(for: [result], timeout: 20), .completed)
        }
        XCTAssertTrue(status.waitForExistence(timeout: 30))
        waitForStatus("载入原图")
        app.buttons["scramble.encode"].tap()
        waitForStatus("已混淆 1 次")
        app.buttons["scramble.preview"].tap()
        let close = app.buttons["scramble.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        close.tap()
        app.buttons["scramble.decode"].tap()
        waitForStatus("载入原图")
        app.buttons["scramble.decode"].tap()
        waitForStatus("已解混淆 1 次")
        app.buttons["scramble.restore"].tap()
        waitForStatus("载入原图")
        app.buttons["scramble.save"].tap()
        XCTAssertTrue(app.buttons["存到文件"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["存入相册"].exists)
    }
    #endif
}
