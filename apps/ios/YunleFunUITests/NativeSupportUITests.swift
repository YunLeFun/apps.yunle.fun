import XCTest

@MainActor
final class NativeSupportUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func supportApplication() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["YUNLEFUN_UI_DISABLE_ANIMATIONS"] = "1"
        return app
    }

    func testSocialLinksAndOfficialAccountCopyInAbout() {
        let app = supportApplication()
        app.launch()
        openMe(app)
        let about = app.buttons["me.about"]
        reveal(about, in: app)
        about.tap()
        XCTAssertTrue(app.navigationBars["关于"].waitForExistence(timeout: 5))
        let copy = app.buttons["support.wechat-official.copy"]
        reveal(copy, in: app)
        copy.tap()
        let notice = app.staticTexts["support.notice"]
        reveal(notice, in: app)
        XCTAssertTrue(notice.label.contains("公众号名称已复制"))
        XCTAssertTrue(app.buttons["support.social.github"].exists)
    }

    func testScreenshotPickerCancellationPreservesTheDescription() {
        let app = supportApplication(); app.launch()
        openFeedback(app)
        let field = app.textViews["feedback.description"]
        field.tap(); field.typeText("Keep this screenshot feedback draft")
        app.buttons["feedback.dismiss-keyboard"].tap()
        let add = app.buttons["feedback.screenshot.add"]
        reveal(add, in: app); add.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label == 'Cancel' OR label == '取消'")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10)); cancel.tap()
        XCTAssertTrue(app.navigationBars["提交反馈"].waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Keep this screenshot feedback draft")
        XCTAssertFalse(app.buttons["feedback.screenshot.preview.0"].exists)
    }

    func testSupportHubShowsDestinationsAndHidesAccountReportsForGuests() {
        let app = supportApplication()
        app.launch()
        openSupportHub(app)
        for id in ["support.compose", "support.tickets", "support.tools", "support.board", "feedback.support-website"] {
            XCTAssertTrue(app.buttons[id].exists, id)
        }
        XCTAssertFalse(app.buttons["support.reports"].exists)
        XCTAssertFalse(app.buttons["support.manage"].exists)
        app.buttons["support.tickets"].tap()
        let tickets = app.navigationBars["我的反馈"]
        XCTAssertTrue(tickets.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["登录云乐坊"].exists)
        tickets.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["支持与反馈"].waitForExistence(timeout: 5))
    }

    func testCompleteSupportWebsiteOpensInsideTheApp() {
        let app = supportApplication(); app.launch()
        openSupportHub(app)
        let entry = app.buttons["feedback.support-website"]
        reveal(entry, in: app); entry.tap()
        let website = app.webViews.firstMatch
        XCTAssertTrue(website.waitForExistence(timeout: 15))
        XCTAssertTrue(website.staticTexts["常见问题"].waitForExistence(timeout: 20), "The complete public Support page must render in the App's WebKit view")
        XCTAssertTrue(app.buttons["support.browser.close"].exists)
        capture(app, "support-complete-website-in-app")
        app.buttons["support.browser.close"].tap()
        XCTAssertTrue(app.navigationBars["支持与反馈"].waitForExistence(timeout: 5))
    }

    func testOnlineFeedbackUsesNativeEditorAndPreservesExistingDraft() {
        let app = supportApplication(); app.launch()
        openFeedback(app)
        let field = app.textViews["feedback.description"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("Native online support draft")
        app.buttons["feedback.dismiss-keyboard"].tap()
        XCTAssertTrue(app.buttons["support.center.submit"].exists)
        XCTAssertFalse(app.buttons["feedback.support-center"].exists)
        XCTAssertFalse(app.staticTexts["support.center.receipt"].exists)
        XCTAssertEqual(app.webViews.count, 0)
        let attach = app.switches["feedback.attach"]
        reveal(attach, in: app)
        XCTAssertEqual(attach.value as? String, "0")
        openTools(app)
        app.navigationBars["诊断与支持"].buttons["完成"].tap()
        XCTAssertTrue(app.navigationBars["提交反馈"].waitForExistence(timeout: 5))
        reveal(field, in: app, upward: false)
        XCTAssertEqual(field.value as? String, "Native online support draft")
    }

    private func openTools(_ app: XCUIApplication) {
        let tools = app.buttons["feedback.tools"]
        reveal(tools, in: app); tools.tap()
        XCTAssertTrue(app.navigationBars["诊断与支持"].waitForExistence(timeout: 5))
    }

    func testHelpExplainsRuntimeAndNavigatesToDiscovery() {
        let app = supportApplication(); app.launch()
        openMe(app)
        reveal(app.buttons["me.help"], in: app); app.buttons["me.help"].tap()
        XCTAssertTrue(app.navigationBars["帮助"].waitForExistence(timeout: 5))
        let runtime = app.buttons["help.guide.runtime"]
        reveal(runtime, in: app); runtime.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "在云居的“正在运行”中恢复会话")).firstMatch.exists)
        capture(app, "native-help-runtime")
        let discover = app.buttons["help.guide.games"]
        reveal(discover, in: app, upward: false); discover.tap()
        let discovery = app.buttons["help.guide.discovery"]; reveal(discovery, in: app); discovery.tap()
        XCTAssertTrue(app.tabBars.buttons["寻乐"].isSelected)
        app.tabBars.buttons["我"].tap()
        XCTAssertTrue(app.navigationBars["帮助"].waitForExistence(timeout: 5))
        app.navigationBars["帮助"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.collectionViews["me.root"].waitForExistence(timeout: 5))
    }

    func testHelpAnimatedGuideSearchAndTipsReset() {
        let app = supportApplication(); app.launch()
        openMe(app)
        reveal(app.buttons["me.help"], in: app); app.buttons["me.help"].tap()
        XCTAssertTrue(app.navigationBars["帮助"].waitForExistence(timeout: 5))
        capture(app, "native-help-overview")

        let organizeCard = app.buttons["help.visual.home-organize"]
        XCTAssertTrue(organizeCard.waitForExistence(timeout: 5))
        organizeCard.tap()
        XCTAssertTrue(app.navigationBars["整理云居与文件夹"].waitForExistence(timeout: 5))

        let step0 = app.buttons["help.demo.step.0"]
        let step1 = app.buttons["help.demo.step.1"]
        let step2 = app.buttons["help.demo.step.2"]
        XCTAssertTrue(step0.waitForExistence(timeout: 5))
        XCTAssertTrue(step1.exists)
        XCTAssertTrue(step2.exists)
        step1.tap()
        step2.tap()
        let togglePlay = app.buttons["help.demo.toggle-play"]
        if togglePlay.exists { togglePlay.tap() }
        capture(app, "native-help-animated-guide")

        app.navigationBars["整理云居与文件夹"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["帮助"].waitForExistence(timeout: 5))

        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("通行密钥")
        let loginFAQ = app.buttons["help.faq.login"]
        XCTAssertTrue(loginFAQ.waitForExistence(timeout: 5))

        let cancelSearch = app.buttons.matching(NSPredicate(format: "label == '取消' OR label == 'Cancel'")).firstMatch
        if cancelSearch.exists {
            cancelSearch.tap()
        } else {
            let clearButton = searchField.buttons["清除文本"]
            if clearButton.exists { clearButton.tap() }
        }

        if #available(iOS 17, *) {
            let resetButton = app.buttons["help.tips.reset"]
            reveal(resetButton, in: app)
            resetButton.tap()
            let notice = app.staticTexts["help.tips.reset.notice"]
            XCTAssertTrue(notice.waitForExistence(timeout: 5))
        }

        for id in ["help.documents", "help.privacy", "help.terms"] {
            let button = app.buttons[id]
            reveal(button, in: app)
            XCTAssertTrue(button.exists)
        }
        capture(app, "native-help-bottom")
    }

    func testGuestFeedbackCanDismissKeyboardAndCancelLoginWithoutLosingDraft() {
        let app = supportApplication(); app.launch()
        openFeedback(app)
        let field = app.textViews["feedback.description"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); field.typeText("Native support draft")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let dismiss = app.buttons["feedback.dismiss-keyboard"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5)); XCTAssertTrue(dismiss.isHittable); dismiss.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
        waitForExpectations(timeout: 5)
        openTools(app)
        let copy = app.buttons["support.feedback.copy-content"]
        reveal(copy, in: app); copy.tap()
        reveal(app.staticTexts["support.feedback.notice"], in: app)
        XCTAssertTrue(app.staticTexts["support.feedback.notice"].label.contains("反馈内容已复制"))
        XCTAssertFalse(app.buttons["feedback.confirmation.upload"].exists)
        let login = app.buttons["feedback.login"]
        reveal(login, in: app); login.tap()
        XCTAssertTrue(app.navigationBars["登录并继续"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "上传前仍需重新预览并确认")).firstMatch.exists)
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["提交反馈"].waitForExistence(timeout: 5))
        reveal(field, in: app, upward: false)
        XCTAssertEqual(field.value as? String, "Native support draft")
        capture(app, "native-feedback-guest-draft")
    }

    func testFeedbackEmptyLogsAndMailFallbackAtLargestTextSize() {
        let app = supportApplication()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch(); openFeedback(app)
        openTools(app)
        let copyEmail = app.buttons["support.feedback.copy-email"]
        reveal(copyEmail, in: app); XCTAssertGreaterThanOrEqual(copyEmail.frame.height, 44); copyEmail.tap()
        reveal(app.staticTexts["support.feedback.notice"], in: app)
        XCTAssertTrue(app.staticTexts["support.feedback.notice"].label.contains("邮箱已复制"))
        capture(app, "native-feedback-largest-mail-fallback")
        let clear = app.buttons["feedback.logs.clear"]
        reveal(clear, in: app); XCTAssertTrue(clear.isEnabled); clear.tap()
        XCTAssertTrue(app.buttons["清除日志"].waitForExistence(timeout: 5))
        let cancel = app.buttons["取消"]
        if cancel.exists { cancel.tap() } else {
            // Current iOS adapts this native confirmation to an anchored
            // popover. Dismiss outside its observed bounds, away from actions.
            let dialog = app.sheets["清除当前本地日志？"]
            XCTAssertTrue(dialog.exists)
            XCTAssertGreaterThan(dialog.frame.minX, 10)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: dialog.frame.minX / 2, dy: dialog.frame.midY)).tap()
        }
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["清除日志"])
        waitForExpectations(timeout: 5)
        XCTAssertTrue(clear.isEnabled); clear.tap(); app.buttons["清除日志"].tap()
        let empty = app.staticTexts["feedback.logs.empty"]
        // On a slow runner, launch work (a catalog refresh, a home sync step) can still
        // log right after the clear. Clear again while a new entry re-enabled the button.
        for _ in 0..<3 {
            if empty.waitForExistence(timeout: 3) && !clear.isEnabled { break }
            guard clear.isEnabled else { continue }
            clear.tap()
            XCTAssertTrue(app.buttons["清除日志"].waitForExistence(timeout: 5)); app.buttons["清除日志"].tap()
        }
        reveal(empty, in: app, upward: false)
        XCTAssertTrue(empty.exists)
        XCTAssertFalse(clear.isEnabled)
        XCTAssertFalse(app.buttons["feedback.confirmation.upload"].exists)
        capture(app, "native-feedback-largest-empty-logs")
        let login = app.buttons["feedback.login"]
        reveal(login, in: app); XCTAssertGreaterThanOrEqual(login.frame.height, 44)
        XCTAssertTrue(login.isHittable)
    }

    private func openMe(_ app: XCUIApplication) {
        XCTAssertTrue(app.tabBars.buttons["我"].waitForExistence(timeout: 10))
        app.tabBars.buttons["我"].tap()
        XCTAssertTrue(app.collectionViews["me.root"].waitForExistence(timeout: 5))
    }
    private func openSupportHub(_ app: XCUIApplication) {
        openMe(app)
        let entry = app.buttons["me.feedback"]; reveal(entry, in: app); entry.tap()
        XCTAssertTrue(app.navigationBars["支持与反馈"].waitForExistence(timeout: 5))
    }

    private func openFeedback(_ app: XCUIApplication) {
        openSupportHub(app)
        let compose = app.buttons["support.compose"]
        XCTAssertTrue(compose.waitForExistence(timeout: 5))
        compose.tap()
        XCTAssertTrue(app.navigationBars["提交反馈"].waitForExistence(timeout: 5))
    }
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, upward: Bool = true) {
        for _ in 0..<32 {
            if element.exists && element.isHittable { return }
            if upward { app.swipeUp() } else { app.swipeDown() }
        }
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "support-unreachable-element"; tree.lifetime = .keepAlways; add(tree)
        XCTFail("Could not reach \(element)")
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
