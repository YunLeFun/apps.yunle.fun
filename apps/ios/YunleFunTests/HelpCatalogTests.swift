import SwiftUI
import UIKit
import XCTest
@testable import YunleFun

@MainActor
final class HelpCatalogTests: XCTestCase {
    func testVisualGuidesCoverAllDemosWithThreeNonEmptySteps() {
        let guides = HelpCatalog.visualGuides
        XCTAssertEqual(guides.count, HelpDemoKind.allCases.count)
        XCTAssertEqual(Set(guides.map(\.id)).count, guides.count)

        for demo in HelpDemoKind.allCases {
            let guide = HelpCatalog.visualGuide(for: demo)
            XCTAssertEqual(guide.demo, demo)
            XCTAssertFalse(guide.title.isEmpty)
            XCTAssertFalse(guide.subtitle.isEmpty)
            XCTAssertEqual(guide.steps.count, 3)
            for (offset, step) in guide.steps.enumerated() {
                XCTAssertEqual(step.index, offset)
                XCTAssertFalse(step.title.isEmpty)
                XCTAssertFalse(step.detail.isEmpty)
            }
        }
    }

    func testGuideTopicsPreserveRequiredAccessibilityIdentifiersAndRuntimeContract() {
        let topics = HelpCatalog.guideTopics
        let ids = Set(topics.map(\.accessibilityID))
        XCTAssertTrue(ids.contains("help.guide.discover"))
        XCTAssertTrue(ids.contains("help.guide.games"))
        XCTAssertTrue(ids.contains("help.guide.install"))
        XCTAssertTrue(ids.contains("help.guide.runtime"))
        XCTAssertTrue(ids.contains("help.guide.settings"))

        let runtime = topics.first { $0.id == "runtime" }
        XCTAssertNotNil(runtime)
        XCTAssertTrue(runtime?.body.contains("在云居的“正在运行”中恢复会话") == true)
        XCTAssertEqual(runtime?.demo, .runtimeLifecycle)

        let games = topics.first { $0.id == "games" }
        XCTAssertEqual(games?.action?.accessibilityID, "help.guide.discovery")
    }

    func testFAQsPreserveVoiceOverContractAndUpdatedCopy() {
        let faqs = Dictionary(uniqueKeysWithValues: HelpCatalog.faqs.map { ($0.id, $0) })

        XCTAssertEqual(faqs["what"]?.question, "云乐坊是什么？")
        XCTAssertEqual(faqs["what"]?.answer, "云乐坊汇集各类云应用和实用工具。你可以在工坊发现应用，在云居保存入口，打开后直接使用。")

        let loginAnswer = faqs["login"]?.answer ?? ""
        XCTAssertTrue(loginAnswer.contains("通行密钥"))
        XCTAssertTrue(loginAnswer.contains("微信"))

        let appearanceAnswer = faqs["appearance"]?.answer ?? ""
        XCTAssertTrue(appearanceAnswer.contains("显示模式"))
        XCTAssertTrue(appearanceAnswer.contains("夜空图标"))

        let feedbackAnswer = faqs["feedback"]?.answer ?? ""
        XCTAssertTrue(feedbackAnswer.contains("私密"))
        XCTAssertTrue(feedbackAnswer.contains("截屏"))
    }

    func testFilterMatchesChineseKeywordsTrimmedQueriesAndEmptyMisses() {
        let passkeyResult = HelpCatalog.filter(query: "  通行密钥 ")
        XCTAssertTrue(passkeyResult.faqs.contains { $0.id == "login" })

        let folderResult = HelpCatalog.filter(query: "文件夹")
        XCTAssertTrue(folderResult.visualGuides.contains { $0.demo == .homeOrganize })
        XCTAssertTrue(folderResult.guideTopics.contains { $0.id == "organize" })

        let nightIconResult = HelpCatalog.filter(query: "夜空图标")
        XCTAssertTrue(nightIconResult.guideTopics.contains { $0.id == "settings" })
        XCTAssertTrue(nightIconResult.faqs.contains { $0.id == "appearance" })

        let workshopResult = HelpCatalog.filter(query: "工坊")
        XCTAssertFalse(workshopResult.isEmpty)

        let unmatched = HelpCatalog.filter(query: "不存在的帮助关键词XYZ123")
        XCTAssertTrue(unmatched.isEmpty)
    }

    func testHelpGuideDetailAndDemoStageRenderWithoutEnvironmentObjects() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for guide in HelpCatalog.visualGuides {
            for size in [DynamicTypeSize.large, DynamicTypeSize.accessibility5] {
                let root = NavigationStack {
                    HelpGuideDetailView(initialGuide: guide, navigateTab: { _ in })
                }
                .environment(\.dynamicTypeSize, size)

                let controller = UIHostingController(rootView: root)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
                window.rootViewController = controller
                window.makeKeyAndVisible()
                controller.view.layoutIfNeeded()
                XCTAssertGreaterThan(controller.view.bounds.height, 0)
                window.isHidden = true
            }
        }
    }

    func testContextualTipsStayDisabledDuringDefaultUnitTests() {
        XCTAssertFalse(ContextualTipsCoordinator.shouldConfigure())
        XCTAssertFalse(TipsResetOutcome.immediate.noticeMessage.isEmpty)
        XCTAssertFalse(TipsResetOutcome.onNextLaunch.noticeMessage.isEmpty)
    }

    func testHelpIconsDocumentsAndFAQActionsAreValid() {
        for guide in HelpCatalog.visualGuides {
            XCTAssertNotNil(UIImage(systemName: guide.systemImage), "Missing SF Symbol: \(guide.systemImage)")
            if let action = guide.action {
                XCTAssertNotNil(UIImage(systemName: action.systemImage), "Missing SF Symbol: \(action.systemImage)")
            }
        }
        for topic in HelpCatalog.guideTopics {
            XCTAssertNotNil(UIImage(systemName: topic.systemImage), "Missing SF Symbol: \(topic.systemImage)")
            if let action = topic.action {
                XCTAssertNotNil(UIImage(systemName: action.systemImage), "Missing SF Symbol: \(action.systemImage)")
            }
        }
        for faq in HelpCatalog.faqs {
            XCTAssertNotNil(UIImage(systemName: faq.systemImage), "Missing SF Symbol: \(faq.systemImage)")
            if let action = faq.action {
                XCTAssertNotNil(UIImage(systemName: action.systemImage), "Missing SF Symbol: \(action.systemImage)")
            }
        }

        let faqs = Dictionary(uniqueKeysWithValues: HelpCatalog.faqs.map { ($0.id, $0) })
        XCTAssertNil(faqs["what"]?.action)
        XCTAssertEqual(faqs["appearance"]?.action?.accessibilityID, "help.faq.action.settings")
        XCTAssertEqual(faqs["feedback"]?.action?.accessibilityID, "help.faq.action.feedback")

        let documents = HelpCatalog.documents
        XCTAssertEqual(documents.map(\.id), ["documents", "privacy", "terms"])
        for doc in documents {
            XCTAssertFalse(doc.title.isEmpty)
            XCTAssertFalse(doc.subtitle.isEmpty)
            XCTAssertNotNil(UIImage(systemName: doc.systemImage), "Missing SF Symbol: \(doc.systemImage)")
        }
    }

    func testHelpViewRendersAcrossColorSchemesAndDynamicTypeSizes() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let logDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: logDirectory) }
        let logs = DiagnosticLogStore(directory: logDirectory)
        let authService = YunleAuthService()
        let accounts = AccountStore(session: AccountSession(api: authService, vault: BillingMemoryVault()))

        for scheme in [ColorScheme.light, .dark] {
            for size in [DynamicTypeSize.large, DynamicTypeSize.accessibility5] {
                let root = NavigationStack {
                    HelpView(logs: logs, accounts: accounts, navigateTab: { _ in })
                }
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, size)

                let controller = UIHostingController(rootView: root)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
                window.rootViewController = controller
                window.makeKeyAndVisible()
                controller.view.layoutIfNeeded()
                XCTAssertGreaterThan(controller.view.bounds.height, 0)
                window.isHidden = true
            }
        }
    }

    func testReportsFAQCanBeFoundByKeywordAndHasValidSymbol() throws {
        let results = HelpCatalog.filter(query: "举报").faqs
        XCTAssertTrue(results.contains { $0.id == "reports" })
        let reports = try XCTUnwrap(results.first { $0.id == "reports" })
        XCTAssertNotNil(UIImage(systemName: reports.systemImage))
    }
}
