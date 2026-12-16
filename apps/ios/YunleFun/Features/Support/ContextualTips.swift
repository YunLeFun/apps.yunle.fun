import SwiftUI
#if canImport(TipKit)
import TipKit
#endif

enum TipsResetOutcome: Equatable {
    case immediate
    case onNextLaunch
    case unsupported

    var noticeMessage: String {
        switch self {
        case .immediate:
            return "操作提示已重置，回到对应页面后会按使用场景重新显示。"
        case .onNextLaunch:
            return "已记录重置请求，下次重新打开应用时将重新显示操作提示。"
        case .unsupported:
            return ""
        }
    }
}

@MainActor
enum ContextualTipsCoordinator {
    private static var isConfigured = false
    private static var lastHomeAppCount = 0
    private static var lastSwitchableWorkshopCount = 0
    private static let resetOnNextLaunchKey = "yunlefun.tips.resetOnNextLaunch"

    static var isSupported: Bool {
        #if canImport(TipKit)
        if #available(iOS 17, *) { return true }
        #endif
        return false
    }

    private static let cachedShouldConfigure: Bool = {
        let environment = ProcessInfo.processInfo.environment
        if environment["YUNLEFUN_DISABLE_TIPS"] == "1" { return false }
        if environment["XCTestConfigurationFilePath"] != nil {
            return environment["YUNLEFUN_ENABLE_TIPS_FOR_TESTING"] == "1"
        }
        return true
    }()

    static func shouldConfigure() -> Bool {
        cachedShouldConfigure
    }

    static func configureIfNeeded(defaults: UserDefaults = .standard) {
        #if canImport(TipKit)
        guard #available(iOS 17, *), !isConfigured, shouldConfigure() else { return }
        if defaults.bool(forKey: resetOnNextLaunchKey) {
            try? Tips.resetDatastore()
            defaults.removeObject(forKey: resetOnNextLaunchKey)
        }
        do {
            try Tips.configure([
                .displayFrequency(.daily),
                .datastoreLocation(.applicationDefault)
            ])
            isConfigured = true
            applyParameters()
        } catch {
            // Leave unconfigured so app startup never fails if TipKit storage is unavailable.
        }
        #endif
    }

    static func resetAllTips(defaults: UserDefaults = .standard) -> TipsResetOutcome {
        #if canImport(TipKit)
        guard #available(iOS 17, *) else { return .unsupported }
        guard shouldConfigure() else {
            defaults.set(true, forKey: resetOnNextLaunchKey)
            return .onNextLaunch
        }
        do {
            try Tips.resetDatastore()
            defaults.removeObject(forKey: resetOnNextLaunchKey)
            isConfigured = false
            try Tips.configure([
                .displayFrequency(.daily),
                .datastoreLocation(.applicationDefault)
            ])
            isConfigured = true
            applyParameters()
            return .immediate
        } catch {
            defaults.set(true, forKey: resetOnNextLaunchKey)
            return .onNextLaunch
        }
        #else
        return .unsupported
        #endif
    }

    static func updateHomeAppCount(_ count: Int) {
        lastHomeAppCount = count
        #if canImport(TipKit)
        guard #available(iOS 17, *), isConfigured else { return }
        HomeOrganizeTip.hasEnoughApps = count >= 3
        #endif
    }

    static func markHomeEdited() {
        #if canImport(TipKit)
        guard #available(iOS 17, *), isConfigured else { return }
        HomeOrganizeTip().invalidate(reason: .actionPerformed)
        #endif
    }

    static func updateSwitchableWorkshops(_ count: Int) {
        lastSwitchableWorkshopCount = count
        #if canImport(TipKit)
        guard #available(iOS 17, *), isConfigured else { return }
        HomeWorkspaceSwitchTip.hasSwitchableWorkshops = count > 0
        #endif
    }

    static func markWorkspaceSwitched() {
        #if canImport(TipKit)
        guard #available(iOS 17, *), isConfigured else { return }
        HomeWorkspaceSwitchTip().invalidate(reason: .actionPerformed)
        #endif
    }

    static func recordRunningSessionAvailable() {
        #if canImport(TipKit)
        guard #available(iOS 17, *), isConfigured else { return }
        Task { await RuntimeResumeTip.sessionAvailable.donate() }
        #endif
    }

    static func markRunningListOpened() {
        #if canImport(TipKit)
        guard #available(iOS 17, *), isConfigured else { return }
        RuntimeResumeTip().invalidate(reason: .actionPerformed)
        #endif
    }

    private static func applyParameters() {
        #if canImport(TipKit)
        guard #available(iOS 17, *), isConfigured else { return }
        HomeOrganizeTip.hasEnoughApps = lastHomeAppCount >= 3
        HomeWorkspaceSwitchTip.hasSwitchableWorkshops = lastSwitchableWorkshopCount > 0
        #endif
    }
}

#if canImport(TipKit)
@available(iOS 17, *)
struct HomeOrganizeTip: Tip {
    @Parameter
    static var hasEnoughApps: Bool = false

    var title: Text {
        Text("长按整理云居")
    }

    var message: Text? {
        Text("长按空白处可拖拽排序、移入常用栏，或把应用叠放成文件夹。")
    }

    var image: Image? {
        Image(systemName: "square.grid.2x2")
    }

    var rules: [Rule] {
        #Rule(Self.$hasEnoughApps) { $0 == true }
    }
}

@available(iOS 17, *)
struct HomeWorkspaceSwitchTip: Tip {
    @Parameter
    static var hasSwitchableWorkshops: Bool = false

    var title: Text {
        Text("点按顶部切换个人工坊")
    }

    var message: Text? {
        Text("轻点「我的云居」可快速切换到你加入的工坊，不会影响个人云居布局。")
    }

    var image: Image? {
        Image(systemName: "person.2.crop.square.stack")
    }

    var rules: [Rule] {
        #Rule(Self.$hasSwitchableWorkshops) { $0 == true }
    }
}

@available(iOS 17, *)
struct RuntimeResumeTip: Tip {
    static let sessionAvailable = Event(id: "yunlefun.runtime.session.available")

    var title: Text {
        Text("收起的应用都在这里")
    }

    var message: Text? {
        Text("点按「正在运行」可恢复上次会话，或在列表中左滑结束。")
    }

    var image: Image? {
        Image(systemName: "square.stack")
    }

    var rules: [Rule] {
        #Rule(Self.sessionAvailable) { $0.donations.count >= 1 }
    }
}
#endif

struct HomeContextualTipsView: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { true }

    #if canImport(TipKit)
    @available(iOS 17, *)
    private struct TipsContent: View {
        let runtimeResumeTip = RuntimeResumeTip()
        let homeOrganizeTip = HomeOrganizeTip()
        let homeWorkspaceSwitchTip = HomeWorkspaceSwitchTip()

        var body: some View {
            TipView(runtimeResumeTip)
                .tipBackground(Color(uiColor: .secondarySystemGroupedBackground))
            TipView(homeOrganizeTip)
                .tipBackground(Color(uiColor: .secondarySystemGroupedBackground))
            TipView(homeWorkspaceSwitchTip)
                .tipBackground(Color(uiColor: .secondarySystemGroupedBackground))
        }
    }
    #endif

    var body: some View {
        #if canImport(TipKit)
        if #available(iOS 17, *), ContextualTipsCoordinator.shouldConfigure() {
            TipsContent()
        }
        #endif
    }
}
