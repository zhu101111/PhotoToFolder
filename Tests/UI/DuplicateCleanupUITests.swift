import XCTest

final class DuplicateCleanupUITests: XCTestCase {
    #if targetEnvironment(simulator)
    func testSyntheticPhotoAlbumScan() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CI_ALBUM_CHECK"] == "1",
                          "Requires a disposable CI simulator")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--media-preview-3", "--screen-cleanup-album", "--check-photos",
                               "--test-controls", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "SyntheticAlbum"
            shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = system.buttons.matching(NSPredicate(
            format: "label IN %@", ["Allow Full Access", "允许完全访问", "允许完全访问权限"]
        )).firstMatch
        if allow.waitForExistence(timeout: 15) {
            allow.tap()
        }
        let cleanup = app.buttons["duplicates.cleanup"]
        XCTAssertTrue(cleanup.waitForExistence(timeout: 60), "Album scan failed: \(app.debugDescription)")
        XCTAssertTrue(cleanup.isEnabled)
    }

    func testAlbumPreviewPreservesSelectionAndSmartSelectionKeepsFavorite() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--media-preview-3", "--screen-cleanup-album", "--test-controls",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { app.terminate() }

        let cleanup = app.buttons["duplicates.cleanup"]
        XCTAssertTrue(cleanup.waitForExistence(timeout: 30))
        XCTAssertTrue(cleanup.isEnabled)
        XCTAssertFalse(app.buttons["IMG_1201.JPG"].isSelected)
        XCTAssertTrue(app.buttons["IMG_1202.JPG"].isSelected)
        app.buttons["预览 IMG_1202.JPG"].tap()
        let close = app.buttons["关闭"]
        XCTAssertTrue(close.waitForExistence(timeout: 10), "Preview close button not found.\n\(app.debugDescription)")
        close.tap()
        XCTAssertTrue(cleanup.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["IMG_1202.JPG"].isSelected)
        app.buttons["全部取消勾选"].tap()
        XCTAssertFalse(cleanup.isEnabled)
        app.buttons["智能选中副本"].tap()
        XCTAssertTrue(cleanup.isEnabled)
        XCTAssertFalse(app.buttons["IMG_1201.JPG"].isSelected)
        XCTAssertTrue(app.buttons["IMG_1202.JPG"].isSelected)
    }

    func testSwitchSourcesAndReturnThroughToolbox() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--media-preview-3", "--screen-cleanup-album", "--test-controls",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { app.terminate() }
        let cleanup = app.buttons["duplicates.cleanup"]
        XCTAssertTrue(cleanup.waitForExistence(timeout: 30))
        app.buttons["文件夹"].tap()
        XCTAssertTrue(app.buttons["扫描重复文件"].waitForExistence(timeout: 8))
        app.buttons["相册"].tap()
        XCTAssertTrue(cleanup.waitForExistence(timeout: 8))
        XCTAssertTrue(cleanup.isHittable)
        app.buttons["文件夹导入"].tap()
        XCTAssertTrue(app.buttons["另一文件夹"].waitForExistence(timeout: 8))
        app.buttons["另一文件夹"].tap()
        app.buttons["苹果相册"].tap()
        app.buttons["工具箱"].tap()
        XCTAssertTrue(cleanup.waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["tool.cleanup"].waitForExistence(timeout: 8))
        app.buttons["tool.cleanup"].tap()
        XCTAssertTrue(cleanup.waitForExistence(timeout: 8))
    }

    func testFolderImportCanPreviewWithoutLosingSelection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--media-preview-1", "--screen-import-ready", "--test-controls"]
        app.launch()
        defer { app.terminate() }

        let browse = app.buttons["import.browse"]
        XCTAssertTrue(browse.waitForExistence(timeout: 30))
        browse.tap()
        let select = app.buttons["import.select"]
        XCTAssertTrue(select.waitForExistence(timeout: 10))
        select.tap()
        let file = app.buttons["import.file"]
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        file.tap()
        let importSelected = app.buttons["import.selected"]
        XCTAssertTrue(importSelected.isEnabled)
        app.buttons["import.preview"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["preview.photo"].waitForExistence(timeout: 15))
        app.buttons["import.closePreview"].tap()
        XCTAssertTrue(importSelected.waitForExistence(timeout: 10))
        XCTAssertTrue(importSelected.isEnabled)
    }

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
