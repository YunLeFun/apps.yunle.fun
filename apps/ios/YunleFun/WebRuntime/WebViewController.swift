import AuthenticationServices
import SafariServices
import SwiftUI
import UIKit
import WebKit

/// 打开网页时随附的应用元信息（用于详情面板展示）
struct WebAppInfo {
    var id: String = ""
    /// URL slug（评价 key 优先用 slug；详情页站内路由用它）
    var slug: String = ""
    var name: String = ""
    var emoji: String = ""
    var logo: String = ""
    var themeColor: String = "#007AFF"
    var description: String = ""
    var category: String = ""
    /// Stable, unique account handle used for profile routing.
    var developer: String = ""
    /// Non-unique display name used only for presentation.
    var developerName: String = ""
    var rating: Double = 0
    /// 评价条数（-1 = 未知，打开后由 JS 异步补充）
    var ratingCount: Int = -1
    var downloads: String = ""
}

/// 跨站外链的打开方式
enum ExternalLinkBehavior: String {
    /// App 内系统浏览器视图（SFSafariViewController，不跳出 App）
    case safariView = "safari-view"
    /// 跳出到手机默认浏览器
    case defaultBrowser = "default-browser"
}

/// 内嵌浏览器展示形态
enum WebViewDisplayMode: String {
    /// 沉浸式：网页全屏平铺，右上角悬浮胶囊（可拖动、随滚动隐藏）。官方应用声明专属
    case immersive
    /// 标题栏（默认）：顶部固定导航栏（返回 / 应用标题 / 「更多」菜单按钮，套用应用主题色），
    /// 网页从栏下开始，底部仍铺满到屏幕底
    case titlebar
}

enum WebAppMenuAction { case share, copyLink, openBrowser, reload, end }

@MainActor
protocol WebDismissTransitionPreparable: AnyObject {
    func prepareDismissTransition()
}

struct WebAppMenuPage {
    let controller: UIViewController
    let isCurrent: () -> Bool
}

struct WebGameInteractionSettings: Codable, Equatable {
    var allowsPageBounce = false
    var allowsLongPress = false
    var allowsDoubleTapZoom = false
}

/// The system background renderer is purely decorative. Preserve the WebView's hit path
/// even when UIKit has installed an effect above the content during a bar transition.
@available(iOS 26, *)
private final class WebPageBackground: UIBackgroundExtensionView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled, let contentView,
              self.point(inside: point, with: event) else { return nil }
        return contentView.hitTest(convert(point, to: contentView), with: event)
    }
}

/// 自定义网页容器，按 displayMode 分两种形态：
/// 沉浸式 = 无导航栏，网页全屏平铺，右上角悬浮小程序风格胶囊（更多 | 关闭），
/// 可后退时左上角出现悬浮返回键（官方应用声明专属）；
/// 标题栏（默认）= 顶部固定导航栏（返回 / 标题 / 单个「更多」菜单按钮，套用应用主题色），
/// 网页底部仍铺满。关闭收口在「更多」展开面板。
class WebViewController: UIViewController {
    var url: URL?
    /// The visible document can differ from the session's initial launch URL.
    var currentDocumentURL: URL? { webView?.url ?? url }
    /// Optional native-host loader for explicitly downloaded public application resources.
    var initialContentLoader: ((WKWebView, URL, @escaping () -> Void) -> Void)?
    /// Presentation can finish before an asynchronous host has submitted its first navigation.
    private(set) var isPreparingInitialContent = false
    var initialContentFailure: ((WKWebView) -> Void)?
    var webAuthorization: WebAuthorizationCoordinator?
    /// Native hosts may provide an identity-bound store before the view loads.
    var websiteDataStore: WKWebsiteDataStore?
    var customTitle: String = "" {
        didSet { if isViewLoaded { updateHeaderTitle() } }
    }
    /// The standalone native host embeds this controller in UINavigationController.
    var usesSystemNavigationBar = false
    var toolbarColorHex: String?
    var appInfo: WebAppInfo?
    /// 展示形态（present 之前设置，viewDidLoad 后不可变更；默认标题栏，沉浸为官方应用声明专属）
    var displayMode: WebViewDisplayMode = .titlebar
    /// 跨站外链的打开方式
    var externalLinkBehavior: ExternalLinkBehavior = .safariView
    /// 宿主打开时按应用追加的 JSAPI 授信 host（与内置第一方域合并）；
    /// 条目为可注册域（如 example.com），子域自动匹配
    var extraTrustedHosts: [String] = []
    /// 详情模态标志：true = 本容器是「查看详情与评价」弹出的站内详情页 sheet
    /// （pageSheet 可下滑 dismiss 回到下层应用；不进会话池，关闭即释放）
    var isDetailSheet = false
    var onClose: (() -> Void)?
    /// 最小化（压后台）：dismiss 但插件层保活本容器，重开同应用秒恢复
    var onMinimize: (() -> Void)?
    /// 用户点击「查看详情与评价」，由插件层通知 JS 跳转站内详情页
    var onDetail: ((String) -> Void)?
    /// Optional narrow lifecycle channel for the native game host. The host
    /// binds each message to its own launch ID, game, mode and account boundary.
    var onGameLifecycleMessage: (([String: Any], URL) -> Void)?
    var onGameNavigationFailure: (() -> Void)?
    var roomForInvitation: (() -> NativeGameRoomIntent?)?
    var makeRoomInvitePicker: ((NativeGameRoomIntent) -> UIViewController?)?
    var publicLinkURL: ((URL) -> URL?)?
    var showsApplicationDetails = true
    private var launchLoadingView: UIView?
    private var launchLoadingProgressView: UIProgressView?
    private var launchLoadingStatusLabel: UILabel?
    private var launchLoadingDismissWorkItem: DispatchWorkItem?
    private var launchLoadingIconTask: Task<Void, Never>?
    private var hasDismissedInitialLoading = false
    private var gameDidReportReady = false
    private var loadingFailureView: UIView?
    var gameLifecycleOrigin: URL?
    var preferredGameOrientation: String?
    var hostsPaperStar = false
    var allowsWebHistorySwipe = true
    /// Set before loading the view for native game sessions; editable fields retain text interaction.
    var usesGameInteractionPolicy = false
    var gameInteractionSettings = WebGameInteractionSettings() {
        didSet {
            guard oldValue != gameInteractionSettings, usesGameInteractionPolicy,
                  isViewLoaded, let webView else { return }
            applyGameInteractionSettings()
            installGameInteractionScript(webView.configuration.userContentController)
            webView.evaluateJavaScript(gameInteractionScript, completionHandler: nil)
        }
    }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        switch preferredGameOrientation {
        case "portrait": return .portrait
        case "landscape": return .landscape
        default: return super.supportedInterfaceOrientations
        }
    }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        switch preferredGameOrientation {
        case "portrait": return .portrait
        case "landscape": return .landscapeRight
        default: return super.preferredInterfaceOrientationForPresentation
        }
    }
    /// Native hosts provide first-party screens without loading a web shell.
    var localPageFactory: ((String, String, String?) -> UIViewController)?
    var localMenuPageFactory: ((URL?, @escaping (WebAppMenuAction) -> Void) -> WebAppMenuPage?)?
    private weak var nativeMenuController: UIViewController?
    private var nativeMenuID: UUID?
    private var nativeMenuActionPending = false

    /// 会话去重 / 定位键：优先 appId，无则用 URL（与插件层 sessionKey 一致）
    var sessionKey: String {
        if let id = appInfo?.id, !id.isEmpty { return id }
        return url?.absoluteString ?? ""
    }

    /// 导出给 JS 的会话摘要（后台「正在运行」列表渲染用）
    func sessionInfo() -> [String: Any] {
        let name = appInfo?.name ?? ""
        let resolvedName = !name.isEmpty
            ? name
            : (!customTitle.isEmpty ? customTitle : (webView?.url?.host ?? url?.host ?? ""))
        return [
            "id": appInfo?.id ?? "",
            "key": sessionKey,
            "name": resolvedName,
            "emoji": appInfo?.emoji ?? "",
            "logo": appInfo?.logo ?? "",
            "themeColor": appInfo?.themeColor ?? "",
            "url": (webView?.url ?? url)?.absoluteString ?? "",
            "title": webView?.title ?? customTitle,
            "displayMode": displayMode.rawValue,
            "previewImage": previewImage,
        ]
    }

    private var previewImage = ""
    var sessionThumbnail: UIImage? {
        let prefix = "data:image/jpeg;base64,"
        guard previewImage.hasPrefix(prefix),
              let data = Data(base64Encoded: String(previewImage.dropFirst(prefix.count))) else { return nil }
        return UIImage(data: data)
    }
    private var minimizePending = false
    private var minimizeGeneration = 0
    private var webView: WKWebView!
    private var progressView: UIProgressView!
    private var backButton: UIButton!
    /// 沉浸模式的悬浮胶囊（更多 | 关闭）；标题栏模式为 nil
    private var capsule: UIView?
    /// 标题栏模式的单个「更多」菜单按钮（点开展开面板，「结束」移入其中）；沉浸模式为 nil
    private var menuButton: UIButton?
    /// 标题栏模式左上角「最小化（压后台）」按钮；沉浸模式为 nil（由胶囊关闭键处理）
    private var minimizeButton: UIButton?
    /// 当前右上角控件（capsule 或 menuButton 之一），共享约束 / 避让矩形计算
    private var rightControl: UIView!
    private var rightControlTopConstraint: NSLayoutConstraint!
    /// webView / 进度条顶部锚点（标题栏隐藏时在「贴栏底」与「贴屏顶」之间切换）
    private var webViewTopConstraint: NSLayoutConstraint!
    private var webViewBottomConstraint: NSLayoutConstraint!
    private var pageBackground: UIView?
    private var appControls: CloudAppControls?
    private var appControlsID: UUID?
    private var appBars = [CloudAppBar.Kind: UIHostingController<CloudAppBarView>]()
    private var appPanel: UIHostingController<CloudAppPanelView>?
    private var appPanelID: UUID?
    private var panelExit: UIViewPropertyAnimator?
    private let overlayPresenter = CloudAppOverlayPresenter()
    private var progressTopConstraint: NSLayoutConstraint!
    private var capsuleDragStartConstant: CGFloat = 6
    private var lastOffsetY: CGFloat = 0
    private var overlayHidden = false
    /// 标题栏模式下的顶部导航栏（沉浸模式为 nil）
    private var titleBar: UIView?
    private var titleLabel: UILabel?
    /// 标题栏是否可见（仅标题栏模式有意义；页面经 JSAPI 切换，会话内持久，不随导航重置）
    private var titleBarVisible = true
    private var usesSystemTitleBar: Bool { usesSystemNavigationBar && displayMode == .titlebar }
    private var nativeBackItem: UIBarButtonItem?
    private var nativeMinimizeItem: UIBarButtonItem?
    private var nativeMoreItem: UIBarButtonItem?
    private var nativeRoomInviteItem: UIBarButtonItem?
    private var floatingRoomInviteButton: UIButton?
    private var nativeFloatingControls: WebChromeControlContainer?
    private var gameURLObservation: NSKeyValueObservation?
    /// 页面通过 JSAPI 主动隐藏了胶囊（每次主文档导航重置；仅沉浸模式可触发）
    private var capsuleHiddenByPage = false
    /// 标题栏配色：套用应用主题色时为 true（前景转白/黑、状态栏与发丝线适配）
    private var barIsThemed = false
    private var barBackgroundColor: UIColor = .systemBackground
    private var barForegroundColor: UIColor = .label
    private var statusBarStyle: UIStatusBarStyle = .default
    private var progressObservation: NSKeyValueObservation?
    private var canGoBackObservation: NSKeyValueObservation?
    private var contentOffsetObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private struct PendingAuthorization {
        let reply: (Any?, String?) -> Void
        let timeout: DispatchWorkItem
        let request: [String: Any]
        let sourceOrigin: String
    }
    private var pendingAuthorizations: [String: PendingAuthorization] = [:]
    private var systemAuthenticationSession: ASWebAuthenticationSession?
    private var systemExternalAuthorization: NativeExternalSystemAuthorization?

    /// 标题栏内容区高度（safe-area 顶部以下）
    private static let titleBarContentHeight: CGFloat = 44

    override var preferredStatusBarStyle: UIStatusBarStyle {
        switch appControls?.configuration.appearance {
        case .light: return .darkContent
        case .dark: return .lightContent
        case nil: return statusBarStyle
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        modalPresentationCapturesStatusBarAppearance = true
        configureBarColors() // 解析主题色，定下标题栏前/背景色与状态栏样式
        if displayMode == .titlebar {
            if usesSystemTitleBar { setupSystemNavigationItems() }
            else { setupTitleBar() }
        }
        setupWebView()
        setupOverlay()
        setNeedsStatusBarAppearanceUpdate()
        if let url = url {
            showLaunchLoading()
            if let initialContentLoader {
                isPreparingInitialContent = true
                initialContentLoader(webView, url) { [weak self] in self?.isPreparingInitialContent = false }
            } else { webView.load(URLRequest(url: url)) }
        }
    }

    /// 解析应用主题色，定下标题栏前/背景色与状态栏样式。
    /// 有合法 themeColor 时套用为顶栏底色并按亮度选黑/白前景；否则回退系统背景。
    /// 状态栏适配仅标题栏模式生效（沉浸模式无顶栏，状态栏交给页面）。
    private func configureBarColors() {
        if usesSystemTitleBar {
            barIsThemed = false
            barBackgroundColor = .systemBackground
            barForegroundColor = .label
            statusBarStyle = .default
            return
        }
        guard let themed = UIColor(hex: appInfo?.themeColor ?? "") else {
            barIsThemed = false
            barBackgroundColor = .systemBackground
            barForegroundColor = .label
            statusBarStyle = .default
            return
        }
        barIsThemed = true
        barBackgroundColor = themed
        barForegroundColor = themed.isLight ? UIColor(white: 0.12, alpha: 1) : .white
        statusBarStyle = displayMode == .titlebar
            ? (themed.isLight ? .darkContent : .lightContent)
            : .default
    }

    // MARK: - Setup

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        if let websiteDataStore { config.websiteDataStore = websiteDataStore }
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        setupJSBridge(config.userContentController)

        webView = WKWebView(frame: .zero, configuration: config)
#if DEBUG
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }
#endif
        // WKWebView 默认 isOpaque，在首帧内容绘制前会先铺一层不透明白底，
        // 暗色模式 / 深色页面下表现为打开瞬间白闪；改为透明并以系统背景色兜底
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        webView.underPageBackgroundColor = .systemBackground
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.allowsBackForwardNavigationGestures = allowsWebHistorySwipe
        applyGameInteractionSettings()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        if #available(iOS 26, *), usesSystemTitleBar, appInfo != nil, !usesGameInteractionPolicy {
            // Extend only the background. Web content and hit testing keep the original safe bounds.
            let background = WebPageBackground(frame: view.bounds)
            background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            background.automaticallyPlacesContentView = false
            view.addSubview(background)
            background.contentView = webView
            pageBackground = background
        } else {
            view.addSubview(webView)
        }

        // 沉浸：顶部到屏幕最顶；标题栏：顶部从导航栏底下开始。底部都铺到屏幕最底
        webViewTopConstraint = usesSystemTitleBar
            ? webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
            : titleBar.map { webView.topAnchor.constraint(equalTo: $0.bottomAnchor) }
                ?? webView.topAnchor.constraint(equalTo: view.topAnchor)
        webViewBottomConstraint = webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            webViewTopConstraint,
            webViewBottomConstraint,
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        progressObservation = webView.observe(\.estimatedProgress, options: .new) { [weak self] webView, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let p = Float(webView.estimatedProgress)
                self.progressView.progress = p
                self.progressView.isHidden = p >= 1.0 || self.launchLoadingView != nil
                self.updateLaunchLoadingProgress(p)
            }
        }

        canGoBackObservation = webView.observe(\.canGoBack, options: .new) { [weak self] webView, _ in
            DispatchQueue.main.async {
                self?.updateHistoryControls()
            }
        }
        if usesSystemTitleBar {
            // Play can enter or leave a game with pushState in the same WebView.
            gameURLObservation = webView.observe(\.url, options: .new) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.updateGameAppearance()
                    self?.updateRoomInviteControls()
                }
            }
        }

        if displayMode == .immersive {
            // 滚动方向感知：下滑浏览内容时胶囊滑出屏幕，上滑或回到顶部时恢复（标题栏模式顶栏固定不隐藏）
            contentOffsetObservation = webView.scrollView.observe(\.contentOffset, options: .new) { [weak self] scrollView, _ in
                DispatchQueue.main.async {
                    self?.handleScroll(scrollView)
                }
            }
        }

        if displayMode == .titlebar {
            // 未传应用名时回退页面 <title>，随导航更新
            titleObservation = webView.observe(\.title, options: .new) { [weak self] webView, _ in
                DispatchQueue.main.async {
                    self?.updateHeaderTitle()
                }
            }
        }
    }

    private func updateHeaderTitle() {
        let resolved = customTitle.isEmpty ? (webView?.title ?? url?.host ?? "") : customTitle
        if usesSystemTitleBar { navigationItem.title = appControls?.configuration.title ?? resolved }
        else { titleLabel?.text = resolved }
    }

    private func setupSystemNavigationItems() {
        navigationItem.largeTitleDisplayMode = .never
        nativeMinimizeItem = UIBarButtonItem(image: UIImage(systemName: "chevron.down"), style: .plain,
                                            target: self, action: #selector(minimizeTapped))
        nativeMinimizeItem?.accessibilityLabel = "收起应用"
        nativeMinimizeItem?.accessibilityIdentifier = "runtime.minimize"
        nativeBackItem = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), style: .plain,
                                        target: self, action: #selector(goBackTapped))
        nativeBackItem?.accessibilityLabel = "返回网页"
        nativeBackItem?.accessibilityIdentifier = "runtime.back"
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), style: .plain,
                                  target: self, action: #selector(moreTapped))
        more.accessibilityLabel = "更多操作"
        more.accessibilityIdentifier = "runtime.more"
        nativeMoreItem = more
        navigationItem.rightBarButtonItem = more
        if roomForInvitation != nil {
            let invite = UIBarButtonItem(image: UIImage(systemName: "person.badge.plus"), style: .plain,
                                        target: self, action: #selector(inviteToRoom))
            invite.accessibilityLabel = "邀请好友"
            invite.accessibilityIdentifier = "runtime.invite-room"
            nativeRoomInviteItem = invite
        }
        if !isDetailSheet, appInfo != nil, showsApplicationDetails {
            navigationItem.titleMenuProvider = { [weak self] _ in
                UIMenu(children: [UIAction(title: "应用详情", image: UIImage(systemName: "info.circle")) { [weak self] _ in
                    self?.titleTapped()
                }])
            }
        }
        updateHeaderTitle()
        updateHistoryControls()
    }

    func updateRoomInviteControls() {
        guard nativeRoomInviteItem != nil, let floatingRoomInviteButton else { return }
        let isHidden = roomForInvitation?() == nil
        guard floatingRoomInviteButton.isHidden != isHidden else { return }
        floatingRoomInviteButton.isHidden = isHidden
        updateNavigationActions()
    }

    private func updateNavigationActions() {
        let invitation = roomForInvitation?() == nil ? nil : nativeRoomInviteItem
        navigationItem.rightBarButtonItems = [nativeMoreItem, invitation, appControls?.menuItem].compactMap { $0 }
    }

    // Keep the host's standard back, minimize and more commands. The document
    // supplies only its own menu and tabs, discarded on the next document commit.
    private func setAppControls(_ configuration: CloudAppNavigation?, origin: String? = nil) {
        if configuration?.selectedTab != appControls?.configuration.selectedTab {
            removeAppPanel(animated: configuration != nil)
        }
        if let configuration, let origin, appControls?.updateSelection(configuration) == true {
            updateAppBars(configuration.bars, origin: origin, keepHandlers: true)
            return
        }
        guard configuration != nil || appControls != nil else { return }
        removeAppPanel()
        appControlsID = nil
        webViewBottomConstraint.isActive = false
        appControls?.tabBar.removeFromSuperview()
        appControls = nil
        if let configuration, let origin {
            let id = UUID()
            appControlsID = id
            let controls = CloudAppControls(configuration: configuration) { [weak self] kind, action in
                guard let self, self.appControlsID == id, self.supportsAppNavigation(from: origin),
                      self.view.window != nil else { return }
                self.webView.callAsyncJavaScript(
                    "window.dispatchEvent(new CustomEvent('ylf:navigation', {detail: {kind, id}}))",
                    arguments: ["kind": kind, "id": action], in: nil, in: .page, completionHandler: nil)
            }
            appControls = controls
            let bar = controls.tabBar
            view.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                bar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            webViewBottomConstraint = webView.bottomAnchor.constraint(equalTo: bar.topAnchor)
        } else {
            webViewBottomConstraint = webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        }
        webViewBottomConstraint.isActive = true
        // Limit the page preference to this cloud app. Removing it restores the host's appearance.
        let style: UIUserInterfaceStyle
        switch configuration?.appearance {
        case .light: style = .light
        case .dark: style = .dark
        case nil: style = .unspecified
        }
        overrideUserInterfaceStyle = style
        navigationController?.navigationBar.overrideUserInterfaceStyle = style
        setNeedsStatusBarAppearanceUpdate()
        navigationController?.setNeedsStatusBarAppearanceUpdate()
        updateHeaderTitle()
        updateNavigationActions()
        view.layoutIfNeeded()
        updateAppBars(configuration?.bars ?? [], origin: origin)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutAppBars()
        layoutAppPanel()
    }

    private func updateAppBars(_ bars: [CloudAppBar], origin: String?, keepHandlers: Bool = false) {
        for (kind, host) in appBars where !bars.contains(where: { $0.kind == kind }) {
            appBars[kind] = nil
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        guard let origin, let token = appControlsID else {
            layoutAppBars()
            return
        }
        for bar in bars {
            // Keep focus, scroll position and active gestures on other rows. New documents need a new token.
            if keepHandlers && appBars[bar.kind]?.rootView.bar == bar { continue }
            let content = CloudAppBarView(bar: bar) { [weak self] id in
                guard let self, self.appControlsID == token, self.view.window != nil,
                      self.supportsAppNavigation(from: origin),
                      self.appControls?.configuration.bars.contains(bar) == true,
                      bar.items.contains(where: { $0.id == id && !$0.disabled }) else { return }
                self.webView.callAsyncJavaScript(
                    "window.dispatchEvent(new CustomEvent('ylf:navigation', {detail: {kind, id}}))",
                    arguments: ["kind": bar.kind.rawValue, "id": id], in: nil, in: .page, completionHandler: nil)
            }
            if let host = appBars[bar.kind] {
                host.rootView = content
            } else {
                let host = UIHostingController(rootView: content)
                host.view.backgroundColor = .clear
                host.view.accessibilityIdentifier = "runtime.app-\(bar.kind.rawValue)"
                appBars[bar.kind] = host
                addChild(host)
                if let panel = appPanel {
                    view.insertSubview(host.view, belowSubview: panel.view)
                } else {
                    view.addSubview(host.view)
                }
                host.didMove(toParent: self)
            }
        }
        layoutAppBars()
        layoutAppPanel()
    }

    private func appBarLayout(_ bars: [CloudAppBar]) -> CloudAppBarLayout {
        CloudAppBarLayout(bars: bars, bounds: webView.bounds, insets: webView.safeAreaInsets)
    }

    private func layoutAppBars() {
        // Reflected text behind the title is distracting on a page with its own web header.
        // Keep legacy and ordinary documents visually contained in their original viewport.
        if let background = pageBackground {
            if titleBarVisible && appBars[.header] == nil {
                let mask = background.mask ?? UIView()
                mask.backgroundColor = .black
                let webRect = webView.convert(webView.bounds, to: background)
                let bottomY = appControls == nil ? webRect.maxY : background.bounds.maxY
                mask.frame = CGRect(
                    x: webRect.minX,
                    y: webRect.minY,
                    width: webRect.width,
                    height: max(0, bottomY - webRect.minY)
                )
                if background.mask == nil { background.mask = mask }
            } else {
                background.mask = nil
            }
        }
        guard !appBars.isEmpty else { return }
        let layout = appBarLayout(appControls?.configuration.bars ?? [])
        for (kind, host) in appBars {
            guard let frame = layout.frames[kind] else { continue }
            // A rotation can temporarily invalidate the old CSS slots. Never cover host navigation.
            host.view.isHidden = !webView.bounds.insetBy(dx: -1, dy: -1).contains(frame)
            let rect = webView.convert(frame, to: view)
            if host.view.frame != rect { host.view.frame = rect }
        }
    }

    private func layoutAppPanel() {
        guard let panel = appPanel else { return }
        let page = webView.bounds
        let bounds = page.inset(by: webView.safeAreaInsets)
        let landscape = page.width >= 540 && page.height <= 540
        let width = landscape ? min(368, max(256, page.width * 0.43)) : max(0, bounds.width - 16)
        let bars = appControls?.configuration.bars ?? []
        let semantic = bars.contains { $0.position == .top || $0.position == .bottom }
        let region = semantic ? appBarLayout(bars).panelArea : bounds
        let bottom = min(region.maxY, bounds.maxY - (landscape ? 10 : 12))
        let limit = landscape ? (semantic ? region.height : max(0, bounds.height - (page.width >= 780 ? 72 : 126))) : min(bounds.height * 0.46, 390)
        let available = max(0, min(bottom - region.minY, limit))
        let height = min(available, panel.rootView.panel.preferredHeight ?? available)
        let x = landscape ? bounds.maxX - width - 12 : bounds.midX - width / 2
        let frame = webView.convert(CGRect(x: x, y: bottom - height, width: width, height: height), to: view)
        panel.view.bounds = CGRect(origin: .zero, size: frame.size)
        panel.view.center = CGPoint(x: frame.midX, y: frame.midY)
    }

    private func showAppPanel(_ panel: CloudAppPanel, origin: String) {
        finishPanelExit()
        let token = UUID()
        appPanelID = token
        let content = CloudAppPanelView(panel: panel) { [weak self] event in
            guard let self, self.appPanelID == token, self.view.window != nil,
                  self.appControls?.configuration.selectedTab == panel.id,
                  self.supportsAppNavigation(from: origin) else { return }
            self.webView.callAsyncJavaScript(
                "window.dispatchEvent(new CustomEvent('ylf:panel', {detail}))",
                arguments: ["detail": event], in: nil, in: .page, completionHandler: nil)
        }
        if let appPanel {
            let resize = appPanel.rootView.panel.preferredHeight != panel.preferredHeight
            appPanel.rootView = content
            if resize && !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.88,
                               initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.layoutAppPanel()
                }
            } else {
                layoutAppPanel()
            }
            return
        }
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        host.view.accessibilityIdentifier = "runtime.app-panel"
        appPanel = host
        addChild(host)
        layoutAppPanel()
        view.addSubview(host.view)
        host.didMove(toParent: self)
        if !UIAccessibility.isReduceMotionEnabled {
            host.view.alpha = 0
            host.view.transform = CGAffineTransform(translationX: 0, y: 36).scaledBy(x: 0.94, y: 0.90)
            UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.84, initialSpringVelocity: 0) {
                host.view.alpha = 1
                host.view.transform = .identity
            }
        }
        UIAccessibility.post(notification: .layoutChanged, argument: host.view)
    }

    private func finishPanelExit() {
        if let animator = panelExit, animator.state == .active {
            animator.stopAnimation(false)
            animator.finishAnimation(at: .end)
        }
        panelExit = nil
    }

    private func removeAppPanel(animated: Bool = false) {
        finishPanelExit()
        guard let host = appPanel else { return }
        appPanelID = nil
        appPanel = nil
        host.willMove(toParent: nil)
        let detach = {
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled else { return detach() }
        host.view.isUserInteractionEnabled = false
        host.view.accessibilityElementsHidden = true
        let animator = UIViewPropertyAnimator(duration: 0.19, curve: .easeOut) {
            host.view.alpha = 0
            host.view.transform = CGAffineTransform(translationX: 0, y: 40).scaledBy(x: 0.96, y: 0.94)
        }
        animator.addCompletion { [weak self] _ in
            detach()
            self?.panelExit = nil
        }
        panelExit = animator
        animator.startAnimation()
    }

    private func nativeCapabilities(from sourceOrigin: String?, trusted: Bool) -> [String] {
        guard trusted, supportsAppNavigation(from: sourceOrigin) else { return [] }
        return [
            "native.navigation",
            "native.bar.placement",
            "native.bar.header",
            "native.bar.segments",
            "native.bar.tools",
            "native.panel",
            "native.panel.row.action",
            "native.panel.row.choice",
            "native.panel.row.slider",
            "native.overlay.actionSheet",
            "native.overlay.confirm",
        ]
    }

    private func supportsAppNavigation(from origin: String?) -> Bool {
        guard usesSystemTitleBar, titleBarVisible, !isDetailSheet, appInfo != nil,
              !usesGameInteractionPolicy, onGameLifecycleMessage == nil,
              let origin, let url, let current = webView.url else { return false }
        return [url, current].allSatisfy { page in
            guard page.scheme?.lowercased() == "https", let host = page.host?.lowercased(),
                  page.user == nil, page.password == nil else { return false }
            let port = page.port ?? 443
            return origin == "https://\(host)" + (port == 443 ? "" : ":\(port)")
        }
    }

    private func updateHistoryControls() {
        let canGoBack = webView?.canGoBack == true
        backButton?.isHidden = !canGoBack || (usesSystemTitleBar && titleBarVisible)
        if usesSystemTitleBar {
            navigationItem.leftBarButtonItems = (canGoBack ? [nativeBackItem, nativeMinimizeItem] : [nativeMinimizeItem]).compactMap { $0 }
        }
    }

    /// 标题栏模式的顶部导航栏：占满 safe-area 顶部 + 44pt 内容区，
    /// 系统背景色 + 发丝线分隔，标题居中（返回键 / 胶囊仍由 setupOverlay 摆放）
    private func setupTitleBar() {
        let bar = UIView()
        bar.backgroundColor = barBackgroundColor
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)

        let hairline = UIView()
        // 套用主题色时用前景色淡描边分隔，否则系统分隔线
        hairline.backgroundColor = barIsThemed ? barForegroundColor.withAlphaComponent(0.18) : .separator
        hairline.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(hairline)

        let label = UILabel()
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.textColor = barForegroundColor
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.text = customTitle
        label.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(label)

        // 标题尽量居中，两侧给返回键（左 52pt）与胶囊（右 12+88+8pt）让位
        let centerX = label.centerXAnchor.constraint(equalTo: bar.centerXAnchor)
        centerX.priority = .defaultHigh

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Self.titleBarContentHeight),

            hairline.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5),

            centerX,
            label.centerYAnchor.constraint(
                equalTo: bar.bottomAnchor, constant: -Self.titleBarContentHeight / 2),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: bar.leadingAnchor, constant: 52),
            label.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor, constant: -108),
        ])

        // 应用容器（非详情 sheet）：点标题进站内详情页
        if !isDetailSheet, appInfo != nil, showsApplicationDetails {
            label.isUserInteractionEnabled = true
            label.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(titleTapped)))
        }

        titleBar = bar
        titleLabel = label
    }

    private func applyGameInteractionSettings() {
        guard usesGameInteractionPolicy else { return }
        webView.scrollView.bounces = gameInteractionSettings.allowsPageBounce
        webView.scrollView.alwaysBounceVertical = false
        webView.scrollView.alwaysBounceHorizontal = false
        webView.allowsLinkPreview = gameInteractionSettings.allowsLongPress
    }

    private static let gameInteractionScriptMarker = "/* yunle-game-interactions */"

    private var gameInteractionScript: String {
        """
        \(Self.gameInteractionScriptMarker)
        (() => {
          const settings = {allowsPageBounce: \(gameInteractionSettings.allowsPageBounce), allowsLongPress: \(gameInteractionSettings.allowsLongPress), allowsDoubleTapZoom: \(gameInteractionSettings.allowsDoubleTapZoom)};
          if (window.__ylfApplyGameInteractions) {
            window.__ylfApplyGameInteractions(settings);
            return;
          }
          let current = settings;
          const apply = value => {
            current = value;
            if (!document.documentElement) return;
            const id = 'ylf-native-game-interactions';
            let style = document.getElementById(id);
            let css = value.allowsPageBounce ? '' : 'html, body { overscroll-behavior: none !important; }';
            // Disable double-tap zoom across all descendant elements without overriding board-level touch-action.
            if (!value.allowsDoubleTapZoom) css += ':where(html, body, body *) { touch-action: manipulation; }';
            if (!value.allowsLongPress) css += `
              * {
                -webkit-user-select: none !important;
                user-select: none !important;
                -webkit-touch-callout: none !important;
              }
              a, img { -webkit-user-drag: none !important; }
              input, textarea,
              [contenteditable]:not([contenteditable="false"]),
              [contenteditable]:not([contenteditable="false"]) * {
                -webkit-user-select: text !important;
                user-select: text !important;
                -webkit-touch-callout: default !important;
              }
            `;
            if (css) {
              if (!style) {
                style = document.createElement('style');
                style.id = id;
                (document.head || document.documentElement).appendChild(style);
              }
              style.textContent = css;
            } else if (style) style.remove();
            for (let i = 0; i < window.frames.length; i++) {
              window.frames[i].postMessage({type: 'ylf-game-interactions', settings: value}, '*');
            }
          };
          const isDisabled = el => Boolean(el && (el.disabled === true || el.getAttribute('disabled') !== null || el.getAttribute('aria-disabled') === 'true'));
          const resolveElement = target => (target && target.nodeType === 1) ? target : (target && target.parentElement ? target.parentElement : null);
          const isExempt = target => {
            const el = resolveElement(target);
            if (!el || typeof el.closest !== 'function') return false;
            if (el.closest('[data-allow-double-tap="true"], a[href], textarea, select, summary, [contenteditable="true"], [contenteditable=""]')) return true;
            const button = el.closest('button');
            if (button) return !isDisabled(button);
            const input = el.closest('input');
            if (input) return !isDisabled(input);
            if (el.closest('label')) return true;
            const roleControl = el.closest('[role="button"], [role="switch"], [role="tab"], [role="checkbox"], [role="radio"]');
            if (roleControl) return !isDisabled(roleControl);
            return false;
          };
          let lastTap = null;
          let activeTouch = null;
          const resetTap = () => { activeTouch = null; lastTap = null; };
          document.addEventListener('touchstart', event => {
            if (current.allowsDoubleTapZoom) { resetTap(); return; }
            const touches = event.touches;
            if (!touches || touches.length === 0) return;
            if (touches.length > 1) { activeTouch = { startX: 0, startY: 0, moved: true, multiTouch: true }; lastTap = null; return; }
            const touch = touches[0];
            activeTouch = { startX: touch.clientX, startY: touch.clientY, moved: false, multiTouch: false };
          }, { capture: true, passive: true });
          document.addEventListener('touchmove', event => {
            if (!activeTouch) return;
            const touches = event.touches;
            if (!touches || touches.length > 1) { activeTouch.multiTouch = true; activeTouch.moved = true; lastTap = null; return; }
            const touch = touches[0];
            if (touch && Math.hypot(touch.clientX - activeTouch.startX, touch.clientY - activeTouch.startY) > 16) {
              activeTouch.moved = true;
              lastTap = null;
            }
          }, { capture: true, passive: true });
          document.addEventListener('touchcancel', resetTap, { capture: true, passive: true });
          document.addEventListener('touchend', event => {
            if (current.allowsDoubleTapZoom) { resetTap(); return; }
            const touches = event.touches;
            const changedTouches = event.changedTouches;
            if (touches && touches.length > 0) {
              if (activeTouch) activeTouch.multiTouch = true;
              lastTap = null;
              return;
            }
            const currentTouch = activeTouch;
            activeTouch = null;
            if ((currentTouch && (currentTouch.multiTouch || currentTouch.moved)) || !changedTouches || changedTouches.length !== 1 || isExempt(event.target)) {
              lastTap = null;
              return;
            }
            const touch = changedTouches[0];
            const now = Date.now();
            const x = touch.clientX;
            const y = touch.clientY;
            if (lastTap && now - lastTap.time <= 350 && Math.hypot(x - lastTap.x, y - lastTap.y) <= 44) {
              event.preventDefault();
            }
            lastTap = { time: now, x, y };
          }, { capture: true, passive: false });
          document.addEventListener('dblclick', event => {
            if (!current.allowsDoubleTapZoom && !isExempt(event.target)) event.preventDefault();
          }, { capture: true });
          window.__ylfApplyGameInteractions = apply;
          window.addEventListener('message', event => {
            if (event.source !== window.parent || !event.data || event.data.type !== 'ylf-game-interactions') return;
            const value = event.data.settings;
            if (value && typeof value.allowsPageBounce === 'boolean' && typeof value.allowsLongPress === 'boolean' && typeof value.allowsDoubleTapZoom === 'boolean') apply(value);
          });
          apply(settings);
        })();
        """
    }

    private func installGameInteractionScript(_ controller: WKUserContentController) {
        // Replace only our policy script, preserving the host bridge and lifecycle scripts.
        let retained = controller.userScripts.filter { !$0.source.hasPrefix(Self.gameInteractionScriptMarker) }
        controller.removeAllUserScripts()
        retained.forEach { controller.addUserScript($0) }
        controller.addUserScript(WKUserScript(source: gameInteractionScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    }

    /// 注入给页面的宿主 JSAPI（window.ylf）。
    /// 传输层只有一条 invoke(method, params) -> Promise 通道（基于 WKScriptMessageHandlerWithReply，
    /// 原生 replyHandler 直接驱动 Promise resolve/reject），具名方法都是其上的薄糖衣；
    /// 后续新增能力只需在 handleJSAPI 加 case，无需改传输层。
    private func setupJSBridge(_ controller: WKUserContentController) {
        if usesGameInteractionPolicy {
            installGameInteractionScript(controller)
        }
        controller.addScriptMessageHandler(
            WeakScriptMessageHandler(delegate: self), contentWorld: .page, name: "ylf")
        controller.addUserScript(WKUserScript(
            source: YunleHostBridgeScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if onGameLifecycleMessage != nil {
            if let localOrigin = LocalGameServer.activeLoopbackOrigin, gameLifecycleOrigin == localOrigin {
                let originString = localOrigin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                controller.addUserScript(WKUserScript(source: "window.__ylfGameHostLocalOrigin='\(originString)';",
                                                      injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
            #if DEBUG
            if gameLifecycleOrigin?.absoluteString == "http://127.0.0.1:18146/" {
                controller.addUserScript(WKUserScript(source: "window.__ylfGameHostPreviewOrigin='http://127.0.0.1:18146';",
                                                      injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
            #endif
            controller.add(GameLifecycleMessageHandler { [weak self] message in
                guard let self, message.webView === self.webView, message.frameInfo.isMainFrame,
                      let body = message.body as? [String: Any],
                      JSONSerialization.isValidJSONObject(body),
                      let data = try? JSONSerialization.data(withJSONObject: body), data.count <= 8192 else { return }
                let origin = message.frameInfo.securityOrigin
                let expected = self.gameLifecycleOrigin ?? URL(string: "https://play.yunle.fun/")!
                var allowed = expected.absoluteString == "https://play.yunle.fun/"
                    || (LocalGameServer.activeLoopbackOrigin != nil && expected == LocalGameServer.activeLoopbackOrigin)
                #if DEBUG
                allowed = allowed || expected.absoluteString == "http://127.0.0.1:18146/"
                #endif
                let expectedPort = expected.port ?? (expected.scheme == "https" ? 443 : 80)
                guard allowed, origin.protocol == expected.scheme, origin.host.lowercased() == expected.host,
                      origin.port == expectedPort || (origin.port == 0 && expected.port == nil),
                      let source = message.frameInfo.request.url,
                      source.scheme == expected.scheme, source.host?.lowercased() == expected.host,
                      (source.port ?? (source.scheme == "https" ? 443 : 80)) == expectedPort,
                      source.user == nil, source.password == nil else { return }
                self.onGameLifecycleMessage?(body, source)
            }, name: "ylfGameLifecycle")
        }
    }

    private func showLaunchLoading(force: Bool = false) {
        if force {
            hideLaunchLoading(animated: false)
            hasDismissedInitialLoading = false
        }
        guard !hasDismissedInitialLoading, launchLoadingView == nil, isViewLoaded else { return }
        gameDidReportReady = false
        launchLoadingDismissWorkItem?.cancel()
        launchLoadingDismissWorkItem = nil
        launchLoadingIconTask?.cancel()
        launchLoadingIconTask = nil

        let overlay = UIView()
        overlay.translatesAutoresizingMaskIntoConstraints = false
        overlay.accessibilityIdentifier = "web.launch-loading"

        let progress = UIProgressView(progressViewStyle: .default)
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.progress = max(0.08, Float(webView?.estimatedProgress ?? 0))
        progress.layer.cornerRadius = 2
        progress.clipsToBounds = true

        let status = UILabel()
        status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true

        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        if hostsPaperStar {
            overlay.backgroundColor = UIColor(red: 7 / 255, green: 24 / 255, blue: 39 / 255, alpha: 1)
            let foreground = UIColor(red: 219 / 255, green: 238 / 255, blue: 249 / 255, alpha: 1)
            let plane = UIImageView(image: UIImage(
                systemName: "paperplane",
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .largeTitle)
            ))
            plane.tintColor = foreground
            let title = UILabel()
            title.text = "星纸"
            title.textColor = foreground
            title.font = .preferredFont(forTextStyle: .headline)
            title.adjustsFontForContentSizeCategory = true
            status.text = "正在展开星域…"
            status.textColor = foreground.withAlphaComponent(0.78)
            status.accessibilityIdentifier = "paper-star.launch-loading"
            spinner.color = foreground
            progress.progressTintColor = foreground
            progress.trackTintColor = foreground.withAlphaComponent(0.22)
            stack.addArrangedSubview(plane)
            stack.addArrangedSubview(title)
            stack.addArrangedSubview(status)
            stack.addArrangedSubview(progress)
            stack.addArrangedSubview(spinner)
        } else {
            overlay.backgroundColor = .systemBackground
            let accent = UIColor(hex: appInfo?.themeColor ?? "")
            let iconSize: CGFloat = 64
            let iconContainer = UIView()
            iconContainer.translatesAutoresizingMaskIntoConstraints = false
            iconContainer.backgroundColor = accent?.withAlphaComponent(0.16) ?? .tertiarySystemFill
            iconContainer.layer.cornerRadius = 15
            iconContainer.layer.cornerCurve = .continuous
            iconContainer.clipsToBounds = true

            let iconImageView = UIImageView()
            iconImageView.translatesAutoresizingMaskIntoConstraints = false
            iconImageView.contentMode = .scaleAspectFit
            iconImageView.isHidden = true
            iconContainer.addSubview(iconImageView)

            let fallbackView: UIView
            if let emoji = appInfo?.emoji.trimmingCharacters(in: .whitespacesAndNewlines), !emoji.isEmpty {
                let label = UILabel()
                label.text = emoji
                label.font = .systemFont(ofSize: 32)
                label.textAlignment = .center
                fallbackView = label
            } else {
                let symbol = UIImageView(image: UIImage(
                    systemName: onGameLifecycleMessage != nil ? "gamecontroller.fill" : "app.fill",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .medium)
                ))
                symbol.tintColor = accent ?? .tintColor
                symbol.contentMode = .scaleAspectFit
                fallbackView = symbol
            }
            fallbackView.translatesAutoresizingMaskIntoConstraints = false
            iconContainer.addSubview(fallbackView)
            NSLayoutConstraint.activate([
                iconContainer.widthAnchor.constraint(equalToConstant: iconSize),
                iconContainer.heightAnchor.constraint(equalToConstant: iconSize),
                iconImageView.topAnchor.constraint(equalTo: iconContainer.topAnchor),
                iconImageView.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor),
                iconImageView.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
                iconImageView.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor),
                fallbackView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
                fallbackView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
            ])

            if let logo = appInfo?.logo, let resolvedURL = PublicMediaURL.resolve(logo) {
                let candidate = ApplicationIconCandidate(url: resolvedURL, role: .legacy)
                let scale = max(1, Int(traitCollection.displayScale.rounded(.up)))
                let pixelSize = Int(iconSize) * scale
                if let cached = ApplicationImagePipeline.shared.cachedIcon([candidate], pixelSize: pixelSize) {
                    iconImageView.image = UIImage(cgImage: cached.bitmap.image)
                    iconImageView.isHidden = false
                    fallbackView.isHidden = true
                } else {
                    launchLoadingIconTask = Task { @MainActor [weak iconImageView, weak fallbackView] in
                        guard let loaded = try? await ApplicationImagePipeline.shared.load([candidate], pixelSize: pixelSize),
                              !Task.isCancelled else { return }
                        iconImageView?.image = UIImage(cgImage: loaded.bitmap.image)
                        iconImageView?.isHidden = false
                        fallbackView?.isHidden = true
                    }
                }
            }

            let resolvedTitle = !customTitle.isEmpty
                ? customTitle
                : (appInfo?.name.isEmpty == false ? appInfo!.name : (onGameLifecycleMessage != nil ? "云乐坊间" : "正在打开"))
            let title = UILabel()
            title.text = resolvedTitle
            title.textColor = .label
            title.font = .preferredFont(forTextStyle: .headline)
            title.adjustsFontForContentSizeCategory = true
            title.textAlignment = .center
            title.numberOfLines = 2

            status.text = "正在连接…"
            status.textColor = .secondaryLabel
            progress.progressTintColor = accent ?? .tintColor
            progress.trackTintColor = .quaternarySystemFill

            let statusRow = UIStackView(arrangedSubviews: [spinner, status])
            statusRow.axis = .horizontal
            statusRow.alignment = .center
            statusRow.spacing = 6

            stack.addArrangedSubview(iconContainer)
            stack.addArrangedSubview(title)
            stack.addArrangedSubview(progress)
            stack.addArrangedSubview(statusRow)
            stack.setCustomSpacing(14, after: title)
        }

        overlay.addSubview(stack)
        view.insertSubview(overlay, aboveSubview: pageBackground ?? webView)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: webView.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: webView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: webView.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: webView.bottomAnchor),
            progress.widthAnchor.constraint(equalToConstant: 200),
            progress.heightAnchor.constraint(equalToConstant: 4),
            stack.centerXAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: overlay.safeAreaLayoutGuide.widthAnchor, constant: -48),
        ])
        launchLoadingView = overlay
        launchLoadingProgressView = progress
        launchLoadingStatusLabel = status
        progressView?.isHidden = true
    }

    private func updateLaunchLoadingProgress(_ rawProgress: Float) {
        guard launchLoadingView != nil else { return }
        let clamped = max(0.08, min(1.0, rawProgress))
        launchLoadingProgressView?.setProgress(clamped, animated: true)
        guard !hostsPaperStar else { return }
        if rawProgress < 0.99 {
            launchLoadingStatusLabel?.text = "正在加载 \(Int((clamped * 100).rounded()))%"
        } else if onGameLifecycleMessage != nil && !gameDidReportReady {
            launchLoadingStatusLabel?.text = "正在初始化游戏画面…"
        } else {
            launchLoadingStatusLabel?.text = "即将进入…"
        }
    }

    func markGameReady() {
        gameDidReportReady = true
        hideLaunchLoading(animated: true)
    }

    func enableLocalLifecycleOrigin(_ origin: URL) {
        gameLifecycleOrigin = origin
        let originString = origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        webView?.configuration.userContentController.addUserScript(WKUserScript(
            source: "window.__ylfGameHostLocalOrigin='\(originString)';",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
    }

    private func hideLaunchLoading(animated: Bool = true) {
        launchLoadingDismissWorkItem?.cancel()
        launchLoadingDismissWorkItem = nil
        launchLoadingIconTask?.cancel()
        launchLoadingIconTask = nil
        hasDismissedInitialLoading = true
        if let webView {
            progressView?.isHidden = Float(webView.estimatedProgress) >= 1.0
        }
        guard let overlay = launchLoadingView else { return }
        launchLoadingView = nil
        launchLoadingProgressView = nil
        launchLoadingStatusLabel = nil
        if animated && UIView.areAnimationsEnabled {
            UIView.animate(withDuration: 0.2, animations: {
                overlay.alpha = 0
            }, completion: { _ in
                overlay.removeFromSuperview()
            })
        } else {
            overlay.removeFromSuperview()
        }
    }

    private func reloadWebPage() {
        if webView.reload() != nil { showLaunchLoading(force: true) }
    }

    private func showLoadingFailure() {
        hideLaunchLoading(animated: false)
        guard loadingFailureView == nil else { return }
        let isGame = onGameLifecycleMessage != nil
        if isGame { onGameNavigationFailure?() }
        let overlay = UIView()
        overlay.backgroundColor = .systemBackground
        overlay.translatesAutoresizingMaskIntoConstraints = false
        overlay.accessibilityIdentifier = "games.loading-failure"
        let title = UILabel()
        title.text = isGame ? "游戏暂时无法加载" : "页面暂时无法加载"
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        let message = UILabel()
        message.text = isGame ? "请检查网络后重试，也可以返回寻乐选择其他游戏。" : "请检查网络后重试，或关闭页面后重新打开。"
        message.font = .preferredFont(forTextStyle: .body)
        message.adjustsFontForContentSizeCategory = true
        message.textColor = .secondaryLabel
        message.numberOfLines = 0
        let retry = UIButton(type: .system, primaryAction: UIAction(title: "重新加载") { [weak self] _ in
            guard let self else { return }
            self.hideLoadingFailure()
            // A terminated process may clear url while retaining the current
            // SPA history item. Recover that destination with a fresh document;
            // a cached error response can otherwise finish as an empty page.
            if let url = self.webView.url ?? self.webView.backForwardList.currentItem?.url ?? self.url {
                self.showLaunchLoading(force: true)
                self.webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
        })
        retry.accessibilityIdentifier = "games.loading-retry"
        let close = UIButton(type: .system, primaryAction: UIAction(title: isGame ? "返回寻乐" : "返回") { [weak self] _ in self?.closeTapped() })
        close.accessibilityIdentifier = "games.loading-close"
        for button in [retry, close] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
        }
        let stack = UIStackView(arrangedSubviews: [title, message, retry, close])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(scroll)
        scroll.addSubview(content)
        content.addSubview(stack)
        view.addSubview(overlay)
        let fittingHeight = content.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
        fittingHeight.priority = .defaultLow
        let fittingWidth = stack.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -48)
        fittingWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: overlay.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor),
            fittingHeight, fittingWidth,
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24),
            retry.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        loadingFailureView = overlay
        UIAccessibility.post(notification: .screenChanged, argument: title)
    }

    private func hideLoadingFailure() {
        loadingFailureView?.removeFromSuperview()
        loadingFailureView = nil
    }

    private func handleScroll(_ scrollView: UIScrollView) {
        let y = scrollView.contentOffset.y
        defer { lastOffsetY = y }
        let delta = y - lastOffsetY

        if y <= 60 {
            // 接近页面顶部：始终显示
            setOverlayHidden(false)
        }
        else if delta > 4 {
            // 向下浏览内容：隐藏，减少遮挡
            setOverlayHidden(true)
        }
        else if delta < -4 {
            // 回滑：恢复显示
            setOverlayHidden(false)
        }
    }

    private func setOverlayHidden(_ hidden: Bool) {
        guard hidden != overlayHidden else { return }
        overlayHidden = hidden
        applyOverlayVisibility()
    }

    /// 页面通过 JSAPI 隐藏/恢复胶囊；主文档导航时自动恢复（见 didCommit）。
    /// 标题栏模式下顶栏（含胶囊）不允许页面隐藏，静默忽略
    private func setCapsuleHiddenByPage(_ hidden: Bool) {
        guard displayMode == .immersive else { return }
        guard hidden != capsuleHiddenByPage else { return }
        capsuleHiddenByPage = hidden
        applyOverlayVisibility()
    }

    private func applyOverlayVisibility() {
        let capsuleVisible = !overlayHidden && !capsuleHiddenByPage
        let backVisible = !overlayHidden

        rightControl.isUserInteractionEnabled = capsuleVisible
        backButton.isUserInteractionEnabled = backVisible

        UIView.animate(withDuration: 0.25) {
            let transform = self.overlayHidden ? CGAffineTransform(translationX: 0, y: -70) : .identity
            self.rightControl.transform = transform
            self.rightControl.alpha = capsuleVisible ? 1 : 0
            self.backButton.transform = transform
            self.backButton.alpha = backVisible ? 1 : 0
        }
    }

    private func setupOverlay() {
        progressView = UIProgressView(progressViewStyle: .bar)
        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.trackTintColor = .clear
        progressView.tintColor = UIColor(hex: appInfo?.themeColor ?? "") ?? .systemBlue
        progressView.isHidden = true
        view.addSubview(progressView)

        let controls: UIView
        if usesSystemTitleBar {
            let container = WebChromeControlContainer()
            container.accessibilityIdentifier = "runtime.floating-controls"
            nativeFloatingControls = container
            container.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(container)
            NSLayoutConstraint.activate([
                container.topAnchor.constraint(equalTo: view.topAnchor),
                container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                container.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 50),
            ])
            controls = container.controls
        } else { controls = view }

        // 右上角控件：沉浸 = 胶囊（更多 | 关闭）；标题栏 = 单个「更多」菜单按钮（「结束」移入展开面板）
        if displayMode == .immersive {
            let c = makeCapsule()
            capsule = c
            rightControl = c
        }
        else {
            let m = makeMenuButton()
            menuButton = m
            rightControl = m
        }
        controls.addSubview(rightControl)

        if nativeRoomInviteItem != nil {
            let invite = makeFloatingButton(icon: "person.badge.plus", pointSize: 17)
            invite.accessibilityLabel = "邀请好友"
            invite.accessibilityIdentifier = "runtime.invite-room"
            invite.addTarget(self, action: #selector(inviteToRoom), for: .touchUpInside)
            invite.isHidden = true
            controls.addSubview(invite)
            NSLayoutConstraint.activate([
                invite.trailingAnchor.constraint(equalTo: rightControl.leadingAnchor, constant: -8),
                invite.centerYAnchor.constraint(equalTo: rightControl.centerYAnchor),
                invite.widthAnchor.constraint(equalToConstant: 44),
                invite.heightAnchor.constraint(equalToConstant: 44),
            ])
            floatingRoomInviteButton = invite
        }

        backButton = makeFloatingButton(icon: "chevron.left", pointSize: 14)
        backButton.accessibilityLabel = "返回网页"
        backButton.accessibilityIdentifier = "runtime.back"
        backButton.isHidden = true
        backButton.addTarget(self, action: #selector(goBackTapped), for: .touchUpInside)
        controls.addSubview(backButton)

        // 两种形态都保留收起入口，沉浸模式使用悬浮按钮。
        do {
            let mb = makeFloatingButton(icon: "chevron.down", pointSize: 15)
            mb.accessibilityLabel = "收起应用"
            mb.accessibilityIdentifier = "runtime.minimize"
            mb.addTarget(self, action: #selector(minimizeTapped), for: .touchUpInside)
            minimizeButton = mb
            controls.addSubview(mb)
        }
        applyBarButtonStyles()

        // 标题栏模式下各浮层按钮恰好落在栏的 44pt 内容区内（6 + 32 + 6）
        rightControlTopConstraint = rightControl.topAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6)

        // 沉浸：进度条贴 safe-area 顶；标题栏：贴导航栏底（页面内容顶部）
        progressTopConstraint = titleBar.map { progressView.topAnchor.constraint(equalTo: $0.bottomAnchor) }
            ?? progressView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)

        let leading = usesSystemTitleBar ? view.safeAreaLayoutGuide.leadingAnchor : view.leadingAnchor
        let trailing = usesSystemTitleBar ? view.safeAreaLayoutGuide.trailingAnchor : view.trailingAnchor
        NSLayoutConstraint.activate([
            progressTopConstraint,
            progressView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            progressView.heightAnchor.constraint(equalToConstant: 2),

            rightControlTopConstraint,
            rightControl.trailingAnchor.constraint(equalTo: trailing, constant: -12),

            backButton.centerYAnchor.constraint(equalTo: rightControl.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: usesSystemTitleBar ? 44 : 32),
            backButton.heightAnchor.constraint(equalToConstant: usesSystemTitleBar ? 44 : 32),
        ])

        // 左侧始终可收起；有网页历史时，返回按钮出现在收起按钮旁。
        if let minimizeButton = minimizeButton {
            NSLayoutConstraint.activate([
                minimizeButton.centerYAnchor.constraint(equalTo: rightControl.centerYAnchor),
                minimizeButton.leadingAnchor.constraint(equalTo: leading, constant: 12),
                minimizeButton.widthAnchor.constraint(equalToConstant: usesSystemTitleBar ? 44 : 32),
                minimizeButton.heightAnchor.constraint(equalToConstant: usesSystemTitleBar ? 44 : 32),
                backButton.leadingAnchor.constraint(equalTo: minimizeButton.trailingAnchor, constant: 6),
            ])
        }
        else {
            backButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12).isActive = true
        }

        // 单菜单按钮无固有尺寸，显式给 32×32（胶囊自带 88×32）
        if let menuButton = menuButton {
            NSLayoutConstraint.activate([
                menuButton.widthAnchor.constraint(equalToConstant: usesSystemTitleBar ? 44 : 32),
                menuButton.heightAnchor.constraint(equalToConstant: usesSystemTitleBar ? 44 : 32),
            ])
        }

        if displayMode == .immersive, let capsule = capsule {
            // 胶囊可上下拖动，避免挡住网页右上角的操作按钮（标题栏模式固定在栏内）
            let pan = UIPanGestureRecognizer(target: self, action: #selector(capsulePanned(_:)))
            capsule.addGestureRecognizer(pan)
        }
    }

    /// 原生宿主在系统导航栏与悬浮系统按钮之间切换；兼容容器随顶栏状态调整配色。
    private func applyBarButtonStyles() {
        if usesSystemTitleBar {
            nativeFloatingControls?.isHidden = titleBarVisible
            nativeFloatingControls?.accessibilityElementsHidden = titleBarVisible
            nativeFloatingControls?.isUserInteractionEnabled = !titleBarVisible
            minimizeButton?.isHidden = titleBarVisible
            menuButton?.isHidden = titleBarVisible
            updateGameAppearance()
            updateHistoryControls()
            return
        }
        [backButton, minimizeButton, menuButton].compactMap { $0 }.forEach(styleBarButton)
    }

    private static func playGameID(at url: URL?) -> String? {
        guard let url, url.scheme == "https", url.host?.lowercased() == "play.yunle.fun",
              url.port == nil || url.port == 443 else { return nil }
        let path = url.pathComponents
        return path.count >= 3 && path[1] == "games" ? path[2] : nil
    }

    private func updateGameAppearance() {
        // The cabinet is always dark; match its WebKit scrim, controls and status bar.
        let cabinet = !titleBarVisible && Self.playGameID(at: webView?.url) == "pachinko"
        let appearance: UIUserInterfaceStyle = cabinet ? .dark : .unspecified
        if webView?.overrideUserInterfaceStyle != appearance { webView?.overrideUserInterfaceStyle = appearance }
        if nativeFloatingControls?.overrideUserInterfaceStyle != appearance { nativeFloatingControls?.overrideUserInterfaceStyle = appearance }
        let style: UIStatusBarStyle = cabinet ? .lightContent : .default
        if statusBarStyle != style {
            statusBarStyle = style
            setNeedsStatusBarAppearanceUpdate()
            navigationController?.setNeedsStatusBarAppearanceUpdate()
        }
    }

    private func styleBarButton(_ button: UIButton) {
        let floating = displayMode == .immersive || !titleBarVisible
        if floating {
            button.backgroundColor = UIColor.black.withAlphaComponent(0.45)
            button.layer.borderWidth = 0.5
            button.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
            button.tintColor = .white
        }
        else {
            button.backgroundColor = .clear
            button.layer.borderWidth = 0
            button.tintColor = barForegroundColor
        }
    }

    /// 标题栏显隐（仅标题栏模式生效，沉浸模式静默 no-op）。
    /// 隐藏后退化为沉浸姿态：网页铺满到屏顶、返回键与「更多」菜单按钮转悬浮材质，
    /// 菜单按钮固定悬浮于右上角作为退出锚点（关闭在其展开面板内，故不重置每文档、
    /// 会话内持久）。先同步定版面再动画，确保 getEnv() 立即读到最终的
    /// capsuleRect / safeAreaInsets。
    private func setTitleBarVisible(_ visible: Bool) {
        if usesSystemTitleBar {
            guard visible != titleBarVisible else { return }
            titleBarVisible = visible
            navigationController?.setNavigationBarHidden(!visible, animated: false)
            webViewTopConstraint.isActive = false
            webViewTopConstraint = webView.topAnchor.constraint(equalTo: visible ? view.safeAreaLayoutGuide.topAnchor : view.topAnchor)
            webViewTopConstraint.isActive = true
            applyBarButtonStyles()
            navigationController?.view.layoutIfNeeded()
            view.layoutIfNeeded()
            // The nested WebView can finish changing its frame after our layout callback.
            // Never keep the old navigation bar's clipping mask over full-screen content.
            layoutAppBars()
            return
        }
        guard displayMode == .titlebar, let bar = titleBar, visible != titleBarVisible else { return }
        titleBarVisible = visible

        webViewTopConstraint.isActive = false
        webViewTopConstraint = webView.topAnchor.constraint(
            equalTo: visible ? bar.bottomAnchor : view.topAnchor)
        webViewTopConstraint.isActive = true

        progressTopConstraint.isActive = false
        progressTopConstraint = progressView.topAnchor.constraint(
            equalTo: visible ? bar.bottomAnchor : view.safeAreaLayoutGuide.topAnchor)
        progressTopConstraint.isActive = true

        applyBarButtonStyles()
        view.layoutIfNeeded()

        UIView.animate(withDuration: 0.25) {
            bar.alpha = visible ? 1 : 0
            bar.transform = visible
                ? .identity
                : CGAffineTransform(translationX: 0, y: -bar.bounds.height)
        }
    }

    @objc private func capsulePanned(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            capsuleDragStartConstant = rightControlTopConstraint.constant
        case .changed:
            let translation = gesture.translation(in: view).y
            let maxConstant = view.bounds.height
                - view.safeAreaInsets.top - view.safeAreaInsets.bottom - 80
            rightControlTopConstraint.constant = min(max(capsuleDragStartConstant + translation, 6), maxConstant)
        default:
            break
        }
    }

    /// 原生宿主使用系统玻璃按钮；旧系统回退到自适应配色。
    private func makeFloatingButton(icon: String, pointSize: CGFloat) -> UIButton {
        if usesSystemTitleBar {
            var configuration: UIButton.Configuration
            if #available(iOS 26, *) { configuration = .glass() }
            else {
                configuration = .filled()
                configuration.baseBackgroundColor = .secondarySystemBackground
                configuration.baseForegroundColor = .label
            }
            configuration.image = UIImage(systemName: icon)
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
            configuration.cornerStyle = .capsule
            let button = UIButton(configuration: configuration)
            button.translatesAutoresizingMaskIntoConstraints = false
            return button
        }
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: icon, withConfiguration:
            UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)), for: .normal)
        button.tintColor = .white
        button.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        button.layer.cornerRadius = 16
        button.layer.borderWidth = 0.5
        button.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    /// 标题栏右上角单个「更多」菜单按钮（点开展开面板；材质由 styleBarButton 决定）
    private func makeMenuButton() -> UIButton {
        if usesSystemTitleBar {
            let button = makeFloatingButton(icon: "ellipsis", pointSize: 17)
            button.accessibilityIdentifier = "runtime.more"
            button.accessibilityLabel = "更多操作"
            button.addTarget(self, action: #selector(floatingMenuTapped), for: .touchUpInside)
            return button
        }
        let button = UIButton(type: .system)
        button.accessibilityLabel = "更多操作"
        button.setImage(UIImage(systemName: "ellipsis", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
        button.layer.cornerRadius = 16
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        return button
    }

    /// 仿微信小程序右上角胶囊按钮（悬浮于网页之上，暗色半透明）
    private func makeCapsule() -> UIView {
        let capsule = UIView()
        capsule.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        capsule.layer.cornerRadius = 16
        capsule.layer.borderWidth = 0.5
        capsule.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        capsule.translatesAutoresizingMaskIntoConstraints = false

        let moreButton = UIButton(type: .system)
        moreButton.accessibilityLabel = "更多操作"
        moreButton.setImage(UIImage(systemName: "ellipsis", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        moreButton.tintColor = .white
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        moreButton.translatesAutoresizingMaskIntoConstraints = false

        let divider = UIView()
        divider.backgroundColor = UIColor.white.withAlphaComponent(0.3)
        divider.translatesAutoresizingMaskIntoConstraints = false

        let closeButton = UIButton(type: .system)
        closeButton.accessibilityLabel = "结束应用"
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)), for: .normal)
        closeButton.tintColor = .white
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        capsule.addSubview(moreButton)
        capsule.addSubview(divider)
        capsule.addSubview(closeButton)

        NSLayoutConstraint.activate([
            capsule.widthAnchor.constraint(equalToConstant: 88),
            capsule.heightAnchor.constraint(equalToConstant: 32),

            moreButton.leadingAnchor.constraint(equalTo: capsule.leadingAnchor),
            moreButton.topAnchor.constraint(equalTo: capsule.topAnchor),
            moreButton.bottomAnchor.constraint(equalTo: capsule.bottomAnchor),
            moreButton.trailingAnchor.constraint(equalTo: divider.leadingAnchor),

            divider.centerXAnchor.constraint(equalTo: capsule.centerXAnchor),
            divider.centerYAnchor.constraint(equalTo: capsule.centerYAnchor),
            divider.widthAnchor.constraint(equalToConstant: 0.5),
            divider.heightAnchor.constraint(equalToConstant: 18),

            closeButton.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            closeButton.topAnchor.constraint(equalTo: capsule.topAnchor),
            closeButton.bottomAnchor.constraint(equalTo: capsule.bottomAnchor),
            closeButton.trailingAnchor.constraint(equalTo: capsule.trailingAnchor),
        ])

        return capsule
    }

    // MARK: - Actions

    @objc private func goBackTapped() {
        if webView.canGoBack {
            webView.goBack()
        }
    }

    /// 结束（彻底释放）：收起容器并通知插件层释放本会话，下次打开全新开始
    @objc private func closeTapped() {
        minimizePending = false
        if usesSystemNavigationBar, let onClose { onClose(); return }
        dismiss(animated: true)
        onClose?()
    }

    /// 最小化（压后台）：收起容器但插件层保活，重开同应用秒恢复（彻底释放走「结束」）
    @objc private func minimizeTapped() {
        if usesSystemNavigationBar {
            let container = navigationController ?? self
            guard !isBeingDismissed, !container.isBeingDismissed,
                  container.presentingViewController != nil else { return }
            minimizePending = false
            previewImage = ""
            (navigationController as? WebDismissTransitionPreparable)?.prepareDismissTransition()
            if let owner = navigationController?.presentingViewController {
                owner.dismiss(animated: true)
            } else {
                dismiss(animated: true)
            }
            onMinimize?()
            return
        }
        guard !minimizePending else { return }
        minimizePending = true
        minimizeGeneration += 1
        let generation = minimizeGeneration
        previewImage = ""
        let finish: (UIImage?) -> Void = { [weak self] image in
            guard let self, self.minimizePending, self.minimizeGeneration == generation else { return }
            self.minimizePending = false
            if let data = image?.jpegData(compressionQuality: 0.7) {
                self.previewImage = "data:image/jpeg;base64," + data.base64EncodedString()
            }
            self.dismiss(animated: true)
            self.onMinimize?()
        }
        guard webView.bounds.width > 0, webView.bounds.height > 0 else {
            finish(nil)
            return
        }
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        // Bound the bitmap to 480 physical pixels wide; keep it only in memory.
        config.snapshotWidth = NSNumber(value: Double(480 / max(traitCollection.displayScale, 1)))
        webView.takeSnapshot(with: config) { image, _ in finish(image) }
        // A failed/hung snapshot must never prevent the user from leaving the page.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { finish(nil) }
    }

    /// 点击标题栏应用名 → 打开站内详情页 sheet（不滚到评价区）
    @objc private func titleTapped() {
        guard showsApplicationDetails else { return }
        presentAppDetail(scrollToReviews: false)
    }

    /// Present native details without navigating the host or adding a cloud-app session.
    /// Dismissing releases the page returned by the native factory.
    private func presentAppDetail(scrollToReviews: Bool) {
        guard showsApplicationDetails, let info = appInfo else { return }
        let key = info.slug.isEmpty ? info.id : info.slug
        guard !key.isEmpty else { return }
        let pathAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        guard let encodedKey = key.addingPercentEncoding(withAllowedCharacters: pathAllowed) else { return }

        let detailVC: UIViewController
        if let factory = localPageFactory {
            detailVC = factory("/app/\(encodedKey)", "app-detail-sheet", scrollToReviews ? "reviews" : nil)
        } else {
            return
        }
        presentLocalPage(detailVC)
    }

    private func presentLocalPage(_ detailVC: UIViewController) {
        detailVC.modalPresentationStyle = .pageSheet
        if let presentation = detailVC.sheetPresentationController {
            presentation.detents = [.large()]
            presentation.prefersGrabberVisible = true
            if !usesSystemNavigationBar { presentation.preferredCornerRadius = 20 }
        }
        present(detailVC, animated: true)
    }

    /// 作者主页沿用独立 bundled sheet，避免改写底层主壳或云应用的路由栈。
    private func presentDeveloperProfile(_ developer: String) {
        let login = developer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !login.isEmpty else { return }
        let pathAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        guard let encodedLogin = login.addingPercentEncoding(withAllowedCharacters: pathAllowed) else { return }

        let profileVC: UIViewController
        if let factory = localPageFactory {
            profileVC = factory("/developer/\(encodedLogin)", "developer-sheet", nil)
        } else {
            return
        }
        profileVC.modalPresentationStyle = .pageSheet
        if let presentation = profileVC.sheetPresentationController {
            presentation.detents = [.large()]
            presentation.prefersGrabberVisible = true
            presentation.preferredCornerRadius = 20
        }
        present(profileVC, animated: true)
    }

    @objc private func moreTapped() {
        guard presentedViewController == nil else { return }
        if let factory = localMenuPageFactory {
            let menuID = UUID()
            guard let page = factory(webView.url ?? url, { [weak self] action in
                self?.performNativeMenuAction(action, menuID: menuID)
            }) else { return }
            nativeMenuID = menuID
            nativeMenuActionPending = false
            nativeMenuController = page.controller
            nativeMenuIsCurrent = page.isCurrent
            page.controller.modalPresentationStyle = .pageSheet
            if let presentation = page.controller.sheetPresentationController {
                presentation.detents = [.medium(), .large()]
                presentation.selectedDetentIdentifier = .large
                presentation.prefersGrabberVisible = true
                presentation.prefersScrollingExpandsWhenScrolledToEdge = true
            }
            present(page.controller, animated: true)
            return
        }
        let sheet = AppInfoSheetController()
        sheet.appInfo = appInfo
        sheet.currentURL = currentPublicURL
        sheet.onShare = { [weak self] in self?.shareCurrent() }
        sheet.onOpenSafari = { [weak self] in
            if let u = self?.webView.url ?? self?.url {
                UIApplication.shared.open(u)
            }
        }
        sheet.onCopyLink = { [weak self] in
            UIPasteboard.general.string = (self?.webView.url ?? self?.url)?.absoluteString
        }
        sheet.onReload = { [weak self] in self?.reloadWebPage() }
        sheet.onClose = { [weak self] in self?.closeTapped() }
        // 详情页 sheet 内不再显示「查看详情」评分行（避免循环再弹详情）
        sheet.showRatingRow = !isDetailSheet && showsApplicationDetails
        // 评分行点击：收起 more 面板后，把站内详情页以 sheet 盖在应用之上（定位到评价区）
        sheet.onDetail = { [weak self] in
            self?.presentAppDetail(scrollToReviews: true)
        }
        sheet.onAuthor = { [weak self] developer in
            self?.presentDeveloperProfile(developer)
        }

        if let presentation = sheet.sheetPresentationController {
            presentation.detents = [.medium()]
            presentation.prefersGrabberVisible = true
            presentation.preferredCornerRadius = 20
        }
        present(sheet, animated: true)
    }

    private var paperStarMenuOrigin: String? {
        guard hostsPaperStar, usesSystemTitleBar,
              let expected = gameLifecycleOrigin, let current = webView?.url,
              current.scheme == expected.scheme, current.host == expected.host,
              (current.port ?? (current.scheme == "https" ? 443 : 80)) == (expected.port ?? (expected.scheme == "https" ? 443 : 80)),
              current.user == nil, current.password == nil else { return nil }
        return String(expected.absoluteString.dropLast())
    }

    @objc private func floatingMenuTapped() {
        guard presentedViewController == nil else { return }
        guard paperStarMenuOrigin != nil else { moreTapped(); return }
        webView.evaluateJavaScript("!window.dispatchEvent(new Event('ylf:paper-star-menu', { cancelable: true }))") { [weak self] handled, _ in
            if handled as? Bool != true { self?.moreTapped() }
        }
    }

    private var nativeMenuIsCurrent: (() -> Bool)?

    private func performNativeMenuAction(_ action: WebAppMenuAction, menuID: UUID) {
        guard nativeMenuID == menuID, !nativeMenuActionPending,
              nativeMenuIsCurrent?() == true,
              let menu = nativeMenuController, presentedViewController === menu,
              !isBeingDismissed, !(navigationController ?? self).isBeingDismissed,
              !menu.isBeingDismissed else { return }
        nativeMenuActionPending = true
        // Sharing requires the sheet's dismissal to finish before presenting another controller.
        menu.dismiss(animated: true) { [weak self] in
            guard let self, self.nativeMenuID == menuID else { return }
            defer { self.nativeMenuID = nil; self.nativeMenuIsCurrent = nil }
            guard self.nativeMenuIsCurrent?() == true, !self.isBeingDismissed,
                  !(self.navigationController ?? self).isBeingDismissed,
                  self.presentingViewController != nil, self.viewIfLoaded?.window != nil,
                  self.presentedViewController == nil else { return }
            switch action {
            case .share: self.shareCurrent()
            case .copyLink: UIPasteboard.general.string = self.currentPublicURL?.absoluteString
            case .openBrowser:
                if let url = self.currentPublicURL { UIApplication.shared.open(url) }
            case .reload: self.reloadWebPage()
            case .end: self.closeTapped()
            }
        }
    }

    private func shareCurrent() {
        guard let u = currentPublicURL else { return }
        var items: [Any] = []
        if let name = appInfo?.name, !name.isEmpty {
            items.append("\(name) - 云乐坊")
        }
        items.append(u)
        let av = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = av.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        }
        present(av, animated: true)
    }

    @objc private func inviteToRoom() {
        guard presentedViewController == nil, let room = roomForInvitation?(),
              let picker = makeRoomInvitePicker?(room) else { return }
        picker.modalPresentationStyle = .pageSheet
        picker.sheetPresentationController?.prefersGrabberVisible = true
        present(picker, animated: true)
    }

    private var currentPublicURL: URL? {
        guard let current = webView?.url ?? url else { return nil }
        if let publicLinkURL { return publicLinkURL(current) }
        return current
    }

    deinit {
        rejectPendingAuthorizations("browser closed")
        progressObservation?.invalidate()
        canGoBackObservation?.invalidate()
        contentOffsetObservation?.invalidate()
        titleObservation?.invalidate()
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.configuration.userContentController
            .removeScriptMessageHandler(forName: "ylf", contentWorld: .page)
    }

    /// Resolve the one-time authorization code only within this WebView lifetime.
    @discardableResult
    func resolveAuthorization(
        requestId: String,
        result: [String: Any]?,
        error: String?
    ) -> Bool {
        guard let pending = pendingAuthorizations.removeValue(forKey: requestId) else {
            return false
        }
        pending.timeout.cancel()
        if systemExternalAuthorization?.requestId == requestId {
            systemAuthenticationSession?.cancel()
            systemAuthenticationSession = nil
            systemExternalAuthorization = nil
        }
        if let error = error, !error.isEmpty {
            pending.reply(nil, error)
        }
        else {
            pending.reply(result ?? [:], nil)
        }
        return true
    }

    @discardableResult
    private func beginExternalAuthorization(requestId: String) -> Bool {
        guard systemAuthenticationSession == nil,
              let pending = pendingAuthorizations[requestId],
              let request = NativeExternalAuthorizationProtocol.readRequest(pending.request)
        else {
            return false
        }

        let session = ASWebAuthenticationSession(
            url: request.url,
            callbackURLScheme: "yunlefun"
        ) { [weak self] callbackURL, error in
            DispatchQueue.main.async {
                guard let self = self,
                      self.systemExternalAuthorization?.requestId == requestId
                else {
                    return
                }
                self.systemAuthenticationSession = nil
                self.systemExternalAuthorization = nil
                if let callbackURL = callbackURL,
                   let status = NativeExternalAuthorizationProtocol.readCallback(
                       callbackURL,
                       expectedState: request.state) {
                    switch status {
                    case .success:
                        _ = self.resolveAuthorization(
                            requestId: requestId,
                            result: ["ok": true, "state": request.state],
                            error: nil)
                    case .denied:
                        _ = self.resolveAuthorization(
                            requestId: requestId,
                            result: nil,
                            error: "EXTERNAL_AUTH_DENIED")
                    case .error:
                        _ = self.resolveAuthorization(
                            requestId: requestId,
                            result: nil,
                            error: "EXTERNAL_AUTH_FAILED")
                    }
                }
                else {
                    let code = (error as? ASWebAuthenticationSessionError)?.code
                    _ = self.resolveAuthorization(
                        requestId: requestId,
                        result: nil,
                        error: code == .canceledLogin
                            ? "EXTERNAL_AUTH_CANCELLED"
                            : "EXTERNAL_AUTH_FAILED")
                }
            }
        }
        session.presentationContextProvider = self
        guard session.start() else {
            return false
        }

        pending.timeout.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            _ = self?.resolveAuthorization(
                requestId: requestId,
                result: nil,
                error: "EXTERNAL_AUTH_FAILED")
        }
        pendingAuthorizations[requestId] = PendingAuthorization(
            reply: pending.reply,
            timeout: timeout,
            request: pending.request,
            sourceOrigin: pending.sourceOrigin)
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.externalAuthorizationTimeoutSeconds,
            execute: timeout)
        systemExternalAuthorization = NativeExternalSystemAuthorization(
            requestId: requestId,
            state: request.state)
        systemAuthenticationSession = session
        return true
    }

    func cancelPendingAuthorizations() {
        overlayPresenter.cancel()
        rejectPendingAuthorizations("browser closed")
    }

    func notifyHostIdentityChanged() {
        webView?.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('ylf:host-identity-changed'));"
                + "window.dispatchEvent(new CustomEvent('ylf:identityChanged'))")
    }

    private func rejectPendingAuthorizations(_ reason: String) {
        webAuthorization?.cancel()
        systemAuthenticationSession?.cancel()
        systemAuthenticationSession = nil
        systemExternalAuthorization = nil
        let pending = pendingAuthorizations
        pendingAuthorizations.removeAll()
        pending.values.forEach {
            $0.timeout.cancel()
            $0.reply(nil, reason)
        }
    }
}

extension WebViewController: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor {
        view.window ?? ASPresentationAnchor()
    }
}

private struct NativeExternalSystemAuthorization {
    let requestId: String
    let state: String
}

private struct NativeExternalAuthorizationRequest {
    let url: URL
    let state: String
}

private enum NativeExternalAuthorizationStatus {
    case success
    case denied
    case error
}

private enum NativeExternalAuthorizationProtocol {
    private static let statePattern = try! NSRegularExpression(
        pattern: "^native_[A-Za-z0-9_-]{43}$")

    static func readRequest(_ input: [String: Any]) -> NativeExternalAuthorizationRequest? {
        guard let rawURL = input["url"] as? String,
              let state = input["state"] as? String,
              isState(state),
              var components = URLComponents(string: rawURL),
              components.scheme == "https",
              components.host?.lowercased() == "github.com",
              components.path == "/login/oauth/authorize",
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              components.queryItems?.filter({ $0.name == "state" }).map(\.value) == [state],
              let redirectItems = components.queryItems?
                  .filter({ $0.name == "redirect_uri" }),
              redirectItems.count == 1,
              let redirectURI = redirectItems[0].value,
              isAllowedRedirectURI(redirectURI)
        else {
            return nil
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        guard let url = components.url else { return nil }
        return NativeExternalAuthorizationRequest(url: url, state: state)
    }

    static func readCallback(
        _ callbackURL: URL,
        expectedState: String
    ) -> NativeExternalAuthorizationStatus? {
        guard isState(expectedState),
              let callback = URLComponents(
                  url: callbackURL,
                  resolvingAgainstBaseURL: false),
              callback.scheme == "yunlefun",
              callback.host == "auth",
              callback.path == "/external",
              callback.user == nil,
              callback.password == nil,
              callback.port == nil,
              callback.fragment == nil,
              let items = callback.queryItems,
              items.count == 2,
              Set(items.map(\.name)) == Set(["state", "status"]),
              items.first(where: { $0.name == "state" })?.value == expectedState,
              let status = items.first(where: { $0.name == "status" })?.value
        else {
            return nil
        }
        switch status {
        case "success": return .success
        case "denied": return .denied
        case "error": return .error
        default: return nil
        }
    }

    private static func isState(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return statePattern.firstMatch(in: value, range: range)?.range == range
    }

    private static func isAllowedRedirectURI(_ value: String) -> Bool {
        if value == "https://cms.yunle.fun/api/github/callback" {
            return true
        }
        #if DEBUG
        guard let url = URLComponents(string: value),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              ["localhost", "127.0.0.1"].contains(url.host?.lowercased() ?? ""),
              url.path == "/api/github/callback",
              url.user == nil,
              url.password == nil,
              url.fragment == nil
        else {
            return false
        }
        return true
        #else
        return false
        #endif
    }
}

// MARK: - 页面 JSAPI 分发与鉴权

/// JSAPI 权限级别
enum JSAPIAccess {
    /// 无害 UI 控制能力，对所有页面开放
    case open
    /// 敏感能力，仅授信 host（内置第一方域 + 宿主按应用追加）可调用
    case trusted
}

extension WebViewController: WKScriptMessageHandlerWithReply {
    /// 方法注册表：新增能力在这里登记权限级别，并在 handleJSAPI 加 case
    private static var jsapiRegistry: [String: JSAPIAccess] {
        [
            "canIUse": .open,
            "getEnv": .open,
            "setAppNavigation": .trusted,
            "setAppPanel": .trusted,
            "setCapsuleVisible": .open,
            "setTitleBarVisible": .open,
            "close": .open,
            "openPaperStarHostMenu": .open,
            "openAuthSession": .trusted,
            "authorizeWebsite": .trusted,
            "authorizeWebsitePKCE": .trusted,
            "haptic": .trusted,
            "setClipboard": .trusted,
        ]
    }

    /// 内置授信的第一方可注册域（子域自动匹配）
    private static var firstPartyHosts: [String] {
        ["yunle.fun", "yunyoujun.cn"]
    }

    /// 来源是否授信：要求 https（本机调试地址除外），且 host 命中授信域或其子域。
    /// 基于 WKSecurityOrigin 判定（由 WebKit 进程注入，页面脚本无法伪造），
    /// 每条消息独立评估，文档内导航后自动按新源重新判定
    private func isTrustedOrigin(_ origin: WKSecurityOrigin) -> Bool {
        let host = origin.host.lowercased()
        let isLocalDev = host == "localhost" || host == "127.0.0.1"
        guard origin.protocol == "https" || isLocalDev else { return false }

        let allowed = Self.firstPartyHosts + extraTrustedHosts.map { $0.lowercased() }
        return allowed.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func userContentController(
        _: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard message.frameInfo.isMainFrame else {
            replyHandler(nil, "forbidden: main frame only")
            return
        }
        guard let body = message.body as? [String: Any],
              let method = body["method"] as? String
        else {
            replyHandler(nil, "bad request: missing method")
            return
        }

        let trusted = isTrustedOrigin(message.frameInfo.securityOrigin)
        guard let access = Self.jsapiRegistry[method] else {
            replyHandler(nil, "unknown method: \(method)")
            return
        }
        guard access == .open || trusted else {
            replyHandler(nil, "permission denied: \(method) requires trusted host")
            return
        }
        handleJSAPI(
            method: method,
            params: body["params"] as? [String: Any] ?? [:],
            sourceOrigin: exactOrigin(message.frameInfo.securityOrigin),
            trusted: trusted,
            reply: replyHandler)
    }

    private func handleJSAPI(
        method: String,
        params: [String: Any],
        sourceOrigin: String?,
        trusted: Bool,
        reply: @escaping (Any?, String?) -> Void
    ) {
        switch method {
        case "canIUse":
            if let name = params["method"] as? String,
               ["setAppNavigation", "setAppPanel", "showActionSheet", "showConfirm"].contains(name) {
                return reply(trusted && supportsAppNavigation(from: sourceOrigin), nil)
            }
            if let name = params["method"] as? String, ["authorizeWebsite", "authorizeWebsitePKCE"].contains(name) {
                let compatible = (name == "authorizeWebsitePKCE") == (webAuthorization?.site.webClient != nil)
                return reply(trusted && compatible && webAuthorization?.permits(origin: sourceOrigin, document: currentDocumentURL, dataStore: websiteDataStore) == true, nil)
            }
            // 方法存在 + 当前来源有权调用，二合一应答，页面无需单独关心权限
            let access = Self.jsapiRegistry[params["method"] as? String ?? ""]
            reply(access == .open || (access == .trusted && trusted), nil)

        case "getEnv":
            // safeAreaInsets 取 webView 自身：沉浸模式与全屏等同；
            // 标题栏模式下视口从栏下开始，top 为 0，页面无需再避让状态栏
            reply([
                "platform": "ios",
                "appId": appInfo?.id ?? "",
                "displayMode": displayMode.rawValue,
                "trusted": trusted,
                "capabilities": nativeCapabilities(from: sourceOrigin, trusted: trusted),
                "capsuleVisible": !capsuleHiddenByPage,
                "paperStarMenuAvailable": paperStarMenuOrigin.map { $0 == sourceOrigin } ?? false,
                // 标题栏当前是否在显示（沉浸模式恒为 false：无标题栏）
                "titleBarVisible": displayMode == .titlebar && titleBarVisible,
                "safeAreaInsets": [
                    "top": webView.safeAreaInsets.top,
                    "bottom": webView.safeAreaInsets.bottom,
                    "left": webView.safeAreaInsets.left,
                    "right": webView.safeAreaInsets.right,
                ],
                "capsuleRect": capsuleRectInPage(),
            ], nil)

        case "setAppNavigation":
            guard let sourceOrigin, supportsAppNavigation(from: sourceOrigin) else {
                return reply(false, nil)
            }
            if params["configuration"] is NSNull {
                setAppControls(nil)
            } else {
                guard let value = params["configuration"] as? [String: Any],
                      let configuration = CloudAppNavigation(payload: value),
                      appBarLayout(configuration.bars).fits else {
                    return reply(false, nil)
                }
                setAppControls(configuration, origin: sourceOrigin)
            }
            reply(true, nil)

        case "setAppPanel":
            guard let sourceOrigin, supportsAppNavigation(from: sourceOrigin) else {
                return reply(false, nil)
            }
            if params["configuration"] is NSNull {
                removeAppPanel(animated: true)
            } else {
                guard let payload = params["configuration"] as? [String: Any],
                      let panel = CloudAppPanel(payload: payload),
                      panel.id == appControls?.configuration.selectedTab else { return reply(false, nil) }
                showAppPanel(panel, origin: sourceOrigin)
            }
            reply(true, nil)

        case "showActionSheet":
            guard trusted, let sourceOrigin, supportsAppNavigation(from: sourceOrigin),
                  let payload = params["configuration"] as? [String: Any],
                  let sheet = CloudAppActionSheet(payload: payload) else {
                return reply(nil, "unsupported")
            }
            if !overlayPresenter.presentActionSheet(sheet, from: self, reply: { reply($0, nil) }) {
                reply(nil, "busy")
            }

        case "showConfirm":
            guard trusted, let sourceOrigin, supportsAppNavigation(from: sourceOrigin),
                  let payload = params["configuration"] as? [String: Any],
                  let dialog = CloudAppConfirmDialog(payload: payload) else {
                return reply(nil, "unsupported")
            }
            if !overlayPresenter.presentConfirm(dialog, from: self, reply: { reply($0, nil) }) {
                reply(nil, "busy")
            }

        case "setCapsuleVisible":
            setCapsuleHiddenByPage(!(params["visible"] as? Bool ?? true))
            reply(nil, nil)

        case "setTitleBarVisible":
            if appControls != nil, params["visible"] as? Bool == false {
                return reply(nil, "Clear app navigation before hiding the title bar")
            }
            // 仅标题栏模式生效，沉浸模式 no-op 但照常 resolve（页面无需分支）
            setTitleBarVisible(params["visible"] as? Bool ?? true)
            reply(nil, nil)

        case "close":
            closeTapped()
            reply(nil, nil)

        case "openPaperStarHostMenu":
            // Limit this entry to the main frame of the registered Star Paper host.
            guard let origin = paperStarMenuOrigin, sourceOrigin == origin else {
                reply(nil, "Paper Star host menu unavailable")
                return
            }
            moreTapped()
            reply(nil, nil)

        case "authorizeWebsite", "authorizeWebsitePKCE":
            guard trusted, let webAuthorization, systemAuthenticationSession == nil,
                  webAuthorization.permits(origin: sourceOrigin, document: currentDocumentURL, dataStore: websiteDataStore)
            else { return reply("unavailable", nil) }
            let request = WebsitePKCE(site: webAuthorization.site, params: params)
            guard (method == "authorizeWebsitePKCE") == (request != nil) else { return reply("unavailable", nil) }
            webAuthorization.begin(from: self, webRequest: request) { reply($0, nil) }

        case "openAuthSession":
            guard webAuthorization?.isPending != true, let sourceOrigin = sourceOrigin else {
                reply(nil, "authorization broker unavailable")
                return
            }
            let requestId = UUID().uuidString.lowercased()
            let timeout = DispatchWorkItem { [weak self] in
                _ = self?.resolveAuthorization(
                    requestId: requestId,
                    result: nil,
                    error: "EXTERNAL_AUTH_FAILED")
            }
            pendingAuthorizations[requestId] = PendingAuthorization(
                reply: reply,
                timeout: timeout,
                request: params,
                sourceOrigin: sourceOrigin)
            guard beginExternalAuthorization(requestId: requestId) else {
                _ = resolveAuthorization(
                    requestId: requestId,
                    result: nil,
                    error: "EXTERNAL_AUTH_UNAVAILABLE")
                return
            }

        case "haptic":
            guard let style = params["style"] as? String else {
                reply(nil, "bad request: missing haptic style")
                return
            }
            switch style {
            case "light":
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case "medium":
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            case "heavy":
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            case "success":
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            default:
                reply(nil, "bad request: unsupported haptic style")
                return
            }
            reply(nil, nil)

        case "setClipboard":
            guard let text = params["text"] as? String else {
                reply(nil, "bad request: missing text")
                return
            }
            UIPasteboard.general.string = text
            reply(nil, nil)

        default:
            reply(nil, "unknown method: \(method)")
        }
    }

    /// 把 WebKit 提供的安全源转换为严格 origin；默认端口省略，与 URL.origin 对齐。
    private func exactOrigin(_ origin: WKSecurityOrigin) -> String? {
        let scheme = origin.protocol.lowercased()
        let host = origin.host.lowercased()
        guard !scheme.isEmpty, !host.isEmpty else { return nil }
        let port = origin.port
        let defaultPort = (scheme == "https" && port == 443)
            || (scheme == "http" && port == 80)
            || port == 0
        return "\(scheme)://\(host)\(defaultPort ? "" : ":\(port)")"
    }

    /// 胶囊在页面视口坐标系中的布局位置（pt == CSS px），供沉浸页面避让；
    /// 滚动隐藏只是平移动画，需剔除 transform 取回布局值。
    /// 标题栏模式下胶囊位于视口上方（y 为负），页面按矩形避让自然判定无重叠
    private func capsuleRectInPage() -> [String: CGFloat] {
        if usesSystemTitleBar {
            let control: UIView? = titleBarVisible ? navigationController?.navigationBar : rightControl
            view.layoutIfNeeded()
            var rect = control.map { $0.convert($0.bounds, to: webView) } ?? .zero
            if !titleBarVisible, let invite = floatingRoomInviteButton, !invite.isHidden {
                rect = rect.union(invite.convert(invite.bounds, to: webView))
            }
            return ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
        }
        var rect = rightControl.frame
        rect.origin.x -= rightControl.transform.tx
        rect.origin.y -= rightControl.transform.ty
        rect.origin.y -= webView.frame.minY
        return ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
    }

    private static let externalAuthorizationTimeoutSeconds: TimeInterval = 5 * 60
}

/// Groups native floating buttons without intercepting touches on the page between them.
private final class WebChromeControlContainer: UIView {
    private var effectView: UIVisualEffectView?
    var controls: UIView { effectView?.contentView ?? self }

    init() {
        super.init(frame: .zero)
        if #available(iOS 26, *) {
            let effect = UIGlassContainerEffect()
            effect.spacing = 8
            let effectView = UIVisualEffectView(effect: effect)
            effectView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(effectView)
            NSLayoutConstraint.activate([
                effectView.topAnchor.constraint(equalTo: topAnchor), effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
                effectView.leadingAnchor.constraint(equalTo: leadingAnchor), effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            self.effectView = effectView
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        var ancestor: UIView? = hit
        while let view = ancestor, view !== self {
            if view is UIControl { return hit }
            ancestor = view.superview
        }
        return nil
    }
}

/// WKUserContentController 会强持有 handler，经弱引用代理转发以打破循环引用
private class WeakScriptMessageHandler: NSObject, WKScriptMessageHandlerWithReply {
    private weak var delegate: WKScriptMessageHandlerWithReply?

    init(delegate: WKScriptMessageHandlerWithReply) {
        self.delegate = delegate
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard let delegate = delegate else {
            replyHandler(nil, "browser is gone")
            return
        }
        delegate.userContentController(userContentController, didReceive: message, replyHandler: replyHandler)
    }
}

private final class GameLifecycleMessageHandler: NSObject, WKScriptMessageHandler {
    private let receive: (WKScriptMessage) -> Void
    init(receive: @escaping (WKScriptMessage) -> Void) { self.receive = receive }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        receive(message)
    }
}

// MARK: - WKNavigationDelegate

extension WebViewController: WKNavigationDelegate {
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        overlayPresenter.cancel()
        setAppControls(nil)
        progressView.isHidden = true
        showLoadingFailure()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation _: WKNavigation!) {
        overlayPresenter.cancel()
        webAuthorization?.cancel()
        hideLoadingFailure()
        progressView.isHidden = launchLoadingView != nil
        progressView.setProgress(0, animated: false)
    }

    func webView(_ webView: WKWebView, didCommit _: WKNavigation!) {
        overlayPresenter.cancel()
        setAppControls(nil)
        // 胶囊隐藏仅对当前文档生效，跳转新页面自动恢复，避免页面把用户困在浏览器里
        setCapsuleHiddenByPage(false)
    }

    func webView(_ webView: WKWebView, didFinish _: WKNavigation!) {
        initialContentFailure = nil
        progressView.isHidden = true
        guard launchLoadingView != nil else { return }
        launchLoadingProgressView?.setProgress(1.0, animated: true)
        if onGameLifecycleMessage != nil {
            if gameDidReportReady {
                hideLaunchLoading(animated: true)
            } else {
                launchLoadingStatusLabel?.text = hostsPaperStar ? "正在展开星域…" : "正在准备游戏画面…"
                let dismissItem = DispatchWorkItem { [weak self] in
                    self?.hideLaunchLoading(animated: true)
                }
                launchLoadingDismissWorkItem = dismissItem
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: dismissItem)
            }
        } else {
            launchLoadingStatusLabel?.text = "即将进入…"
            let dismissItem = DispatchWorkItem { [weak self] in
                self?.hideLaunchLoading(animated: true)
            }
            launchLoadingDismissWorkItem = dismissItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: dismissItem)
            webView.evaluateJavaScript("requestAnimationFrame(() => requestAnimationFrame(() => true))") { [weak self] _, _ in
                self?.hideLaunchLoading(animated: true)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail _: WKNavigation!, withError error: Error) {
        progressView.isHidden = true
        logGameNavigationFailure(error)
        if (error as NSError).code != NSURLErrorCancelled, !retryInitialContent(webView) {
            showLoadingFailure()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        progressView.isHidden = true
        logGameNavigationFailure(error)
        if (error as NSError).code != NSURLErrorCancelled, !retryInitialContent(webView) {
            showLoadingFailure()
        }
    }

    private func logGameNavigationFailure(_ error: Error) {
        #if DEBUG
        guard onGameLifecycleMessage != nil, (error as NSError).code != NSURLErrorCancelled else { return }
        let failure = error as NSError
        NSLog("Native game navigation failed: %@ %ld", failure.domain, failure.code)
        #endif
    }

    @discardableResult
    private func retryInitialContent(_ webView: WKWebView) -> Bool {
        guard let retry = initialContentFailure else { return false }
        initialContentFailure = nil
        retry(webView)
        return true
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let targetURL = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        // mailto / tel / 第三方 App scheme 交给系统处理
        if let scheme = targetURL.scheme?.lowercased(),
           !["http", "https", "about", "blob", "data", "file"].contains(scheme) {
            UIApplication.shared.open(targetURL)
            decisionHandler(.cancel)
            return
        }

        // 用户点击的跨站外链（含 target=_blank 新窗口）→ 按设置打开
        let isNewWindow = navigationAction.targetFrame == nil
        let isUserClick = navigationAction.navigationType == .linkActivated
        let isMainFrame = isNewWindow || navigationAction.targetFrame?.isMainFrame == true
        if (isUserClick || isNewWindow), isMainFrame, isCrossSite(targetURL) {
            openExternalLink(targetURL)
            decisionHandler(.cancel)
            return
        }

        // 同站的 target=_blank 继续在当前 WebView 打开
        if isNewWindow {
            webView.load(URLRequest(url: targetURL))
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    /// 跨站外链按设置打开。已安装对应 App 的通用链接（如 B 站视频）优先唤起该 App
    private func openExternalLink(_ target: URL) {
        switch externalLinkBehavior {
        case .defaultBrowser:
            UIApplication.shared.open(target)
        case .safariView:
            UIApplication.shared.open(target, options: [.universalLinksOnly: true]) { [weak self] opened in
                guard !opened, let self else { return }
                // 沉浸视图之上弹系统浏览器视图，不跳出 App（与 @capacitor/browser 同为 SFSafariViewController）
                let safari = SFSafariViewController(url: target)
                safari.preferredControlTintColor = UIColor(hex: self.appInfo?.themeColor ?? "")
                // 面板等已占用 present 时叠在最上层，避免弹出被系统忽略
                var presenter: UIViewController = self
                while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
                    presenter = presented
                }
                presenter.present(safari, animated: true)
            }
        }
    }

    /// 与应用初始域名是否跨站（按可注册域比较，子域之间视为同站）
    private func isCrossSite(_ target: URL) -> Bool {
        guard let targetHost = target.host?.lowercased(),
              let appHost = url?.host?.lowercased()
        else { return false }
        return registrableDomain(of: targetHost) != registrableDomain(of: appHost)
    }

    /// 取主机的可注册域（如 example.com / example.com.cn）；
    /// 不引入完整 Public Suffix List，仅覆盖常见两段式后缀
    private func registrableDomain(of host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return host }
        let secondLevelSuffixes: Set<String> = [
            "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
            "co.uk", "org.uk", "co.jp", "com.hk", "com.tw", "com.au",
        ]
        let lastTwo = labels.suffix(2).joined(separator: ".")
        let count = secondLevelSuffixes.contains(lastTwo) ? 3 : 2
        return labels.suffix(count).joined(separator: ".")
    }
}

// MARK: - WKUIDelegate

extension WebViewController: WKUIDelegate {
    /// window.open 不经过 decidePolicyFor，未实现时 WebKit 直接丢弃新窗口请求；
    /// 按 target=_blank 链接同样的规则处理，不创建新 WebView
    func webView(
        _ webView: WKWebView,
        createWebViewWith _: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures _: WKWindowFeatures
    ) -> WKWebView? {
        guard let targetURL = navigationAction.request.url,
              let scheme = targetURL.scheme?.lowercased()
        else { return nil }
        if !["http", "https"].contains(scheme) {
            if !["about", "blob", "data", "file", "javascript"].contains(scheme) {
                UIApplication.shared.open(targetURL)
            }
            return nil
        }
        if isCrossSite(targetURL) {
            openExternalLink(targetURL)
        } else {
            webView.load(URLRequest(url: targetURL))
        }
        return nil
    }
}

// MARK: - 应用详情半屏面板（仿小程序「更多」面板）

private enum AppMenuAction: String {
    case details
    case share
    case copyLink = "copy_link"
    case openBrowser = "open_browser"
    case reload
    case end

    var title: String {
        switch self {
        case .details: return "查看详情与评价"
        case .share: return "分享"
        case .copyLink: return "复制链接"
        case .openBrowser: return "在 Safari 中打开"
        case .reload: return "刷新"
        case .end: return "结束"
        }
    }

    var systemImage: String {
        switch self {
        case .details: return "info.circle"
        case .share: return "square.and.arrow.up"
        case .copyLink: return "link"
        case .openBrowser: return "safari"
        case .reload: return "arrow.clockwise"
        case .end: return "xmark"
        }
    }

    var isDestructive: Bool { self == .end }
}

class AppInfoSheetController: UIViewController {
    var appInfo: WebAppInfo?
    var currentURL: URL?
    var onShare: (() -> Void)?
    var onCopyLink: (() -> Void)?
    var onOpenSafari: (() -> Void)?
    var onReload: (() -> Void)?
    var onClose: (() -> Void)?
    var onDetail: (() -> Void)?
    var onAuthor: ((String) -> Void)?
    private var iconLoader: BoundedHTTPSImageLoader?
    /// 是否显示评分行（= 查看详情入口）；详情页 sheet 内隐藏，避免循环再弹详情
    var showRatingRow = true

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            // page sheet 的 grabber 不占 safe-area，顶部留出独立空间，避免身份标题被遮挡。
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 32),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
        ])

        stack.addArrangedSubview(makeHeader())
        stack.setCustomSpacing(4, after: stack.arrangedSubviews.last!)

        // 评分是独立操作，不挤占图标右侧的应用身份区。
        if let ratingView = showRatingRow ? makeRatingView() : nil {
            stack.addArrangedSubview(ratingView)
            stack.setCustomSpacing(12, after: ratingView)
        }

        if let desc = appInfo?.description, !desc.isEmpty {
            let descLabel = UILabel()
            descLabel.text = desc
            descLabel.font = scaledFont(size: 13, textStyle: .footnote)
            descLabel.adjustsFontForContentSizeCategory = true
            descLabel.textColor = .secondaryLabel
            descLabel.numberOfLines = 2
            stack.addArrangedSubview(descLabel)
            stack.setCustomSpacing(14, after: descLabel)
        }

        let divider = UIView()
        divider.backgroundColor = .separator
        divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        stack.addArrangedSubview(divider)
        stack.setCustomSpacing(6, after: divider)

        // 操作行
        stack.addArrangedSubview(makeActionRow(.share) { [weak self] in
            self?.dismissThen { self?.onShare?() }
        })
        stack.addArrangedSubview(makeActionRow(.copyLink) { [weak self] in
            self?.dismissThen { self?.onCopyLink?() }
        })
        stack.addArrangedSubview(makeActionRow(.openBrowser) { [weak self] in
            self?.dismissThen { self?.onOpenSafari?() }
        })
        stack.addArrangedSubview(makeActionRow(.reload) { [weak self] in
            self?.dismissThen { self?.onReload?() }
        })

        // 「结束」彻底释放会话（左上角是「最小化」压后台保活，此处才是真正关闭）
        let exitDivider = UIView()
        exitDivider.backgroundColor = .separator
        exitDivider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        stack.addArrangedSubview(exitDivider)
        stack.setCustomSpacing(6, after: exitDivider)

        stack.addArrangedSubview(makeActionRow(.end) { [weak self] in
            self?.dismissThen { self?.onClose?() }
        })
    }

    private func dismissThen(_ action: @escaping () -> Void) {
        // 分享/Safari 由父控制器 present，先收起本面板
        dismiss(animated: true, completion: action)
    }

    // MARK: 头部：应用身份

    private func makeHeader() -> UIView {
        let container = UIView()

        // 图标：受限 HTTPS logo 优先；未配置时使用可信目录里的 emoji 身份，最后回退名称首字。
        let iconView = UIView()
        iconView.layer.cornerRadius = 12
        iconView.clipsToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.backgroundColor = UIColor(hex: appInfo?.themeColor ?? "") ?? .systemBlue
        let appName = appInfo?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        iconView.isAccessibilityElement = true
        iconView.accessibilityLabel = "\(appName.isEmpty ? "应用" : appName)图标"

        let initialLabel = UILabel()
        let trustedEmoji = appInfo?.emoji.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        initialLabel.text = !trustedEmoji.isEmpty
            ? trustedEmoji
            : (appName.isEmpty ? "Y" : String(appName.prefix(1)))
        initialLabel.font = !trustedEmoji.isEmpty
            ? .systemFont(ofSize: 27)
            : .systemFont(ofSize: 22, weight: .semibold)
        initialLabel.textColor = iconView.backgroundColor?.isLight == true ? .black : .white
        initialLabel.isAccessibilityElement = false
        initialLabel.translatesAutoresizingMaskIntoConstraints = false
        iconView.addSubview(initialLabel)
        NSLayoutConstraint.activate([
            initialLabel.centerXAnchor.constraint(equalTo: iconView.centerXAnchor),
            initialLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
        ])

        if let logo = appInfo?.logo,
           let logoURL = URL(string: logo),
           logoURL.scheme?.lowercased() == "https",
           !logo.isEmpty {
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFill
            imageView.isAccessibilityElement = false
            imageView.translatesAutoresizingMaskIntoConstraints = false
            iconView.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: iconView.topAnchor),
                imageView.bottomAnchor.constraint(equalTo: iconView.bottomAnchor),
                imageView.leadingAnchor.constraint(equalTo: iconView.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: iconView.trailingAnchor),
            ])
            let loader = BoundedHTTPSImageLoader(maximumBytes: 2_000_000) { [weak self] data in
                guard let data, let image = AuthorizationImageDecoder.decode(data) else {
                    self?.iconLoader = nil
                    return
                }
                DispatchQueue.main.async {
                    imageView.image = image
                    initialLabel.isHidden = true
                    self?.iconLoader = nil
                }
            }
            iconLoader = loader
            loader.start(url: logoURL)
        }
        let nameLabel = UILabel()
        nameLabel.text = appInfo?.name.isEmpty == false ? appInfo?.name : (currentURL?.host ?? "")
        nameLabel.font = scaledFont(size: 17, weight: .semibold, textStyle: .headline)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.numberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.accessibilityTraits.insert(.header)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let originView = makeOriginView()

        let developer = appInfo?.developer.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let developerName = appInfo?.developerName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let authorDisplayName = developerName.isEmpty ? developer : developerName
        let authorControl = ExpandedHitButton(type: .system)
        var authorConfiguration = UIButton.Configuration.plain()
        authorConfiguration.title = authorDisplayName
        authorConfiguration.image = UIImage(systemName: "chevron.right", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        authorConfiguration.imagePlacement = .trailing
        authorConfiguration.imagePadding = 4
        authorConfiguration.contentInsets = .zero
        authorConfiguration.baseForegroundColor = .secondaryLabel
        authorConfiguration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak self] attributes in
            var transformed = attributes
            transformed.font = self?.scaledFont(size: 13, textStyle: .footnote)
                ?? UIFont.preferredFont(forTextStyle: .footnote)
            return transformed
        }
        authorControl.configuration = authorConfiguration
        authorControl.titleLabel?.adjustsFontForContentSizeCategory = true
        authorControl.titleLabel?.lineBreakMode = .byTruncatingTail
        authorControl.contentHorizontalAlignment = .leading
        if !developer.isEmpty {
            authorControl.accessibilityLabel = authorDisplayName == developer
                ? "作者 \(developer)"
                : "作者 \(authorDisplayName)，账号 \(developer)"
        }
        authorControl.accessibilityHint = developer.isEmpty ? nil : "查看作者主页"
        authorControl.addAction(UIAction { [weak self] _ in
            self?.dismissThen { self?.onAuthor?(developer) }
        }, for: .touchUpInside)

        let textStack = UIStackView(
            arrangedSubviews: [nameLabel, originView, developer.isEmpty ? nil : authorControl].compactMap { $0 })
        textStack.axis = .vertical
        textStack.spacing = 0
        textStack.alignment = .fill
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setCustomSpacing(3, after: nameLabel)
        if let originView {
            textStack.setCustomSpacing(4, after: originView)
        }

        container.addSubview(iconView)
        container.addSubview(textStack)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 52),
            iconView.heightAnchor.constraint(equalToConstant: 52),
            iconView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            iconView.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor),
            iconView.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            // 上下边明确绑定，Header 会随 Dynamic Type 增高，不再把域名/类别压进评分行。
            textStack.topAnchor.constraint(equalTo: container.topAnchor),
            textStack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            container.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
        ])

        return container
    }

    private func makeOriginView() -> UIView? {
        guard let url = currentURL,
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased()
        else { return nil }

        let port = url.port.map { ":\($0)" } ?? ""
        let lock = UIImageView(image: UIImage(
            systemName: "lock.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .medium)))
        lock.tintColor = .secondaryLabel
        lock.contentMode = .scaleAspectFit
        lock.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            lock.widthAnchor.constraint(equalToConstant: 12),
            lock.heightAnchor.constraint(equalToConstant: 12),
        ])

        let label = UILabel()
        label.text = "\(scheme)://\(host)\(port)"
        label.font = scaledFont(size: 12, textStyle: .caption1)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.lineBreakMode = .byTruncatingTail

        let row = UIStackView(arrangedSubviews: [lock, label])
        row.axis = .horizontal
        row.spacing = 4
        row.alignment = .center
        row.isAccessibilityElement = true
        row.accessibilityLabel = "已验证应用域名 \(label.text ?? "")"
        lock.isAccessibilityElement = false
        label.isAccessibilityElement = false
        return row
    }

    /// 评分行：整行可点击，跳转站内详情页（含评价区）
    private func makeRatingView() -> UIView? {
        guard let info = appInfo, !info.id.isEmpty else { return nil }

        let rating = info.rating
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 2
        stack.alignment = .center
        stack.isUserInteractionEnabled = false

        if rating > 0 {
            let starConfig = UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            let fullStars = Int(rating)
            let hasHalf = rating - Double(fullStars) >= 0.5

            for i in 0..<5 {
                let star = UIImageView()
                star.tintColor = .systemOrange
                star.contentMode = .scaleAspectFit
                // 固定尺寸，避免被 StackView 拉伸变形
                star.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    star.widthAnchor.constraint(equalToConstant: 14),
                    star.heightAnchor.constraint(equalToConstant: 14),
                ])
                if i < fullStars {
                    star.image = UIImage(systemName: "star.fill", withConfiguration: starConfig)
                }
                else if i == fullStars && hasHalf {
                    star.image = UIImage(systemName: "star.leadinghalf.filled", withConfiguration: starConfig)
                }
                else {
                    star.image = UIImage(systemName: "star", withConfiguration: starConfig)
                }
                stack.addArrangedSubview(star)
            }

            let scoreLabel = UILabel()
            scoreLabel.text = String(format: rating.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f" : "%.1f", rating)
            scoreLabel.font = scaledFont(size: 12, weight: .medium, textStyle: .caption1)
            scoreLabel.adjustsFontForContentSizeCategory = true
            scoreLabel.textColor = .secondaryLabel
            stack.addArrangedSubview(scoreLabel)
            stack.setCustomSpacing(5, after: stack.arrangedSubviews[4])
        }

        // 评价数 / 引导文案
        let countLabel = UILabel()
        countLabel.font = scaledFont(size: 12, textStyle: .caption1)
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = .secondaryLabel
        countLabel.numberOfLines = 1
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if info.ratingCount > 0 {
            countLabel.text = rating > 0 ? "· 共 \(info.ratingCount) 条评价" : "共 \(info.ratingCount) 条评价"
        }
        else if info.ratingCount == 0 {
            countLabel.text = "暂无评价，去写第一条"
        }
        else {
            countLabel.text = rating > 0 ? "· 查看评价" : "查看评价"
        }
        stack.addArrangedSubview(countLabel)
        if stack.arrangedSubviews.count > 1 {
            stack.setCustomSpacing(4, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
        }

        let chevron = UIImageView(image: UIImage(systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)))
        chevron.tintColor = .tertiaryLabel
        chevron.contentMode = .scaleAspectFit
        stack.addArrangedSubview(chevron)
        stack.setCustomSpacing(3, after: countLabel)

        // 包一层 control 作为点击热区
        let control = ActionRowControl()
        control.rowAction = { [weak self] in
            self?.dismiss(animated: true) { self?.onDetail?() }
        }
        control.accessibilityIdentifier = AppMenuAction.details.rawValue
        let ratingAccessibility = rating > 0 ? "评分 \(String(format: "%.1f", rating))" : "暂无评分"
        let countAccessibility = info.ratingCount > 0 ? "共 \(info.ratingCount) 条评价" : "暂无评价"
        control.accessibilityLabel = "\(ratingAccessibility)，\(countAccessibility)"
        control.accessibilityHint = AppMenuAction.details.title
        stack.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(stack)
        control.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: control.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: control.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: control.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: control.bottomAnchor, constant: -10),
            control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])

        return control
    }

    // MARK: 操作行

    private func makeActionRow(_ menuAction: AppMenuAction, action: @escaping () -> Void) -> UIView {
        let control = ActionRowControl()
        control.rowAction = action
        control.accessibilityIdentifier = menuAction.rawValue
        control.accessibilityLabel = menuAction.title
        control.translatesAutoresizingMaskIntoConstraints = false

        // 固定宽度图标列：各 SF Symbol 字形宽度不一，统一居中到 24pt 列内，保证各行标题左缘对齐
        let iconView = UIImageView(image: UIImage(systemName: menuAction.systemImage, withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)))
        iconView.tintColor = menuAction.isDestructive ? .systemRed : .label
        iconView.contentMode = .center
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = menuAction.title
        label.font = scaledFont(size: 15, textStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = menuAction.isDestructive ? .systemRed : .label
        label.translatesAutoresizingMaskIntoConstraints = false

        control.addSubview(iconView)
        control.addSubview(label)

        NSLayoutConstraint.activate([
            control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

            iconView.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 4),
            iconView.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),

            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            label.topAnchor.constraint(greaterThanOrEqualTo: control.topAnchor, constant: 8),
            label.bottomAnchor.constraint(lessThanOrEqualTo: control.bottomAnchor, constant: -8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: control.trailingAnchor, constant: -4),
        ])

        return control
    }

    private func scaledFont(
        size: CGFloat,
        weight: UIFont.Weight = .regular,
        textStyle: UIFont.TextStyle
    ) -> UIFont {
        UIFontMetrics(forTextStyle: textStyle).scaledFont(
            for: .systemFont(ofSize: size, weight: weight))
    }
}

/// 原生按钮保留操作行闭包，同时向 VoiceOver 和系统自动化暴露按钮语义。
class ActionRowControl: UIButton {
    var rowAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits.insert(.button)
        addTarget(self, action: #selector(fire), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.5 : 1 }
    }

    @objc private func fire() {
        rowAction?()
    }
}

/// 维持紧凑视觉行高，同时将作者入口的实际触控区域扩展到至少 44pt。
private final class ExpandedHitButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let verticalExpansion = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: 0, dy: -verticalExpansion).contains(point)
    }
}

// MARK: - UIColor hex extension

extension UIColor {
    /// sRGB 近似相对亮度 > 0.6 视为浅色（其上前景应用深色文字 / 状态栏深色内容）
    var isLight: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return true }
        return 0.299 * r + 0.587 * g + 0.114 * b > 0.6
    }

    convenience init?(hex: String) {
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        guard !clean.isEmpty, Scanner(string: clean).scanHexInt64(&value) else { return nil }
        let a, r, g, b: UInt64
        switch clean.count {
        case 3:
            (a, r, g, b) = (255, (value >> 8) * 17, (value >> 4 & 0xF) * 17, (value & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, value >> 16, value >> 8 & 0xFF, value & 0xFF)
        case 8:
            (a, r, g, b) = (value >> 24, value >> 16 & 0xFF, value >> 8 & 0xFF, value & 0xFF)
        default:
            return nil
        }
        self.init(
            red: CGFloat(r) / 255,
            green: CGFloat(g) / 255,
            blue: CGFloat(b) / 255,
            alpha: CGFloat(a) / 255
        )
    }
}
