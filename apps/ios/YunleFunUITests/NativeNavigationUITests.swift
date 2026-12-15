import XCTest

@MainActor
final class NativeNavigationUITests: XCTestCase {
    private func navigationApplication() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["YUNLEFUN_UI_DISABLE_ANIMATIONS"] = "1"
        return app
    }
    func testGuestCanPresentAndCancelOIDCLoginAtStandardTextSize() {
        checkLoginSheetPresentation(large: false)
    }

    func testGuestCanPresentAndCancelOIDCLoginAtLargestTextSize() {
        checkLoginSheetPresentation(large: true)
    }

    private func checkLoginSheetPresentation(large: Bool) {
        continueAfterFailure = false
        let app = navigationApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName",
                               large ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["我"].waitForExistence(timeout: 10))
        app.tabBars.buttons["我"].tap()
        XCTAssertTrue(app.collectionViews["me.root"].waitForExistence(timeout: 5))
        let login = app.buttons["me.login"]
        XCTAssertTrue(login.waitForExistence(timeout: 5))
        XCTAssertTrue(login.label.hasPrefix("登录云乐坊"))
        login.tap()
        XCTAssertTrue(app.navigationBars["账号"].waitForExistence(timeout: 5))
        let submit = app.buttons["login.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        XCTAssertTrue(submit.isHittable)
        XCTAssertGreaterThanOrEqual(submit.frame.height, 44)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = large ? "native-login-largest" : "native-login-standard"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["取消"].tap()
        XCTAssertTrue(app.collectionViews["me.root"].waitForExistence(timeout: 5))
    }

    func testGuestCanUseHomeOptionsAtLargestTextSize() {
        continueAfterFailure = false
        let app = navigationApplication()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["云居"].waitForExistence(timeout: 10))
        let addApplication = app.buttons["home.add"], options = app.buttons["home.options"]
        XCTAssertTrue(addApplication.isHittable); XCTAssertTrue(options.isHittable)
        options.tap()
        XCTAssertTrue(app.navigationBars["云居选项"].waitForExistence(timeout: 5))
        let optionsAttachment = XCTAttachment(screenshot: app.screenshot())
        optionsAttachment.name = "native-home-options-largest-text"; optionsAttachment.lifetime = .keepAlways; add(optionsAttachment)
        let scan = app.buttons["home.scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: 5)); scan.tap()
        XCTAssertTrue(app.navigationBars["扫一扫"].waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "native-home-scanner-largest-text"; attachment.lifetime = .keepAlways; add(attachment)
        app.navigationBars.buttons["完成"].tap()
        app.navigationBars["云居选项"].buttons["云居"].tap()
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        addApplication.tap()
        XCTAssertTrue(app.tabBars.buttons["工坊"].isSelected)
    }

    func testGuestCanReadEmptyHomeBackupsAndReturn() {
        continueAfterFailure = false
        let app = navigationApplication(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["云居"].waitForExistence(timeout: 10))
        let installed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "打开")).allElementsBoundByIndex.map(\.label)
        app.tabBars.buttons["我"].tap(); app.buttons["设置"].tap(); app.buttons["云居备份"].tap()
        XCTAssertTrue(app.navigationBars["云居备份"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["还没有云居备份"].waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "native-home-backups-empty"; attachment.lifetime = .keepAlways; add(attachment)
        app.tabBars.buttons["云居"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "打开")).allElementsBoundByIndex.map(\.label), installed)
    }

    func testGuestCanReadLegacyImportEmptyStateAndReturn() {
        continueAfterFailure = false
        let app = navigationApplication(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["云居"].waitForExistence(timeout: 10))
        let installed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "打开")).allElementsBoundByIndex.map(\.label)
        app.tabBars.buttons["我"].tap(); app.buttons["设置"].tap()
        app.buttons["旧版数据导入"].tap()
        XCTAssertTrue(app.navigationBars["旧版数据导入"].waitForExistence(timeout: 5))
        let timeoutMessage = "读取旧版记录用时较长，请重新读取。"
        let state = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["未发现旧版记录", timeoutMessage])).firstMatch
        let ready = state.waitForExistence(timeout: 25)
        if !ready || state.label == timeoutMessage {
            let issue = XCTAttachment(string: app.debugDescription)
            issue.name = "native-legacy-import-initial-state"; issue.lifetime = .keepAlways; add(issue)
        }
        XCTAssertTrue(ready, "The reader must finish with an empty result or an explicit timeout")
        if state.label == timeoutMessage {
            let retry = app.buttons["重新读取"]
            XCTAssertTrue(retry.isHittable); retry.tap()
        }
        let empty = app.staticTexts["未发现旧版记录"].waitForExistence(timeout: 25)
        if !empty {
            let issue = XCTAttachment(string: app.debugDescription)
            issue.name = "native-legacy-import-final-state"; issue.lifetime = .keepAlways; add(issue)
        }
        XCTAssertTrue(empty, "A timeout may be retried once; it must never count as empty data")
        XCTAssertFalse(app.buttons["导入到当前云居"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "native-legacy-import-empty"; attachment.lifetime = .keepAlways; add(attachment)
        app.buttons["登录或管理账号"].tap()
        XCTAssertTrue(app.navigationBars["账号管理"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["旧版数据导入"].waitForExistence(timeout: 5))
        app.tabBars.buttons["云居"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "打开")).allElementsBoundByIndex.map(\.label), installed)
    }

    func testGuestCanReachSyncSettingsAndCancelNativeLogin() {
        continueAfterFailure = false
        let app = navigationApplication()
        app.launch()
        let me = app.tabBars.buttons["我"]
        XCTAssertTrue(me.waitForExistence(timeout: 10))
        me.tap()
        XCTAssertTrue(app.collectionViews["me.root"].waitForExistence(timeout: 5))
        let login = app.buttons["me.login"]
        XCTAssertTrue(login.waitForExistence(timeout: 5))
        XCTAssertTrue(login.label.contains("继续你的云乐生活"))
        for title in ["钱包", "云乐坊会员", "我的应用", "个人工坊", "我的举报"] {
            XCTAssertFalse(app.buttons[title].exists, "Guest Me should hide \(title)")
        }
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        app.buttons["云居同步"].tap()
        XCTAssertTrue(app.navigationBars["云居同步"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["iCloud 同步已关闭"].exists)
        XCTAssertTrue(app.switches["home.sync.icloud"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "native-sync-guest"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["登录云乐坊"].tap()
        XCTAssertTrue(app.buttons["login.submit"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["云居同步"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
    }
}

extension NativeNavigationUITests {
    func testWorkshopHidesWebBuildFromGuests() {
        let app = XCUIApplication()
        app.launchEnvironment["YUNLEFUN_UI_DISABLE_ANIMATIONS"] = "1"
        app.launch()

        let workshop = app.tabBars.buttons["工坊"]
        XCTAssertTrue(workshop.waitForExistence(timeout: 12))
        workshop.tap()
        XCTAssertTrue(app.navigationBars["工坊"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["catalog.assistant"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["catalog.webBuild"].firstMatch.exists)
    }
}
