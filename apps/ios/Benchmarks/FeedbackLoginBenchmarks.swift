import Foundation
import UIKit
import XCTest

/// Explicit simulator journeys against the real Benchmark app and auth service.
/// The runner never handles a password. Managed sign-in uses the system browser.
@MainActor
final class FeedbackLoginBenchmarks: XCTestCase {
    private let draft = "Feedback continuation 🧩\nSteps: open feedback, then sign in.\nExpected: preserve every line.\nActual: return to a fresh feedback page."
    private let username = "ylf_prod_zero"
    private var passwordSavePromptAtLaunch = false
    private var passwordSavePromptObserved = false
    private var passwordSavePromptDeclined = false

    func testSecurePasswordCanaryWithoutSubmittingAuthentication() throws {
        try requireOptIn("YLF_FEEDBACK_LOGIN_CANARY")
        let app = try launchFreshGuest()
        var phase = "prepare feedback login"
        do {
            try prepareFeedbackLogin(app)
            let submit = app.buttons["login.submit"]
            try require(submit.waitForExistence(timeout: 5) && submit.isEnabled, "OIDC submit button must be ready")
            capture(app, name: "feedback-canary-login-sheet")
            // Do not tap login.submit; verify cancellation retains the guest draft.
            phase = "cancel and verify guest draft"
            try cancelLogin(app)
            try verifyDraft(app, expectedRange: "15 分钟")
            try returnToMe(app)
            try revealMeIdentity(app)
            try require(app.buttons["me.login"].exists, "Canary cancellation must remain a guest")
            capture(app, name: "feedback-canary-cancelled")
            report(["canaryOnly": true, "authenticationSubmitted": false,
                    "credentialFileRead": false, "guestDraftRetained": true,
                    "inputChannel": "oidc-sheet",
                    "inputChannelAudit": "Verified native OIDC continuation sheet cancellation"])
        } catch {
            let detail = (error as? JourneyFailure)?.message ?? "Unclassified validation failure; details omitted"
            var failure = "Canary failed during \(phase): \(detail)"
            // This method has only used a public non-secret canary. Preserve the
            // actual failing modal/AX hierarchy before attempting cancellation.
            capture(app, name: "feedback-canary-failure", allowCanarySecureTree: true)
            if app.navigationBars["登录并继续"].exists {
                do { try cancelLogin(app) }
                catch { failure += "; native login cancellation was not verified" }
            }
            report(["canaryOnly": true, "authenticationSubmitted": false,
                    "credentialFileRead": false, "failure": failure])
            throw JourneyFailure(message: failure)
        }
    }

    func testManagedGuestLoginResumesFreshFeedbackOnlyOnce() throws {
        try requireOptIn("YLF_FEEDBACK_LOGIN_UI")
        guard ProcessInfo.processInfo.environment["YLF_FEEDBACK_LOGIN_CANARY_AUDITED"] == "oidc-sheet-v1" else {
            throw XCTSkip("Audit the guest cancellation run before supervised OIDC sign-in")
        }
        let app = try launchFreshGuest()
        var phase = "prepare guest feedback"
        var failure: String?
        var submitted = false
        var resumed = false
        var removed = false
        do {
            try prepareFeedbackLogin(app)
            // The operator completes OIDC for the fixed synthetic identity in the system UI.
            // No browser hierarchy, clipboard, password or authorization code belongs in this test.
            let submit = app.buttons["login.submit"]
            try reveal(submit, in: app)
            try require(submit.isEnabled, "The real login submit action must be enabled")
            phase = "submit real LoginView"
            submitted = true
            submit.tap()
            // The old feedback was scoped to the guest NavigationStack. Seeing
            // the exact text plus a fresh range after the actual sheet is gone
            // exercises root.onDismiss; no model dismissal is invoked here.
            try disappeared(app.navigationBars["登录并继续"], timeout: 100,
                            message: "The actual login sheet did not disappear after submission")
            phase = "observe fresh feedback destination"
            try require(app.navigationBars["反馈与建议"].waitForExistence(timeout: 10),
                        "Successful login must return to a feedback destination")
            try dismissObservedPasswordSavePrompt(app)
            try verifyDraft(app, expectedRange: "15 分钟")
            try require(!app.buttons["feedback.confirmation.upload"].exists && !app.alerts["日志已上传"].exists,
                        "Continuation must not restore upload consent or show an upload success alert")
            resumed = true
            capture(app, name: "feedback-real-login-resumed")
            phase = "consume continuation only once"
            try returnToMe(app)
            try revealMeIdentity(app)
            try require(activeIdentity(in: app).exists && !app.buttons["me.login"].exists,
                        "The published account must be the approved synthetic identity")
            try openFeedback(app)
            let editor = app.textViews["feedback.description"]
            try reveal(editor, in: app, upward: false)
            try require((editor.value as? String) == "", "Back then a new feedback entry must have an empty draft")
            try openTools(app)
            try verifyRange("15 分钟", in: app)
            capture(app, name: "feedback-real-login-new-entry-empty")
        } catch let error as JourneyFailure {
            failure = "\(phase): \(error.message)"
        } catch {
            // Never interpolate decoder errors, credential values or auth responses.
            failure = "\(phase): validation failed; sensitive details omitted"
        }

        if submitted {
            do {
                removed = try removeOwnedAccount(app)
                if !removed {
                    failure = (failure.map { $0 + "; " } ?? "") + "Native account cleanup was not verified: no owned published account was removed"
                }
            }
            catch { failure = (failure.map { $0 + "; " } ?? "") + "Native account cleanup was not verified" }
        } else if app.navigationBars["登录并继续"].exists {
            // Input/preflight failures must not leave a credential form open.
            do { try cancelLogin(app) }
            catch { failure = (failure.map { $0 + "; " } ?? "") + "Login cancellation was not verified" }
        }
        report(["canaryOnly": false, "credentialInputConsumed": false,
                "authorizationRequested": submitted, "freshFeedbackResumed": resumed,
                "nativeAccountRemoved": removed,
                "remoteSignOutEvidence": removed
                    ? "Native removal requested revocation; no failure notice during the auth timeout window. No independent HTTP acknowledgement observed."
                    : "Not verified; inspect the cleanup and failure stage",
                "uploadEvidence": "No upload/consent action tapped; this UI journey does not intercept all HTTP",
                "failure": failure ?? "none"])
        if let failure { XCTFail(failure) }
    }

    private func requireOptIn(_ flag: String) throws {
        guard ProcessInfo.processInfo.environment[flag] == "1" else {
            throw XCTSkip("Requires explicit opt-in for the isolated feedback login journey")
        }
        #if !targetEnvironment(simulator)
        throw XCTSkip("Feedback login validation is restricted to an owned iOS simulator")
        #else
        let environment = ProcessInfo.processInfo.environment
        try require(environment["YLF_BENCHMARK_TARGET"] != "legacy", "This journey only targets the native Benchmark app")
        guard let owned = environment["YLF_OWNED_BENCHMARK_SIMULATOR_UDID"], !owned.isEmpty,
              owned == environment["SIMULATOR_UDID"], environment["YLF_FEEDBACK_LOGIN_FRESH_GUEST_FIXTURE"] == "1" else {
            throw JourneyFailure(message: "Requires this newly created simulator's explicit owned fresh-guest fixture declaration")
        }
        try require(UIDevice.current.userInterfaceIdiom == .phone, "This bounded journey currently covers an iPhone simulator")
        continueAfterFailure = true // Throw controlled failures so post-submit cleanup still runs.
        executionTimeAllowance = 240
        #endif
    }

    private func launchFreshGuest() throws -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "fun.yunle.apps.benchmark-dev")
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        try dismissObservedPasswordSavePrompt(app)
        passwordSavePromptAtLaunch = passwordSavePromptObserved
        passwordSavePromptObserved = false
        passwordSavePromptDeclined = false
        try require(app.buttons["去工坊看看"].waitForExistence(timeout: 15), "Requires a fresh empty home")
        try require(!app.buttons["home.running"].exists && !app.webViews.firstMatch.exists
                    && app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "打开")).count == 0,
                    "The owned fixture must contain no installed or running application")
        let me = app.tabBars.buttons["我"]
        try require(me.waitForExistence(timeout: 10), "Requires the native iPhone tab bar")
        me.tap()
        try require(app.collectionViews["me.root"].waitForExistence(timeout: 5), "The Me destination must appear")
        try require(app.buttons["me.login"].waitForExistence(timeout: 10), "Never run against an existing signed-in account")
        try disappeared(app.progressIndicators["正在检查登录状态"], timeout: 15, message: "Initial restore has not completed")
        return app
    }

    private func openFeedback(_ app: XCUIApplication) throws {
        let entry = app.buttons["me.feedback"]
        try reveal(entry, in: app)
        entry.tap()
        try require(app.navigationBars["反馈与建议"].waitForExistence(timeout: 5), "The native feedback destination must appear")
    }

    private func prepareFeedbackLogin(_ app: XCUIApplication) throws {
        try openFeedback(app)
        let editor = app.textViews["feedback.description"]
        try reveal(editor, in: app, upward: false)
        editor.tap(); editor.typeText(draft)
        if app.keyboards.firstMatch.exists {
            let hide = app.buttons["feedback.dismiss-keyboard"]
            try require(hide.waitForExistence(timeout: 5) && hide.isHittable, "Expected feedback keyboard toolbar")
            hide.tap()
            try disappeared(app.keyboards.firstMatch, timeout: 5, message: "Keyboard did not dismiss")
        }
        try require((editor.value as? String) == draft, "The real TextEditor must retain the exact multiline emoji fixture")
        try openTools(app)
        let range = rangePicker(in: app)
        try reveal(range, in: app); range.tap()
        let day = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "24 小时")).firstMatch
        try require(day.waitForExistence(timeout: 5) && day.isHittable, "The native range picker must offer 24 hours")
        day.tap()
        try verifyRange("24 小时", in: app)
        capture(app, name: "feedback-guest-range-before-login")
        let login = app.buttons["feedback.login"]
        try reveal(login, in: app); login.tap()
        try require(app.navigationBars["登录并继续"].waitForExistence(timeout: 5), "The real root login sheet must appear")
        try require(app.staticTexts["login.continuation-context"].exists, "The sheet must explain feedback continuation")
        try require(app.buttons["login.submit"].waitForExistence(timeout: 5), "The OIDC sign-in button must be ready")
    }

    private func cancelLogin(_ app: XCUIApplication) throws {
        let cancel = app.navigationBars["登录并继续"].buttons["取消"]
        try require(cancel.exists && cancel.isHittable, "The native login cancellation action must be available")
        cancel.tap()
        try disappeared(app.navigationBars["登录并继续"], timeout: 10, message: "Login cancellation must dismiss its actual sheet")
        try require(app.navigationBars["反馈与建议"].waitForExistence(timeout: 5), "Cancellation must return to the guest feedback")
        try dismissObservedPasswordSavePrompt(app)
    }

    private func verifyDraft(_ app: XCUIApplication, expectedRange: String) throws {
        try dismissObservedPasswordSavePrompt(app)
        let editor = app.textViews["feedback.description"]
        try reveal(editor, in: app, upward: false)
        try require((editor.value as? String) == draft, "Feedback must contain the exact original multiline emoji text")
        try openTools(app)
        try verifyRange(expectedRange, in: app)
        app.navigationBars["诊断与支持"].buttons["完成"].tap()
    }

    private func openTools(_ app: XCUIApplication) throws {
        let tools = app.buttons["feedback.tools"]
        try reveal(tools, in: app); tools.tap()
        try require(app.navigationBars["诊断与支持"].waitForExistence(timeout: 5), "Expected diagnostic tools")
    }

    private func rangePicker(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "feedback.range").firstMatch
    }

    private func verifyRange(_ expected: String, in app: XCUIApplication) throws {
        let range = rangePicker(in: app)
        try reveal(range, in: app)
        try require((range.value as? String) == expected || range.label.contains(expected)
                    || range.descendants(matching: .any).matching(NSPredicate(format: "label == %@", expected)).firstMatch.exists,
                    "The feedback range must match the expected native picker selection")
    }

    private func returnToMe(_ app: XCUIApplication) throws {
        if app.navigationBars["反馈与建议"].exists {
            let back = app.navigationBars["反馈与建议"].buttons["我的"]
            try require(back.exists && back.isHittable, "The resumed feedback must have Me as its Back destination")
            back.tap()
        }
        try require(app.collectionViews["me.root"].waitForExistence(timeout: 10), "Back must reveal the actual Me root")
    }

    private func activeIdentity(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "@" + username)).firstMatch
    }

    private func dismissObservedPasswordSavePrompt(_ app: XCUIApplication) throws {
        // The first canary recording shows this exact system card after Cancel.
        // It intercepts every scroll while leaving the feedback navigation bar
        // visible. Never save synthetic or real credentials into Passwords.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let title = NSPredicate(format: "label == %@ OR label == %@", "保存密码？", "Save Password?")
        for surface in [app, springboard] {
            let prompt = surface.descendants(matching: .any).matching(title).firstMatch
            if prompt.waitForExistence(timeout: 1) {
                passwordSavePromptObserved = true
                let later = surface.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "以后", "Not Now")).firstMatch
                try require(later.exists && later.isHittable, "The observed password-save card must offer Not Now")
                later.tap()
                try disappeared(prompt, timeout: 5, message: "The password-save card must actually disappear")
                passwordSavePromptDeclined = true
                return
            }
        }
    }

    private func revealMeIdentity(_ app: XCUIApplication) throws {
        for _ in 0..<24 {
            if app.buttons["me.login"].isHittable || activeIdentity(in: app).isHittable { return }
            app.swipeDown()
        }
        throw JourneyFailure(message: "The expected guest or approved identity could not be reached")
    }

    private func removeOwnedAccount(_ app: XCUIApplication) throws -> Bool {
        if app.navigationBars["登录并继续"].exists {
            // A committed account can outlive an unsuccessful UI continuation;
            // do not require the old guest destination during cleanup.
            let cancel = app.navigationBars["登录并继续"].buttons["取消"]
            try require(cancel.exists && cancel.isHittable, "Cleanup needs the native login cancellation action")
            cancel.tap()
            try disappeared(app.navigationBars["登录并继续"], timeout: 10, message: "Cleanup could not dismiss the login sheet")
            try dismissObservedPasswordSavePrompt(app)
        }
        try returnToMe(app)
        try revealMeIdentity(app)
        if app.buttons["me.login"].exists { return false } // No published account; do not invent a remote sign-out result.
        try require(activeIdentity(in: app).exists, "Refuse to remove an account other than the approved synthetic identity")
        let management = app.buttons["账号管理"]
        try reveal(management, in: app); management.tap()
        try require(app.navigationBars["账号管理"].waitForExistence(timeout: 5), "The real account management page must appear")
        try require(activeIdentity(in: app).exists, "The owned identity must still be present before removal")
        let logout = app.buttons["退出当前账号"]
        try reveal(logout, in: app); logout.tap()
        let confirm = app.buttons["退出并移除"]
        try require(confirm.waitForExistence(timeout: 5) && confirm.isHittable, "Native removal requires its explicit confirmation")
        confirm.tap()
        try require(app.collectionViews["me.root"].waitForExistence(timeout: 10)
                    && app.buttons["me.login"].waitForExistence(timeout: 5), "Local identity reset must return to guest Me")
        // Me.id resets before AccountStore.remove finishes its remote request.
        // Observe the existing 30s auth resource timeout plus delivery margin;
        // absence of notice is reported separately from an HTTP acknowledgement.
        let failureNotice = app.staticTexts["已在此设备退出，暂时未能同步退出状态。"]
        let failure = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: failureNotice)
        failure.isInverted = true
        try require(XCTWaiter.wait(for: [failure], timeout: 35) == .completed,
                    "Native removal reported that remote sign-out did not finish")
        try require(app.buttons["me.login"].exists, "The fixture must remain signed out")
        capture(app, name: "feedback-real-login-account-removed")
        return true
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, upward: Bool = true) throws {
        for _ in 0..<24 {
            if element.exists && element.isHittable { return }
            if upward { app.swipeUp() } else { app.swipeDown() }
        }
        throw JourneyFailure(message: "A required native control could not be reached by scrolling")
    }

    private func disappeared(_ element: XCUIElement, timeout: TimeInterval, message: String) throws {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        try require(XCTWaiter.wait(for: [gone], timeout: timeout) == .completed, message)
    }

    private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw JourneyFailure(message: message) }
    }

    private func capture(_ app: XCUIApplication, name: String, includeTree: Bool = true, allowCanarySecureTree: Bool = false) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
        if includeTree, allowCanarySecureTree || !app.secureTextFields["login.password"].exists {
            let hierarchy = app.debugDescription + (allowCanarySecureTree
                ? "\nSYSTEM SURFACE:\n" + XCUIApplication(bundleIdentifier: "com.apple.springboard").debugDescription : "")
            let tree = XCTAttachment(string: hierarchy)
            tree.name = name + "-tree"; tree.lifetime = .keepAlways; add(tree)
        }
    }

    private func report(_ values: [String: Any]) {
        var observation = values
        observation["passwordSavePromptAtLaunch"] = passwordSavePromptAtLaunch
        observation["passwordSavePromptObservedAfterInput"] = passwordSavePromptObserved
        observation["passwordSavePromptDeclinedAfterInput"] = passwordSavePromptDeclined
        guard let data = try? JSONSerialization.data(withJSONObject: observation, options: [.prettyPrinted, .sortedKeys]) else { return }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "feedback-login-ui-scope"; attachment.lifetime = .keepAlways; add(attachment)
    }

    private struct JourneyFailure: Error { let message: String }
}
