import SwiftUI
import AppIntents
import CoreSpotlight
import UniformTypeIdentifiers

enum SpotlightSearch {
    static let identifier = "fun.yunle.apps.search"

    static func item() -> CSSearchableItem {
        // Only advertise the search action. The catalog and account stay inside the app.
        let attributes = CSSearchableItemAttributeSet(contentType: .item)
        attributes.title = "搜索云应用"
        attributes.keywords = ["云乐坊", "工坊", "云居"]
        return CSSearchableItem(uniqueIdentifier: identifier, domainIdentifier: "actions", attributeSet: attributes)
    }

    static func route(for activity: NSUserActivity) -> URL? {
        guard activity.activityType == CSSearchableItemActionType,
              activity.userInfo?[CSSearchableItemActivityIdentifier] as? String == identifier else { return nil }
        return URL(string: "yunlefun://search")
    }
}

@MainActor
final class SearchRequest: ObservableObject {
    static let shared = SearchRequest()
    @Published var presented = false
}

struct SearchYunleIntent: AppIntent {
    static var title: LocalizedStringResource = "搜索云应用"
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        SearchRequest.shared.presented = true
        return .result()
    }
}

struct YunleShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SearchYunleIntent(), phrases: ["在 \(.applicationName) 搜索云应用"],
                    shortTitle: "搜索云应用", systemImageName: "magnifyingglass")
    }
}

private struct SearchSheet: View {
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HomeResults(query: query)
                .navigationTitle("搜索")
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索应用、游戏、用户和功能")
                .modifier(HomeSearchSuggestions(query: $query))
                .toolbar { Button("完成") { dismiss() } }
        }
    }
}

private struct HomeRouteKey: EnvironmentKey {
    static let defaultValue: (HomeRoute) -> Void = { _ in }
}

extension EnvironmentValues {
    var openHomeRoute: (HomeRoute) -> Void {
        get { self[HomeRouteKey.self] }
        set { self[HomeRouteKey.self] = newValue }
    }
}

/// Wait for the current presentation to close before opening login or another sheet.
private struct HomeRouting: ViewModifier {
    let handleLink: (URL) -> Void
    let addApp: () -> Void
    let create: (String?) -> Void
    let openCloudApplication: (CloudApplicationLaunchIntent) -> Void
    @EnvironmentObject private var games: NativeGameCatalogStore
    @EnvironmentObject private var library: HomeLibrary
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.homeGameLaunch) private var launch
    @ObservedObject private var search = SearchRequest.shared
    @State private var feature: HomeFeature?
    @State private var scanning = false
    @State private var detail: NativeGame?
    @State private var next: HomeRoute?
    @State private var unavailable = false

    func body(content: Content) -> some View {
        content
            .environment(\.openHomeRoute, open)
            .sheet(isPresented: $search.presented, onDismiss: resume) {
                SearchSheet()
                    .id(accounts.identityGeneration)
                    .environment(\.openHomeRoute, { next = $0; search.presented = false })
                    .environment(\.homeGameLaunch, { game, mode in
                        next = .game(game.gameId, mode: mode.id)
                        search.presented = false
                    })
            }
            .fullScreenCover(isPresented: $scanning, onDismiss: resume) {
                QRScannerView(purpose: .general, onRoom: { next = .link($0.url); scanning = false },
                              onRoute: { next = $0; scanning = false })
            }
            .sheet(item: $feature, onDismiss: resume) { value in
                if value == .join {
                    GameRoomJoinView { next = .link($0.url) }
                } else {
                    NavigationStack {
                        Group {
                            switch value {
                            case .friends: AddFriendView()
                            case .sync: HomeSyncSettingsView()
                            case .settings: SettingsView()
                            case .controls: GameInteractionSettingsView()
                            case .history: BrowsingHistoryView(history: library.browsingHistory)
                            default: EmptyView()
                            }
                        }
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { feature = nil } } }
                    }
                }
            }
            .sheet(item: $detail, onDismiss: resume) { game in
                GameDetailSheet(game: game, isRestoring: accounts.isRestoring) { mode in
                    next = .game(game.gameId, mode: mode.id)
                }
            }
            .alert("暂时无法打开这个游戏或玩法", isPresented: $unavailable) { Button("好") {} }
            .onChange(of: accounts.identityGeneration) { _ in
                next = nil; scanning = false; feature = nil; detail = nil
            }
    }

    private func resume() {
        let route = next
        next = nil
        if let route { open(route) }
    }

    private func open(_ route: HomeRoute) {
        switch route {
        case .feature(.scan): scanning = true
        case .feature(.apps): addApp()
        case .feature(.create): create(nil)
        case .feature(.search): SearchRequest.shared.presented = true
        case .feature(let value): feature = value
        case .applicationLaunch(let intent): openCloudApplication(intent)
        case .link(let url): handleLink(url)
        case .game(let id, let modeID):
            guard let game = games.game(id: id) else { unavailable = true; return }
            guard let modeID else { detail = game; return }
            guard let mode = game.availableModes.first(where: { $0.id == modeID }) else { unavailable = true; return }
            if mode.id == "online" { create(id) } else { launch(game, mode) }
        }
    }
}

struct AppRootView: View {
    @State private var selectedTab = AppTab.home
    @State private var discoveryPath = NavigationPath()
    @State private var workshopPath = NavigationPath()
    @State private var supportLink: SupportLink?
    @StateObject private var feedbackLogin = FeedbackLoginCoordinator()
    @StateObject private var screenshotFeedback = ScreenshotFeedbackCoordinator()
    @StateObject private var gameLogin = NativeGameLoginCoordinator()
    @State private var deferredGameLaunch = NativeGameDeferredLaunchCoordinator()
    @State private var awaitingGamePresentationDismissal = false
    @State private var gameResourcePreparation: NativeGameResourcePreparation?
    @State private var roomCreation: RoomCreationPresentation?
    @State private var createdRoom: (NativeGameRoomIntent, AccountRequestBoundary)?
    private struct RoomCreationPresentation: Identifiable {
        let id = UUID()
        let boundary: AccountRequestBoundary
        let gameID: String?
    }
    @AppStorage(ScreenshotFeedbackPromptState.preferenceKey) private var screenshotFeedbackEnabled = true
    @EnvironmentObject private var catalog: CatalogStore
    @EnvironmentObject private var library: HomeLibrary
    @EnvironmentObject private var runtime: NativeWebRuntime
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.diagnosticLogStore) private var injectedDiagnostics
    @EnvironmentObject private var games: NativeGameCatalogStore
    private var diagnostics: DiagnosticLogStore { injectedDiagnostics ?? Self.fallbackDiagnostics }
    @MainActor private static let fallbackDiagnostics = DiagnosticLogStore(deferDiskWrites: true)
    @EnvironmentObject private var gameHistory: NativeGameHistoryStore
    @ObservedObject private var inviteAlerts = InviteAlerts.shared
    @StateObject private var badges = SocialBadges()
    @Environment(\.scenePhase) private var socialPhase
    @EnvironmentObject private var gameRooms: NativeGameRoomStore
    @EnvironmentObject private var gameResources: NativeGameResourceCache

    var body: some View {
        tabs
            .environmentObject(badges)
            .task(id: "\(socialPhase)-\(accounts.identityGeneration)-\(accounts.isRestoring)-\(accounts.user?.isUsable == true)") {
                if socialPhase == .active { await inviteAlerts.activate(accounts) }
            }
            .onChange(of: inviteAlerts.refreshID) { _ in Task { await badges.refresh(accounts, service: runtime.roomInviteService) } }
            .sheet(isPresented: $inviteAlerts.openInbox) {
                NavigationStack {
                    Group {
                        if accounts.user?.isUsable == true {
                            RoomInviteInbox(accounts: accounts, service: runtime.roomInviteService)
                                .environmentObject(badges).id(accounts.identityGeneration)
                                .environment(\.requestGameRoom, { room in
                                    inviteAlerts.openInbox = false
                                    requestGameLaunch(.room(room))
                                })
                        } else {
                            Text("请先在「我」中登录以查看邀请。")
                        }
                    }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { inviteAlerts.openInbox = false } } }
                }
            }
            .task(id: "\(accounts.identityGeneration)-\(socialPhase)-\(accounts.user?.isUsable == true)") {
                badges.select(accounts.user?.id)
                guard socialPhase == .active, accounts.user?.isUsable == true else { return }
                while !Task.isCancelled {
                    await badges.refresh(accounts, service: runtime.roomInviteService)
                    do { try await Task.sleep(nanoseconds: 90_000_000_000) } catch { return }
                }
            }
            .task(id: "\(accounts.identityGeneration)-\(socialPhase)-\(accounts.user?.isUsable == true)-\(gameRooms.continuation?.id ?? "")") {
                guard socialPhase == .active, let room = gameRooms.continuation,
                      NativeGameHostEnvironment.previewOrigin == nil else { return }
                let access = AccountRequestAccess<NativeRoomCreationError>(accounts: accounts)
                let available = try? await access.perform(boundary: access.boundary) { identity in
                    try await NativeRoomCreationService().available(room, identity: identity)
                }
                if available == false, gameRooms.continuation == room { gameRooms.clear() }
            }
            .modifier(HomeRouting(handleLink: handleLink, addApp: { selectedTab = .workshop },
                                  create: { requestGameLaunch(.createRoom(gameID: $0)) },
                                  openCloudApplication: launchCloudApplication))
            .environment(\.screenshotFeedbackCoordinator, screenshotFeedback)
            .environment(\.homeGameLaunch, { game, mode in requestGameLaunch(.game(game, mode)) })
            .environment(\.requestGameRoom, { room in requestGameLaunch(.room(room)) })
            .environment(\.requestFeedbackLogin, { text in
                feedbackLogin.begin(text: text, origin: accountBoundary, isRestoring: accounts.isRestoring)
            })
            .background(EmptyView().sheet(item: Binding(get: { gameLogin.login }, set: { if $0 == nil { gameLogin.presentationEnded() } }),
                                         onDismiss: finishGameLogin) { intent in
                LoginView(continuationMessage: gameLoginMessage(for: intent.action),
                          continuation: intent.continuation,
                          onCommitted: { proof in
                    gameLogin.committed(proof, current: accountBoundary, isUsable: accounts.user?.isUsable == true,
                                        proofIsCurrent: accounts.isCurrent(proof))
                }, onCancelled: { gameLogin.cancel() })
                .environmentObject(accounts)
                .onAppear { gameLogin.didPresent(intent.id) }
            })
            .background(RuntimePresentationAnchor(runtime: runtime, catalog: catalog, library: library).frame(width: 0, height: 0))
            .background(ScreenshotFeedbackAnchor(coordinator: screenshotFeedback, enabled: screenshotFeedbackEnabled,
                logs: diagnostics, accounts: accounts, requestLogin: { [feedbackLogin, accounts] text in
                    feedbackLogin.begin(text: text, origin: .init(uid: accounts.user?.id, generation: accounts.identityGeneration),
                                        isRestoring: accounts.isRestoring)
                }).frame(width: 0, height: 0))
            .sheet(item: $supportLink) { link in
                if accountRestorationInProgress {
                    ProgressView("正在恢复账号")
                } else if case .roadmap(let url) = link {
                    SupportWebsiteView(accounts: accounts, url: url)
                } else {
                    NavigationStack {
                        SupportCenterView(logs: diagnostics, accounts: accounts, entry: link)
                    }
                }
            }
            .onOpenURL { url in
                if !WeChatAuthorization.shared.handle(url) { handleLink(url) }
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                if let url = SpotlightSearch.route(for: activity) { handleLink(url) }
            }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                if !WeChatAuthorization.shared.handle(activity), let url = activity.webpageURL { handleLink(url) }
            }
            .alert(item: $runtime.issue) { issue in
                if let recovery = issue.recovery {
                    return Alert(title: Text(issue.title), message: Text(issue.message),
                        primaryButton: .default(Text(recovery.title)) {
                            runtime.resumeSession(recovery, catalog: catalog, library: library)
                        }, secondaryButton: .cancel(Text("取消")))
                }
                return Alert(title: Text(issue.title), message: Text(issue.message), dismissButton: .default(Text("好")))
            }
            .sheet(item: $runtime.unavailableApplication) { application in
                ApplicationUnavailableView(application: application).environmentObject(library)
            }
            .sheet(item: $gameResourcePreparation) { selection in
                NativeGameResourcesView(
                    selection: selection,
                    cache: gameResources,
                    startLanHost: { game in
                        gameResourcePreparation = nil
                        runtime.openChaosLanHost(game, catalog: catalog, library: library)
                    }
                )
                .environmentObject(accounts)
            }
            .sheet(item: $roomCreation, onDismiss: {
                let result = createdRoom
                createdRoom = nil
                awaitingGamePresentationDismissal = false
                if let result, result.1 == accountBoundary { requestGameLaunch(.room(result.0)) }
                else { drainDeferredGameLaunch() }
            }) { selection in
                NativeRoomCreationView(accounts: accounts, games: games.games, gameID: selection.gameID) { room in
                    guard roomCreation?.id == selection.id, selection.boundary == accountBoundary else { return }
                    createdRoom = (room, selection.boundary)
                }
            }
            .sheet(item: Binding(get: { feedbackLogin.login }, set: { if $0 == nil { feedbackLogin.presentationEnded() } }),
                   onDismiss: {
                if feedbackLogin.didDismiss(current: accountBoundary, isUsable: accounts.user?.isUsable == true,
                                            proofIsCurrent: continuationIsCurrent) {
                    selectedTab = .me
                }
                screenshotFeedback.loginDidDismiss()
                awaitingGamePresentationDismissal = false
                drainDeferredGameLaunch()
            }) { intent in
                LoginView(continuationMessage: "登录后返回提交反馈，并保留问题描述。上传前仍需重新预览并确认。",
                          continuation: intent.continuation,
                          onCommitted: { success in
                    feedbackLogin.committed(success, current: accountBoundary, isUsable: accounts.user?.isUsable == true,
                                            proofIsCurrent: accounts.isCurrent(success))
                }, onCancelled: { feedbackLogin.cancel() })
                .environmentObject(accounts)
                .onAppear { feedbackLogin.didPresent(intent.id) }
            }
            .onChange(of: accounts.identityGeneration) { _ in
                screenshotFeedback.discard()
                screenshotFeedback.cancelPendingLogin()
                updateFeedbackIdentity()
                updateGameIdentity()
                gameResources.cancel()
                gameResourcePreparation = nil
                roomCreation = nil
                createdRoom = nil
            }
            .onChange(of: accounts.selectionOperationGeneration) { _ in
                roomCreation = nil; createdRoom = nil
                updateFeedbackIdentity(); updateGameIdentity()
            }
            .onChange(of: games.catalog) { _ in syncNativeGameCatalog() }
            .onChange(of: accounts.isRestoring) { _ in drainDeferredGameLaunch() }
            .onChange(of: accounts.initialRestorePhase) { _ in drainDeferredGameLaunch() }
            .onChange(of: catalog.isLoading) { _ in drainDeferredGameLaunch() }
            .task {
                await games.restoreSnapshot()
                syncNativeGameCatalog()
                await games.load()
                if CSSearchableIndex.isIndexingAvailable() {
                    try? await CSSearchableIndex.default().indexSearchableItems([SpotlightSearch.item()])
                }
            }
    }

    @ViewBuilder private var tabs: some View {
        if #available(iOS 18, *) {
            TabView(selection: $selectedTab) {
                Tab("云居", systemImage: "house", value: AppTab.home) { home }
                Tab("寻乐", systemImage: "gamecontroller", value: AppTab.discovery) { discovery }
                Tab("工坊", systemImage: "square.grid.2x2", value: AppTab.workshop) { workshop }
                Tab("我", systemImage: "person.crop.circle", value: AppTab.me) { me }.badge(badges.hasUnread ? Text("•") : nil)
            }
        } else {
            TabView(selection: $selectedTab) {
                home.tabItem { Label("云居", systemImage: "house") }.tag(AppTab.home)
                discovery.tabItem { Label("寻乐", systemImage: "gamecontroller") }.tag(AppTab.discovery)
                workshop.tabItem { Label("工坊", systemImage: "square.grid.2x2") }.tag(AppTab.workshop)
                me.tabItem { Label("我", systemImage: "person.crop.circle") }.tag(AppTab.me).badge(badges.hasUnread ? Text("•") : nil)
            }
        }
    }

    private var home: some View {
        NavigationStack {
            HomeWorkspaceView(accounts: accounts) { selectedTab = .workshop }
                .id(accounts.identityGeneration)
                .navigationDestination(for: CloudApplication.self) { ApplicationDetailView(application: $0) }
        }
    }
    private var discovery: some View {
        NavigationStack(path: $discoveryPath) {
            GamesView(store: games, history: gameHistory,
                      open: { game, mode in requestGameLaunch(.game(game, mode)) },
                      resume: { runtime.resumeSession($0, catalog: catalog, library: library) },
                      endSession: runtime.endGameSession, runningSessions: runtime.gameContinuations,
                      onRoom: { requestGameLaunch(.room($0)) }, rooms: gameRooms,
                      fallback: { runtime.openGameFallback($0, catalog: catalog, library: library) },
                      prepareResources: prepareGameResources,
                      openChaosParty: { runtime.openChaosParty($0, catalog: catalog, library: library) },
                      startLanHost: { game in
                          if gameResources.hasOfflineBundle(gameID: game.gameId) {
                              runtime.openChaosLanHost(game, catalog: catalog, library: library)
                          } else {
                              prepareGameResources(game)
                          }
                      },
                      createRoom: { requestGameLaunch(.createRoom(gameID: $0)) })
                .navigationDestination(for: CloudApplication.self) { ApplicationDetailView(application: $0) }
                .navigationDestination(for: NativeGameRoomInvitation.self) { invitation in
                    NativeGameRoomInvitationView(invitation: invitation) {
                        requestGameLaunch(.room(invitation.room))
                    }
                }
        }
    }
    private var workshop: some View {
        NavigationStack(path: $workshopPath) {
            CatalogView()
                .navigationDestination(for: CloudApplication.self) { ApplicationDetailView(application: $0) }
                .navigationDestination(for: NativeDestination.self) { NativeDestinationView(destination: $0) }
                .navigationDestination(for: ConversationCardLink.self) { link in
                    LinkedConversationCardView(link: link)
                }
        }
    }
    private func syncNativeGameCatalog() {
        runtime.updateGameCatalog(games.games)
        gameRooms.updateRegisteredGameIDs(Set(games.games.map(\.gameId)))
    }

    private func handleLink(_ url: URL) {
        if let link = SupportLink.parse(url) {
            runtime.revealHostForNavigation {
                if supportLink == nil { supportLink = link }
            }
            return
        }
        if url.absoluteString == "yunlefun://search" {
            runtime.revealHostForNavigation { SearchRequest.shared.presented = true }
            return
        }
        if let link = ConversationCardLink.parse(url) {
            screenshotFeedback.cancelPendingLogin()
            let action = NativeGameLaunchIntent.card(link)
            guard gameLogin.login?.action != action else { return }
            let boundary = accountBoundary
            let selection = accounts.selectionOperationGeneration
            runtime.revealHostForNavigation {
                guard accountBoundary == boundary, accounts.selectionOperationGeneration == selection else { return }
                requestGameLaunch(action)
            }
            return
        }
        if let invitation = NativeGameRoomInvitation.parse(url) {
            screenshotFeedback.cancelPendingLogin()
            let boundary = accountBoundary
            let selection = accounts.selectionOperationGeneration
            runtime.revealHostForNavigation {
                guard accountBoundary == boundary, accounts.selectionOperationGeneration == selection else { return }
                selectedTab = .discovery
                discoveryPath = NavigationPath([invitation])
            }
            return
        }
        if let room = NativeGameRoomIntent.parse(url) {
            screenshotFeedback.cancelPendingLogin()
            selectedTab = .discovery
            requestGameLaunch(.room(room))
            return
        }
        if let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
           NativeGame.publicHTTPS(url), parts.host?.lowercased() == "play.yunle.fun", parts.query == nil, parts.fragment == nil {
            let segments = parts.percentEncodedPath.split(separator: "/")
            if segments.first == "games", games.catalog == nil, games.isRestoringSnapshot {
                let boundary = accountBoundary
                let selection = accounts.selectionOperationGeneration
                Task { @MainActor in
                    await games.restoreSnapshot()
                    guard boundary == accountBoundary, selection == accounts.selectionOperationGeneration else { return }
                    handleLink(url)
                }
                return
            }
            if segments.count == 2 || segments.count == 3, segments.first == "games",
               let game = games.game(id: String(segments[1])) {
                selectedTab = .discovery
                screenshotFeedback.cancelPendingLogin()
                if segments.count == 3, let mode = game.mode(id: String(segments[2])) {
                    requestGameLaunch(.game(game, mode))
                }
                return
            }
        }
        // Authentication callbacks belong to ASWebAuthenticationSession, never
        // to the navigation parser. No raw callback URL is stored or logged.
        if let intent = NativeLink.launchIntent(url) {
            launchCloudApplication(intent)
            return
        }
        guard let destination = NativeLink.destination(url) else { return }
        deferredGameLaunch.cancel()
        gameLogin.cancel()
        screenshotFeedback.cancelPendingLogin()
        feedbackLogin.cancel()
        selectedTab = .workshop
        workshopPath.append(destination)
    }

    private func launchCloudApplication(_ intent: CloudApplicationLaunchIntent) {
        deferredGameLaunch.cancel()
        gameLogin.cancel()
        screenshotFeedback.cancelPendingLogin()
        feedbackLogin.cancel()

        if let app = NativeLink.catalogApplicationForLaunch(key: intent.applicationKey, in: catalog.applications) {
            guard let targetURL = intent.resolvedTargetURL(for: app) else {
                runtime.issue = RuntimeIssue(title: "无法打开链接", message: "目标页面不属于该应用。")
                return
            }
            runtime.revealHostForNavigation {
                runtime.open(app, targetURL: targetURL, catalog: catalog, library: library)
            }
            return
        }

        if catalog.applications.isEmpty || catalog.isLoading {
            let boundary = accountBoundary
            let selection = accounts.selectionOperationGeneration
            Task { @MainActor in
                await catalog.load()
                guard boundary == accountBoundary, selection == accounts.selectionOperationGeneration else { return }
                guard let app = NativeLink.publicApplicationForLaunch(key: intent.applicationKey, in: catalog.applications) else {
                    runtime.issue = RuntimeIssue(title: "未找到这个公开应用", message: "应用可能已停止公开，请确认链接后再试。")
                    return
                }
                guard let targetURL = intent.resolvedTargetURL(for: app) else {
                    runtime.issue = RuntimeIssue(title: "无法打开链接", message: "目标页面不属于该应用。")
                    return
                }
                runtime.revealHostForNavigation {
                    runtime.open(app, targetURL: targetURL, catalog: catalog, library: library)
                }
            }
            return
        }

        guard let app = NativeLink.publicApplicationForLaunch(key: intent.applicationKey, in: catalog.applications) else {
            runtime.issue = RuntimeIssue(title: "未找到这个公开应用", message: "应用可能已停止公开，请确认链接后再试。")
            return
        }
        guard let targetURL = intent.resolvedTargetURL(for: app) else {
            runtime.issue = RuntimeIssue(title: "无法打开链接", message: "目标页面不属于该应用。")
            return
        }
        runtime.revealHostForNavigation {
            runtime.open(app, targetURL: targetURL, catalog: catalog, library: library)
        }
    }

    private func requestGameLaunch(_ action: NativeGameLaunchIntent) {
        if case .game(let selected, let selectedMode) = action,
           games.game(id: selected.gameId)?.mode(id: selectedMode.id)?.available != true {
            runtime.issue = RuntimeIssue(title: "这个玩法暂未开放", message: "请刷新游戏列表，或在 Play 中查看当前可用玩法。")
            return
        }
        if feedbackLogin.login != nil || gameLogin.login != nil || roomCreation != nil {
            deferGameLaunch(action)
            awaitingGamePresentationDismissal = true
            feedbackLogin.cancel()
            gameLogin.cancel()
            roomCreation = nil
            createdRoom = nil
            return
        }
        if awaitingGamePresentationDismissal {
            deferGameLaunch(action)
            return
        }
        let needsOfflineSkip: Bool
        if case .game(let selected, let selectedMode) = action,
           !selectedMode.requiresNetwork,
           gameResources.hasOfflineBundle(gameID: selected.gameId) {
            needsOfflineSkip = true
        } else {
            needsOfflineSkip = false
        }
        if accountRestorationInProgress || (!needsOfflineSkip && action.needsPlayCatalog && NativeGameDeferredLaunchCoordinator.waitsForCatalog(
            hasPlay: catalog.application(id: "play") != nil, isLoading: catalog.isLoading)) {
            deferGameLaunch(action)
            return
        }
        deferredGameLaunch.cancel()
        let needsLogin: Bool
        switch action {
        case .game(_, let mode): needsLogin = mode.requiresLogin
        case .room, .createRoom, .card: needsLogin = true
        }
        if needsLogin, accounts.user == nil {
            gameLogin.begin(action, origin: accountBoundary, isRestoring: accountRestorationInProgress)
            return
        }
        if needsLogin, accounts.user?.isUsable != true {
            runtime.issue = RuntimeIssue(title: "暂时无法进入联机", message: "请先在“我”中确认当前账号状态。")
            return
        }
        performGameLaunch(action)
    }

    private func gameLoginMessage(for action: NativeGameLaunchIntent) -> String {
        if case .card = action { return "登录后返回这张共享卡片，继续操作。" }
        if case .room = action { return "登录后继续进入这个房间。" }
        return "登录后继续创建房间，或返回所选游戏与房间。进入时会确认玩法和席位。"
    }

    private func deferGameLaunch(_ action: NativeGameLaunchIntent) {
        deferredGameLaunch.enqueue(action, boundary: accountBoundary,
            selectionGeneration: accounts.selectionOperationGeneration, isRestoring: accountRestorationInProgress)
    }

    private func drainDeferredGameLaunch() {
        switch deferredGameLaunch.take(current: accountBoundary, selectionGeneration: accounts.selectionOperationGeneration,
                                      isRestoring: accountRestorationInProgress,
                                      awaitingPresentationDismissal: awaitingGamePresentationDismissal,
                                      hasPlay: catalog.application(id: "play") != nil, catalogIsLoading: catalog.isLoading) {
        case .waiting: break
        case .discarded:
            runtime.issue = RuntimeIssue(title: "请重新打开游戏", message: "等待期间账号状态发生了变化，请再次选择游戏或打开邀请链接。")
        case .launch(let action): requestGameLaunch(action)
        }
    }

    private func performGameLaunch(_ action: NativeGameLaunchIntent) {
        switch action {
        case .game(let selected, let selectedMode):
            guard let game = games.game(id: selected.gameId), let mode = game.mode(id: selectedMode.id) else { return }
            runtime.openGame(game, mode: mode, catalog: catalog, library: library)
        case .room(let room): runtime.openGameRoom(room, catalog: catalog, library: library)
        case .card(let link):
            selectedTab = .workshop
            workshopPath.append(link)
        case .createRoom(let gameID):
            guard runtime.canCreateGameRoom(catalog: catalog) else { return }
            roomCreation = RoomCreationPresentation(boundary: accountBoundary, gameID: gameID)
        }
    }

    private func finishGameLogin() {
        awaitingGamePresentationDismissal = false
        let proof = gameLogin.success
        if let action = gameLogin.consume(current: accountBoundary, isUsable: accounts.user?.isUsable == true,
                                          proofIsCurrent: proof.map(accounts.isCurrent) ?? false) {
            performGameLaunch(action)
        }
        drainDeferredGameLaunch()
    }

    private func updateGameIdentity() {
        gameLogin.identityChanged(to: accountBoundary, isUsable: accounts.user?.isUsable == true,
                                  proofIsCurrent: gameLogin.success.map(accounts.isCurrent) ?? false)
        drainDeferredGameLaunch()
    }

    private func prepareGameResources(_ game: NativeGame) {
        do {
            let profile = try runtime.gameResourceProfile(for: game, catalog: catalog)
            gameResourcePreparation = NativeGameResourcePreparation(game: game, profileID: profile, boundary: accountBoundary)
        } catch {
            runtime.issue = RuntimeIssue(title: "暂时无法准备资源", message: error.localizedDescription)
        }
    }
    private var me: some View {
        let stackBoundary = accountBoundary
        return NavigationStack(path: Binding(
            get: {
                guard stackBoundary == accountBoundary else { return [] }
                return feedbackLogin.path(current: accountBoundary, isUsable: accounts.user?.isUsable == true,
                                          proofIsCurrent: continuationIsCurrent)
            },
            set: { feedbackLogin.updatePath($0, stack: stackBoundary, current: accountBoundary,
                                            isUsable: accounts.user?.isUsable == true, proofIsCurrent: continuationIsCurrent) })) {
            MeView(navigateTab: { selectedTab = $0 })
                .navigationDestination(for: FeedbackResumeRoute.self) { route in
                    if let text = feedbackLogin.text(for: route, current: accountBoundary, isUsable: accounts.user?.isUsable == true,
                                                     proofIsCurrent: continuationIsCurrent) {
                        FeedbackView(logs: diagnostics, accounts: accounts, initialIssueDescription: text).id(route.id)
                    }
                }
        }.id(accounts.identityGeneration)
    }
    private var accountBoundary: AccountRequestBoundary {
        .init(uid: accounts.user?.id, generation: accounts.identityGeneration)
    }
    private var accountRestorationInProgress: Bool { accounts.isRestoring || accounts.isInitialRestorePending }
    private var continuationIsCurrent: Bool { feedbackLogin.success.map { accounts.isCurrent($0) } ?? false }
    private func updateFeedbackIdentity() {
        feedbackLogin.identityChanged(to: accountBoundary, isUsable: accounts.user?.isUsable == true,
                                      proofIsCurrent: continuationIsCurrent)
    }
}

/// Checking status preserves the installation; removal is an explicit confirmed action.
struct ApplicationUnavailableView: View {
    let application: CloudApplication
    var service: ApplicationAvailabilityServing = CatalogService()
    @EnvironmentObject private var library: HomeLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var refreshID = UUID()
    @State private var phase = Phase.checking
    @State private var confirmsRemoval = false
    @State private var removalGeneration: UUID?

    private enum Phase {
        case checking, unavailable(ApplicationUnavailableReason), available, failed
    }

    private var isChecking: Bool { if case .checking = phase { return true }; return false }
    private var isInHome: Bool {
        let configuration = library.snapshot.configuration
        return configuration.installedApps.contains { $0.appId == application.homeKey }
            || configuration.dockApps.contains { $0.appId == application.homeKey }
            || configuration.recentApps.contains { $0.appId == application.homeKey }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        ApplicationIcon(application: application)
                        Text(application.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section {
                    switch phase {
                    case .checking:
                        LoadingPlaceholder(label: "正在确认应用状态")
                    case .unavailable(let reason):
                        Label(reason.title, systemImage: "info.circle").font(.headline)
                        Text(reason.message).fixedSize(horizontal: false, vertical: true)
                    case .available:
                        Label("应用已恢复可用", systemImage: "checkmark.circle").font(.headline)
                        Text("应用资料已更新，可以返回云居重新打开。")
                    case .failed:
                        Label("暂时无法确认应用状态", systemImage: "wifi.exclamationmark").font(.headline)
                        Text("无法连接应用服务。请检查网络后重试，云居中的安装记录和缓存已保留。")
                    }
                }
                Section {
                    Button { refreshID = UUID() } label: { Label("刷新状态", systemImage: "arrow.clockwise") }
                        .disabled(isChecking)
                        .accessibilityIdentifier("application.availability.refresh")
                }
                Section {
                    Button(role: .destructive) { confirmsRemoval = true } label: {
                        Label("从云居移除", systemImage: "minus.circle")
                    }
                    .disabled(!isInHome)
                    .accessibilityIdentifier("application.availability.remove")
                    if let error = library.storageError { Text(error).foregroundStyle(.red) }
                } footer: {
                    Text("仅移除云居记录，不会删除应用本身或缓存。")
                }
            }
            .navigationTitle("应用状态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .onAppear { if removalGeneration == nil { removalGeneration = library.generation } }
            .confirmationDialog("从云居移除此应用？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("从云居移除", role: .destructive, action: removeFromHome)
                Button("取消", role: .cancel) { }
            } message: {
                Text("会从云居、常用应用和最近使用中移除，应用本身和缓存仍会保留。")
            }
            .task(id: refreshID) { await refresh() }
            .accessibilityIdentifier("application.availability")
        }
    }

    private func removeFromHome() {
        guard removalGeneration == library.generation else { dismiss(); return }
        library.remove(application)
        if !isInHome { dismiss() }
    }

    private func refresh() async {
        let generation = library.generation
        phase = .checking
        do {
            let current = try await service.application(reference: application.homeKey)
            try Task.checkCancellation()
            guard library.generation == generation else { return }
            library.updateCatalog([current])
            phase = .available
        } catch is CancellationError { return }
        catch {
            guard !Task.isCancelled, library.generation == generation else { return }
            if let reason = error as? ApplicationUnavailableReason { phase = .unavailable(reason) }
            else { phase = .failed }
        }
    }
}
