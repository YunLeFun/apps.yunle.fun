import XCTest

@MainActor
final class NativeNavigationUITests: XCTestCase {
    private func navigationApplication() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["YUNLEFUN_UI_DISABLE_ANIMATIONS"] = "1"
        return app
    }
    func testResponsiveLaunchSamples() throws {
        guard ProcessInfo.processInfo.environment["YLF_BENCHMARK_METRICS"] == "1" else {
            throw XCTSkip("Enable launch measurements on an isolated test installation")
        }
        let app = XCUIApplication()
        let options = XCTMeasureOptions()
        options.iterationCount = 10
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) {
            app.launch()
            app.terminate()
        }
    }

    func testSearchRouteAndOfflineSettings() throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("Requires URL launching") }
        let app = navigationApplication()
        app.launch()
        app.open(try XCTUnwrap(URL(string: "yunlefun://search")))
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("设置")
        let settings = app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
    }

    func testGuestCanCancelSystemLoginAndRetry() throws {
        guard ProcessInfo.processInfo.environment["YLF_ISOLATED_BROWSER"] == "1" else {
            throw XCTSkip("Requires an isolated guest install with a fresh system consent prompt")
        }
        continueAfterFailure = false
        let app = navigationApplication()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.launch()
        let me = app.buttons["我"].firstMatch
        XCTAssertTrue(me.waitForExistence(timeout: 15))
        me.tap()
        let login = app.buttons["me.login"]
        XCTAssertTrue(login.waitForExistence(timeout: 10))
        login.tap()
        let submit = app.buttons["login.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 10))
        for _ in 0..<2 {
            submit.tap()
            let cancel = system.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 12))
            cancel.tap()
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: submit)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
        }
        app.buttons["取消"].tap()
        XCTAssertTrue(login.waitForExistence(timeout: 10))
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
        XCTAssertTrue(app.buttons["我"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["我"].firstMatch.tap()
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

    func testVoiceOverScannerActions() throws {
        guard #available(iOS 27, *), ProcessInfo.processInfo.environment["YLF_SCANNER_VOICEOVER"] == "1" else {
            throw XCTSkip("Requires an idle iOS 27 simulator opted in to VoiceOver validation")
        }
        let app = navigationApplication()
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["home.options"].waitForExistence(timeout: 10))
        app.buttons["home.options"].tap()
        app.buttons["home.scan"].tap()
        XCTAssertTrue(app.buttons["scanner.photos"].waitForExistence(timeout: 5))
        let service = XCUIDevice.shared.voiceOverService
        let original = service.isEnabled
        defer {
            if !original && service.isEnabled {
                do { try service.disable() } catch { XCTFail("Failed to restore VoiceOver") }
            }
            XCTAssertEqual(service.isEnabled, original)
        }
        if !original { try service.enable() }
        func heardButton(_ label: String, in speech: [String]) -> Bool {
            speech.contains { $0.contains(label) && $0.contains("按钮") }
        }
        var speech = [try service.currentSpeech().utterance]
        for _ in 0..<14 {
            if heardButton("手动输入", in: speech) && heardButton("从相册选择", in: speech) { break }
            speech.append(try service.moveForward().utterance)
        }
        let record = XCTAttachment(string: speech.joined(separator: "\n"))
        record.name = "scanner-voiceover"; record.lifetime = .keepAlways; add(record)
        XCTAssertTrue(heardButton("手动输入", in: speech))
        XCTAssertTrue(heardButton("从相册选择", in: speech))
    }

    func testScannerPhotoLongPressOffersExplicitRecognition() {
        continueAfterFailure = false
        let app = navigationApplication()
        app.launch()
        XCTAssertTrue(app.buttons["home.options"].waitForExistence(timeout: 12))
        app.buttons["home.options"].tap()
        app.buttons["home.friends"].tap()
        XCTAssertTrue(app.buttons["friends.scan"].waitForExistence(timeout: 5))
        app.buttons["friends.scan"].tap()
        let photos = app.buttons["scanner.photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 5))
        photos.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["识别剪贴板图片"].firstMatch.waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "scanner-context-menu"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testFriendLookupAndScannerReturn() {
        continueAfterFailure = false
        let app = navigationApplication()
        app.launch()
        XCTAssertTrue(app.buttons["home.options"].waitForExistence(timeout: 12))
        app.buttons["home.options"].tap()
        app.buttons["home.friends"].tap()
        XCTAssertTrue(app.navigationBars["添加好友"].waitForExistence(timeout: 5))
        app.buttons["friends.scan"].tap()
        XCTAssertTrue(app.navigationBars["扫码添加好友"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["scanner.photos"].isHittable)
        app.buttons["scanner.manual"].tap()
        let field = app.textFields["friends.input"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("cloud-user")
        XCTAssertTrue(app.buttons["friends.lookup"].waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "friend-lookup"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testHomeShortcuts() {
        continueAfterFailure = false
        let app = navigationApplication()
        app.launch()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        let home = XCTAttachment(screenshot: app.screenshot())
        home.name = "home-search"; home.lifetime = .keepAlways; add(home)
        app.buttons["home.options"].tap()
        XCTAssertTrue(app.buttons["home.join"].waitForExistence(timeout: 5))
        let menu = XCTAttachment(screenshot: app.screenshot())
        menu.name = "home-menu"; menu.lifetime = .keepAlways; add(menu)
        app.buttons["home.join"].tap()
        XCTAssertTrue(app.navigationBars["加入房间"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        search.tap()
        search.typeText("扫码")
        app.buttons["home.search.scan"].tap()
        XCTAssertTrue(app.buttons["scanner.photos"].waitForExistence(timeout: 5))
        let scanner = XCTAttachment(screenshot: app.screenshot())
        scanner.name = "home-scan"; scanner.lifetime = .keepAlways; add(scanner)
        verifyManualEntry(in: app)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 10) {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable, "Could not reach \(element)")
    }

    func testScannerManualInput() {
        continueAfterFailure = false
        let app = navigationApplication()
        app.launch()
        XCTAssertTrue(app.buttons["home.options"].waitForExistence(timeout: 12))
        app.buttons["home.options"].tap()
        app.buttons["home.scan"].tap()
        XCTAssertTrue(app.buttons["scanner.manual"].waitForExistence(timeout: 5))
        verifyManualEntry(in: app)
    }

    private func verifyManualEntry(in app: XCUIApplication) {
        app.buttons["scanner.manual"].tap()
        let field = app.textFields["scanner.entry"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["scanner.submit"].isEnabled)
        field.typeText("123")
        app.buttons["scanner.cancel"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        app.buttons["scanner.manual"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["scanner.submit"].isEnabled)
        field.typeText("yunlefun://feature/settings")
        app.buttons["scanner.submit"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
    }

    func testGuestCanUseHomeOptionsAtLargestTextSize() {
        continueAfterFailure = false
        let app = navigationApplication()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["云居"].waitForExistence(timeout: 10))
        let addApplication = app.buttons["home.add"], options = app.buttons["home.options"]
        XCTAssertFalse(addApplication.exists); XCTAssertTrue(options.isHittable)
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
        XCTAssertTrue(addApplication.waitForExistence(timeout: 5))
        addApplication.tap()
        XCTAssertTrue(app.tabBars.buttons["工坊"].isSelected)
    }

    func testGuestCanReadEmptyHomeBackupsAndReturn() {
        continueAfterFailure = false
        let app = navigationApplication(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["云居"].waitForExistence(timeout: 10))
        let installed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "打开")).allElementsBoundByIndex.map(\.label)
        app.buttons["我"].firstMatch.tap(); app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        let backups = app.buttons["云居备份"]
        reveal(backups, in: app)
        backups.tap()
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
        app.buttons["我"].firstMatch.tap(); app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        let legacyImport = app.buttons["旧版数据导入"]
        reveal(legacyImport, in: app)
        legacyImport.tap()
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
        let me = app.buttons["我"].firstMatch
        XCTAssertTrue(me.waitForExistence(timeout: 10))
        me.tap()
        XCTAssertTrue(app.collectionViews["me.root"].waitForExistence(timeout: 5))
        let login = app.buttons["me.login"]
        XCTAssertTrue(login.waitForExistence(timeout: 5))
        XCTAssertTrue(login.label.contains("继续你的云乐生活"))
        for title in ["钱包", "云乐坊会员", "我的应用", "个人工坊", "我的举报"] {
            XCTAssertFalse(app.buttons[title].exists, "Guest Me should hide \(title)")
        }
        let settings = app.navigationBars["我的"].buttons["设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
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
