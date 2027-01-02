import Network
import OSLog
import SwiftUI
import UIKit
import WebKit

struct RuntimeIssue: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let recovery: RuntimeSessionRecovery?

    init(title: String, message: String, recovery: RuntimeSessionRecovery? = nil) {
        self.title = title
        self.message = message
        self.recovery = recovery
    }
}

struct RuntimeSessionRecovery: Equatable {
    let applicationID: String
    let sessionID: UUID
    let identity: UUID
    let title: String
}

struct NativeGameContinuation: Identifiable {
    let application: CloudApplication
    let gameID: String?
    let recovery: RuntimeSessionRecovery
    var id: String { application.id }
}

@MainActor
final class NativeWebRuntime: ObservableObject {
    let applicationCache: ApplicationCacheStore
    let roomInviteService = RoomInviteService()
    @Published private(set) var applications: [CloudApplication] = []
    @Published private(set) var gameSessionStatuses: [String: NativeGameSessionStatus] = [:]
    var onGameReady: ((String, String, String?) -> Void)?
    var onGameRoomConfirmed: ((String, NativeGameLifecycleEvent.Room, String?) -> Void)?
    private struct GameContext {
        let gameID: String
        let modeID: String
        let launchID: UUID
        let launchURL: URL
        let profileApplication: CloudApplication
        let messageOrigin: URL
        let orientation: String?
        var identity: UUID
    }
    private var gameContexts: [String: GameContext] = [:]
    private var registeredGames: [String: NativeGame] = [:]
    private weak var gameResources: NativeGameResourceCache?
    private var localServerAppID: String?
    private var pathMonitor: NWPathMonitor?
    private var isNetworkSatisfied = true
    // Keep the current principal's named stores alive between resource
    // preparation and game creation. Releasing the last store owner here can
    // tear down its network session while the next WebView is reading cache.
    private var preparedGameStores: [UUID: WKWebsiteDataStore] = [:]
    @Published var issue: RuntimeIssue?
    @Published var unavailableApplication: CloudApplication?
    @Published private(set) var verifyingScopedApplicationID: String?
    private var scopedOpenTask: Task<Void, Never>?
    private var scopedOpenID = UUID()
    weak var anchor: UIViewController?
    private weak var presentationWindow: UIWindow?
    private struct Session {
        let id = UUID()
        let browser: WebViewController
        let presentation: NativeWebNavigationController
        var profile: WebProfileRepository.Selection?
    }
    private var sessions: [String: Session] = [:]
    private let webProfiles: WebProfileRepository
    private var profileAccountID: String?
    private struct PendingOpen {
        let application: CloudApplication
        let url: URL
        let catalog: CatalogStore
        let library: HomeLibrary
        let identity: UUID
    }
    private var pendingOpen: PendingOpen?
    private var presentationTransition: UUID?
    private weak var accounts: AccountStore?
    private weak var wallet: WalletStore?
    private weak var purchases: PurchaseCoordinator?
    private weak var acquisitionController: UIViewController?
    private var acquisitionID = UUID()
    private var memoryObserver: NSObjectProtocol?
    private var identityReset = UUID()
    private var isClearingIdentity = false
    private let limit = WebViewSessionPolicy.automaticLimit(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    private let personalMarketService: DeveloperProfileServing
    private let publishingService: PublishingServing
    private let launchLogger = Logger(subsystem: "fun.yunle.apps", category: "cache-launch")
    private let gameInteractionDefaults: UserDefaults
    @Published var gameInteractionSettings: WebGameInteractionSettings {
        didSet {
            guard oldValue != gameInteractionSettings else { return }
            gameInteractionSettings.save(to: gameInteractionDefaults)
            for session in sessions.values where session.browser.usesGameInteractionPolicy {
                session.browser.gameInteractionSettings = gameInteractionSettings
            }
        }
    }

    init(personalMarketService: DeveloperProfileServing = DeveloperProfileService(), applicationCache: ApplicationCacheStore? = nil, webProfiles: WebProfileRepository? = nil,
         publishingService: PublishingServing = PublishingService(), gameInteractionDefaults: UserDefaults = .standard) {
        self.gameInteractionDefaults = gameInteractionDefaults
        self.gameInteractionSettings = WebGameInteractionSettings.load(from: gameInteractionDefaults)
        self.applicationCache = applicationCache ?? ApplicationCacheStore()
        self.webProfiles = webProfiles ?? WebProfileRepository(
            fileURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("WebProfiles/ownership-v1.json"),
            namespace: YunleAuthService.profileNamespace)
        self.personalMarketService = personalMarketService
        self.publishingService = publishingService
        self.applicationCache.staticResources.profile = { [weak self] app in
            guard let self, #available(iOS 17, *) else { throw ApplicationCacheError.unsupported }
            return try self.webProfiles.select(self.profileAccountID.map(WebProfileRepository.Principal.account) ?? .guest,
                                               application: self.gameContexts[app.id]?.profileApplication ?? app).identifier
        }
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.releasePausedSessions() } }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.isNetworkSatisfied = satisfied
            }
        }
        monitor.start(queue: DispatchQueue(label: "fun.yunle.apps.runtime-reachability"))
        pathMonitor = monitor
        // Also cover a previous process exiting between local logout and its
        // asynchronous cookie cleanup. The first new session must start clean.
        resetIdentity()
    }

    func configureGameResources(_ cache: NativeGameResourceCache) {
        self.gameResources = cache
    }

    deinit {
        pathMonitor?.cancel()
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
    }

    var isIdentityCleanupPending: Bool { isClearingIdentity }

    func contains(_ app: CloudApplication) -> Bool { sessions[app.id] != nil }

    var runningGameIDs: Set<String> {
        let active = gameContexts.compactMap { sessions[$0.key] != nil ? resolvedGameID($0.value) : nil }
        let legacy = applications.compactMap { app -> String? in
            guard sessions[app.id] != nil, gameContexts[app.id] == nil, app.runtimeScope == "public",
                  app.launchURL?.host?.lowercased() == "play.yunle.fun" else { return nil }
            return registeredGame(for: app)?.gameId
        }
        return Set(active + legacy)
    }

    var gameContinuations: [NativeGameContinuation] {
        applications.compactMap { app in
            guard sessions[app.id] != nil, app.runtimeScope == "public",
                  let recovery = sessionRecovery(for: app.id) else { return nil }
            let context = gameContexts[app.id]
            guard context != nil || app.launchURL?.host?.lowercased() == "play.yunle.fun" else { return nil }
            if let context {
                guard context.identity == identityReset else { return nil }
                if let status = gameSessionStatuses[context.gameID], isClosedRoom(status) { return nil }
            }
            return NativeGameContinuation(application: app,
                gameID: context.flatMap(resolvedGameID) ?? registeredGame(for: app)?.gameId, recovery: recovery)
        }
    }

    private func sessionRecovery(for applicationID: String) -> RuntimeSessionRecovery? {
        guard let session = sessions[applicationID] else { return nil }
        let room = session.browser.currentDocumentURL.flatMap(NativeGameLaunchURL.publicURL).flatMap(NativeGameRoomIntent.parse)
        let title = room != nil ? "返回原来的房间" : gameContexts[applicationID] != nil ? "返回原来的游戏" : "返回云乐坊间"
        return RuntimeSessionRecovery(applicationID: applicationID, sessionID: session.id, identity: identityReset, title: title)
    }

    func endGameSession(_ recovery: RuntimeSessionRecovery) {
        guard !isClearingIdentity, recovery.identity == identityReset,
              let session = sessions[recovery.applicationID], session.id == recovery.sessionID,
              let app = applications.first(where: { $0.id == recovery.applicationID }) else { return }
        end(app)
    }

    func resumeSession(_ recovery: RuntimeSessionRecovery, catalog: CatalogStore, library: HomeLibrary) {
        invalidateOpenRequest()
        guard !isClearingIdentity, recovery.identity == identityReset,
              let session = sessions[recovery.applicationID], session.id == recovery.sessionID,
              let app = applications.first(where: { $0.id == recovery.applicationID }), let url = session.browser.url else {
            issue = RuntimeIssue(title: "原来的会话已结束", message: "请从寻乐重新选择游戏或房间。")
            return
        }
        issue = nil
        // Present the retained controller using its original session key. Its
        // current document, JavaScript state and connection are left intact.
        present(app, url: url, catalog: catalog, library: library)
    }

    private func isRegisteredGameID(_ gameID: String) -> Bool {
        registeredGames.values.contains { $0.gameId == gameID } || NativeGame.firstReleaseIDs.contains(gameID)
    }

    private func resolvedGameID(_ context: GameContext) -> String? {
        if gameSessionStatuses[context.gameID]?.phase == .roomLeft { return nil }
        if let room = gameSessionStatuses[context.gameID]?.room, let game = room.gameId {
            return isRegisteredGameID(game) ? game : nil
        }
        return isRegisteredGameID(context.gameID) ? context.gameID : nil
    }

    private func registeredGame(for application: CloudApplication) -> NativeGame? {
        [application.id, application.marketShortName, application.slug].compactMap { $0 }
            .compactMap { registeredGames[$0] }.first
    }

    func updateGameCatalog(_ games: [NativeGame]) {
        registeredGames = games.reduce(into: [:]) { result, game in
            guard game.matchesFirstRelease, (try? game.validate()) != nil else { return }
            result[game.appId] = game
        }
    }

    func openGameFallback(_ game: NativeGame, catalog: CatalogStore, library: HomeLibrary) {
        invalidateOpenRequest()
        guard !isClearingIdentity, game.matchesFirstRelease, (try? game.validate()) != nil,
              let raw = game.fallbackURL, let url = URL(string: raw),
              let play = catalog.application(id: "play"), play.runtimeScope == "public", play.canOpenAsGuest,
              play.launchURL?.host?.lowercased() == "play.yunle.fun" else { return }
        if let saved = sessions[play.id], saved.browser.url != url {
            issue = RuntimeIssue(title: "云乐坊间仍在运行", message: "可以返回原来的页面继续，或在其菜单中结束后再查看其他玩法。",
                                 recovery: sessionRecovery(for: play.id))
            return
        }
        // Keep the canonical market identity and metadata. Only the requested
        // destination changes; a compatibility page is not a native-ready game.
        present(play, url: url, catalog: catalog, library: library)
    }

    func gameResourceProfile(for game: NativeGame, catalog: CatalogStore) throws -> UUID {
        guard #available(iOS 17, *) else { throw NativeGameResourceCacheError.unsupported }
        guard !isClearingIdentity else { throw AccountError.sessionChanged }
        guard game.matchesFirstRelease, (try? game.validate()) != nil, let mode = game.launchModes.first else {
            throw NativeGameError.invalidLaunch
        }
        guard
              let play = catalog.application(id: "play"), play.runtimeScope == "public", play.canOpenAsGuest,
              play.launchURL?.host?.lowercased() == "play.yunle.fun" else { throw NativeGameError.hostUnavailable }
        if let current = gameContexts.first(where: { resolvedGameID($0.value) == game.gameId }),
           let profile = sessions[current.key]?.profile { return keepGameResourceStore(profile.identifier) }
        var app = catalog.application(id: game.appId) ?? CloudApplication(id: game.appId, name: game.name)
        guard app.runtimeScope == "public", app.launchRestriction == nil, app.isPublic != false else {
            throw NativeGameError.modeUnavailable
        }
        app.websiteUrl = mode.launchURL
        let principal = profileAccountID.map(WebProfileRepository.Principal.account) ?? .guest
        let old = try webProfiles.snapshot(for: principal, application: app)
        let identity = NativeGameHostEnvironment.previewProfileApplication ?? (old.active != nil || !old.retained.isEmpty ? app : play)
        return keepGameResourceStore(try webProfiles.select(principal, application: identity).identifier)
    }

    @available(iOS 17, *)
    private func keepGameResourceStore(_ identifier: UUID) -> UUID {
        if preparedGameStores[identifier] == nil {
            preparedGameStores[identifier] = WKWebsiteDataStore(forIdentifier: identifier)
        }
        return identifier
    }

    private func offlineFallbackPlayApplication() -> CloudApplication {
        CloudApplication(id: "play", name: "云乐坊间", websiteUrl: "https://play.yunle.fun",
                         isOfficial: true, accessMode: "public", audience: "public", isPublic: true)
    }

    func openChaosParty(_ game: NativeGame, catalog: CatalogStore, library: HomeLibrary) {
        guard let mode = game.mode(id: "local") else { return }
        openGame(game, mode: mode, catalog: catalog, library: library, pathOverride: "/games/chaos-athletics/party")
    }

    func openChaosLanHost(_ game: NativeGame, catalog: CatalogStore, library: HomeLibrary) {
        invalidateOpenRequest()
        guard !isClearingIdentity else {
            issue = RuntimeIssue(title: "正在切换账号", message: "请稍后再开启局域网主机。")
            return
        }
        guard game.gameId == "chaos-athletics",
              let cache = gameResources,
              cache.hasOfflineBundle(gameID: game.gameId) else {
            issue = RuntimeIssue(title: "请先下载离线游戏包", message: "离线局域网主持需要先把《胡闹云动会》缓存到本机，断网也能给手机提供手柄页面。")
            return
        }
        let market = catalog.application(id: game.appId)
        let applicationID = market?.id ?? game.appId
        if sessions[applicationID] != nil {
            issue = RuntimeIssue(title: "游戏仍在运行", message: "请先在当前游戏菜单中结束对局，再启动局域网大屏主机。",
                                 recovery: sessionRecovery(for: applicationID))
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let server = try await LocalGameServer.shared.startLanParty(gameID: game.gameId, store: cache.offlineStore)
                guard let joinURL = server.controllerJoinURL, let hostToken = server.hostToken else {
                    LocalGameServer.shared.stop()
                    self.issue = RuntimeIssue(title: "无法启动局域网主机", message: "未能生成局域网扫码地址，请检查 Wi-Fi 或个人热点。")
                    return
                }
                let launchID = UUID()
                var components = URLComponents(url: server.loopbackOrigin.appendingPathComponent("games/chaos-athletics/lan"), resolvingAgainstBaseURL: false)!
                components.queryItems = [
                    URLQueryItem(name: "ylfLaunchId", value: launchID.uuidString),
                    URLQueryItem(name: "ylfGameId", value: game.gameId),
                    URLQueryItem(name: "ylfMode", value: "local"),
                    URLQueryItem(name: "lanJoin", value: joinURL.absoluteString),
                    URLQueryItem(name: "lanToken", value: hostToken),
                ]
                guard let url = components.url else {
                    LocalGameServer.shared.stop()
                    return
                }
                let play = catalog.application(id: "play") ?? self.offlineFallbackPlayApplication()
                var app = market
                    ?? CloudApplication(id: game.appId, name: "\(game.name) · 局域网主机", description: game.description,
                                        websiteUrl: url.absoluteString, logo: game.iconURL, category: "游戏", isOfficial: true)
                app.websiteUrl = url.absoluteString
                let principal = self.profileAccountID.map(WebProfileRepository.Principal.account) ?? .guest
                let profileApplication = NativeGameHostEnvironment.previewProfileApplication ?? play
                _ = try? self.webProfiles.snapshot(for: principal, application: app)
                self.localServerAppID = app.id
                self.gameContexts[app.id] = GameContext(gameID: game.gameId, modeID: "local", launchID: launchID,
                    launchURL: url, profileApplication: profileApplication,
                    messageOrigin: server.loopbackOrigin, orientation: "landscape", identity: self.identityReset)
                self.gameSessionStatuses[game.gameId] = NativeGameSessionStatus(gameID: game.gameId, modeID: "local",
                    launchID: launchID, startedAt: ProcessInfo.processInfo.systemUptime)
                self.present(app, url: url, catalog: catalog, library: library)
            } catch {
                LocalGameServer.shared.stop()
                self.issue = RuntimeIssue(title: "无法启动局域网主机", message: error.localizedDescription)
            }
        }
    }

    /// These explicit first-party catalog entries use Play's registered host
    /// scope. Existing per-game stores remain attached to their original game;
    /// neither cookies nor saved games are copied or silently overwritten.
    func openGame(_ game: NativeGame, mode: NativeGameMode, catalog: CatalogStore, library: HomeLibrary, pathOverride: String? = nil) {
        invalidateOpenRequest()
        guard !isClearingIdentity else {
            issue = RuntimeIssue(title: "正在切换账号", message: "请稍后再打开游戏。")
            return
        }
        guard game.matchesFirstRelease else { return }
        let offlineReady = !mode.requiresNetwork && (gameResources?.hasOfflineBundle(gameID: game.gameId) == true)
        do {
            try game.validate()
            let baseDestination = try game.launchURL(for: mode)
            let destination = pathOverride.flatMap { URL(string: "https://play.yunle.fun\($0)") } ?? baseDestination
            let catalogPlay = catalog.application(id: "play")
            guard let play = (catalogPlay?.runtimeScope == "public" && catalogPlay?.canOpenAsGuest == true && catalogPlay?.launchURL?.host?.lowercased() == "play.yunle.fun")
                ? catalogPlay
                : (offlineReady ? offlineFallbackPlayApplication() : nil) else {
                issue = RuntimeIssue(title: "暂时无法打开游戏", message: "请先刷新工坊中的云乐坊间应用资料，再试一次。")
                return
            }
            let market = catalog.application(id: game.appId)
            let applicationID = market?.id ?? game.appId
            if let active = gameContexts.first(where: { sessions[$0.key] != nil && resolvedGameID($0.value) == game.gameId }) {
                guard active.value.modeID == mode.id, pathOverride == nil || active.value.launchURL.path == pathOverride else {
                    issue = RuntimeIssue(title: "游戏仍在运行", message: "可以返回当前游戏继续，或在游戏菜单中结束后再切换玩法。",
                                         recovery: sessionRecovery(for: active.key))
                    return
                }
                resumeGame(game.gameId, catalog: catalog, library: library)
                return
            }
            if sessions[applicationID] != nil, gameContexts[applicationID] == nil {
                issue = RuntimeIssue(title: "游戏仍在运行", message: "原来的游戏已保留，可以直接返回。切换玩法前请先在游戏菜单中结束当前会话。",
                                     recovery: sessionRecovery(for: applicationID))
                return
            }
            if let current = gameContexts[applicationID], sessions[applicationID] != nil {
                guard current.gameID == game.gameId, current.modeID == mode.id else {
                    issue = RuntimeIssue(title: "游戏仍在运行", message: "可以返回当前游戏继续，或在游戏菜单中结束后再切换玩法。",
                                         recovery: sessionRecovery(for: applicationID))
                    return
                }
                resumeGame(game.gameId, catalog: catalog, library: library)
                return
            }
            var app = market
                ?? CloudApplication(id: game.appId, name: game.name, description: game.description,
                                    websiteUrl: destination.absoluteString, logo: game.iconURL, category: "游戏", isOfficial: true)
            guard app.runtimeScope == "public", app.launchRestriction == nil,
                  app.audience != "owner", app.audience != "workshop", app.isPublic != false else {
                issue = RuntimeIssue(title: "暂时无法打开游戏", message: "请先在工坊确认这个游戏的访问条件。")
                return
            }
            app.websiteUrl = destination.absoluteString
            let principal = profileAccountID.map(WebProfileRepository.Principal.account) ?? .guest
            let legacy = try webProfiles.snapshot(for: principal, application: app)
            // New games share only the explicitly selected Play profile. A
            // game's already owned store always takes precedence for its data.
            let profileApplication = NativeGameHostEnvironment.previewProfileApplication ?? (legacy.active != nil || !legacy.retained.isEmpty ? app : play)
            let launchID = UUID()
            guard let canonicalURL = NativeGameLaunchURL.addingContext(to: destination, launchID: launchID,
                                                              gameID: game.gameId, modeID: mode.id) else {
                throw NativeGameError.invalidLaunch
            }
            if offlineReady && !isNetworkSatisfied, let cache = gameResources {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let server = try await LocalGameServer.shared.startLoopback(gameID: game.gameId, store: cache.offlineStore)
                        var localParts = URLComponents(url: server.loopbackOrigin.appendingPathComponent(String(destination.path.dropFirst())), resolvingAgainstBaseURL: false)!
                        localParts.queryItems = URLComponents(url: canonicalURL, resolvingAgainstBaseURL: false)?.queryItems
                        guard let localURL = localParts.url else { return }
                        self.localServerAppID = app.id
                        self.gameContexts[app.id] = GameContext(gameID: game.gameId, modeID: mode.id, launchID: launchID,
                            launchURL: localURL, profileApplication: profileApplication,
                            messageOrigin: server.loopbackOrigin, orientation: mode.orientation, identity: self.identityReset)
                        self.gameSessionStatuses[game.gameId] = NativeGameSessionStatus(gameID: game.gameId, modeID: mode.id,
                            launchID: launchID, startedAt: ProcessInfo.processInfo.systemUptime)
                        self.present(app, url: localURL, catalog: catalog, library: library)
                    } catch {
                        self.issue = RuntimeIssue(title: "离线启动失败", message: error.localizedDescription)
                    }
                }
                return
            }
            let url = NativeGameHostEnvironment.transportURL(canonicalURL)
            gameContexts[app.id] = GameContext(gameID: game.gameId, modeID: mode.id, launchID: launchID,
                launchURL: url, profileApplication: profileApplication,
                messageOrigin: NativeGameHostEnvironment.previewOrigin ?? NativeGameHostEnvironment.productionOrigin,
                orientation: mode.orientation, identity: identityReset)
            gameSessionStatuses[game.gameId] = NativeGameSessionStatus(gameID: game.gameId, modeID: mode.id,
                launchID: launchID, startedAt: ProcessInfo.processInfo.systemUptime)
            present(app, url: url, catalog: catalog, library: library)
        } catch {
            issue = RuntimeIssue(title: "暂时无法打开游戏", message: error.localizedDescription)
        }
    }

    func resumeGame(_ gameID: String, catalog: CatalogStore, library: HomeLibrary) {
        if let entry = gameContexts.first(where: { $0.value.gameID == gameID || resolvedGameID($0.value) == gameID }),
           let recovery = sessionRecovery(for: entry.key) {
            resumeSession(recovery, catalog: catalog, library: library)
        } else if let game = registeredGames.values.first(where: { $0.gameId == gameID }),
                  let app = applications.first(where: { registeredGame(for: $0)?.gameId == game.gameId }),
                  let recovery = sessionRecovery(for: app.id) {
            resumeSession(recovery, catalog: catalog, library: library)
        }
    }

    func canCreateGameRoom(catalog: CatalogStore) -> Bool {
        guard !isClearingIdentity else { issue = RuntimeIssue(title: "正在切换账号", message: "请稍后再创建房间。"); return false }
        guard let app = catalog.application(id: "play"), app.runtimeScope == "public", app.canOpenAsGuest,
              app.launchURL?.host?.lowercased() == "play.yunle.fun" else {
            issue = RuntimeIssue(title: "暂时无法创建房间", message: "请先刷新工坊中的云乐坊间应用资料，再试一次。")
            return false
        }
        if sessions["play"] != nil {
            if let context = gameContexts["play"], context.gameID == "room", let status = gameSessionStatuses[context.gameID], status.launchID == context.launchID,
               isClosedRoom(status) || (status.phase == .failed && status.room == nil) { return true }
            issue = RuntimeIssue(title: "云乐坊间仍在运行", message: "请先返回当前房间或游戏，或在菜单中结束后再创建新房间。",
                                 recovery: sessionRecovery(for: "play"))
            return false
        }
        return true
    }

    func openGameRoom(_ intent: NativeGameRoomIntent, catalog: CatalogStore, library: HomeLibrary) {
        invalidateOpenRequest()
        guard !isClearingIdentity else {
            issue = RuntimeIssue(title: "正在切换账号", message: "请稍后再打开房间。")
            return
        }
        // An ordinary Play page can navigate into a room without a native
        // lifecycle binding. Its current URL is a navigation hint, not a seat.
        if let retained = applications.first(where: { app in
            guard gameContexts[app.id] == nil, app.runtimeScope == "public",
                  app.launchURL?.host?.lowercased() == "play.yunle.fun" else { return false }
            return sessions[app.id]?.browser.currentDocumentURL.flatMap(NativeGameLaunchURL.publicURL)
                .flatMap(NativeGameRoomIntent.parse) == intent
        }), let recovery = sessionRecovery(for: retained.id) {
            resumeSession(recovery, catalog: catalog, library: library)
            return
        }
        let current = gameContexts.first { entry in
            guard let session = sessions[entry.key], entry.value.identity == identityReset else { return false }
            if let visibleRoom = session.browser.currentDocumentURL.flatMap(NativeGameLaunchURL.publicURL).flatMap(NativeGameRoomIntent.parse) {
                return visibleRoom == intent
            }
            if let room = gameSessionStatuses[entry.value.gameID]?.room {
                return room.inviteCode == intent.inviteCode && room.role == intent.role.rawValue
            }
            // A navigation failure may precede the first confirmed room event.
            return NativeGameLaunchURL.publicURL(entry.value.launchURL).flatMap(NativeGameRoomIntent.parse) == intent
        }
        if let current, let status = gameSessionStatuses[current.value.gameID] {
            if status.phase != .failed, !isClosedRoom(status) {
                resumeGame(current.value.gameID, catalog: catalog, library: library)
                return
            }
        }
        guard var app = catalog.application(id: "play"), app.runtimeScope == "public", app.canOpenAsGuest,
              app.launchURL?.host?.lowercased() == "play.yunle.fun" else {
            issue = RuntimeIssue(title: "暂时无法打开房间", message: "请先刷新工坊中的云乐坊间应用资料，再试一次。")
            return
        }
        // The selected room has not been resolved yet. Do not guess its game
        // or use a local record as proof that the caller still owns a seat.
        if sessions[app.id] != nil, current?.key != app.id {
            guard let occupied = gameContexts[app.id], occupied.gameID == "room",
                  occupied.identity == identityReset,
                  let status = gameSessionStatuses[occupied.gameID], status.launchID == occupied.launchID,
                  isClosedRoom(status) || (status.phase == .failed && status.room == nil) else {
                issue = RuntimeIssue(title: "云乐坊间仍在运行", message: "可以返回正在运行的房间或游戏继续，或在其菜单中结束后再打开其他房间。",
                                     recovery: sessionRecovery(for: app.id))
                return
            }
            // An ended or never-confirmed failed room can outlive its continue
            // entry after minimization. Retire only that container; a failed
            // page with a confirmed live room still needs explicit recovery/end.
            removeSession(app)
        }
        // A closed room needs a fresh operation and page, while its persistent
        // profile remains owned. Only the same intent inherits a legacy game's
        // profile; an unresolved different room selects the registered Play profile.
        let profileApplication = current?.value.profileApplication ?? NativeGameHostEnvironment.previewProfileApplication ?? app
        if let current, let old = applications.first(where: { $0.id == current.key }) { removeSession(old) }
        app.websiteUrl = intent.url.absoluteString
        let launchID = UUID()
        guard let canonicalURL = NativeGameLaunchURL.addingContext(to: intent.url, launchID: launchID,
                                                          gameID: "room", modeID: "online") else { return }
        let url = NativeGameHostEnvironment.transportURL(canonicalURL)
        gameContexts[app.id] = GameContext(gameID: "room", modeID: "online", launchID: launchID,
            launchURL: url, profileApplication: profileApplication,
            messageOrigin: NativeGameHostEnvironment.previewOrigin ?? NativeGameHostEnvironment.productionOrigin,
            orientation: nil, identity: identityReset)
        gameSessionStatuses["room"] = NativeGameSessionStatus(gameID: "room", modeID: "online", launchID: launchID,
            startedAt: ProcessInfo.processInfo.systemUptime)
        present(app, url: url, catalog: catalog, library: library)
    }

    private func isClosedRoom(_ status: NativeGameSessionStatus) -> Bool {
        status.phase == .roomLeft || ["left", "closed", "expired", "removed", "ended"].contains(status.room?.state ?? "")
    }

    private func receiveGameLifecycle(_ body: [String: Any], source: URL,
                                      applicationID: String, browser: WebViewController) {
        guard !isClearingIdentity, sessions[applicationID]?.browser === browser,
              let context = gameContexts[applicationID], context.identity == identityReset,
              var status = gameSessionStatuses[context.gameID],
              let event = NativeGameLifecycleEvent.parse(body, source: source, launchID: context.launchID,
                                                        gameID: context.gameID, modeID: context.modeID, expectedOrigin: context.messageOrigin) else { return }
        status.phase = event.state
        if let room = event.room {
            status.room = room
            let actualGameID = room.gameId ?? (context.gameID == "room" ? "" : context.gameID)
            onGameRoomConfirmed?(actualGameID, room, profileAccountID)
        }
        if event.state == .ready || event.state == .roomReady {
            browser.markGameReady()
            if event.state == .ready, status.readyMilliseconds == nil {
                status.readyMilliseconds = max(0, (ProcessInfo.processInfo.systemUptime - status.startedAt) * 1000)
                launchLogger.notice("game=\(context.gameID, privacy: .public) mode=\(context.modeID, privacy: .public) ready-ms=\(status.readyMilliseconds ?? 0, privacy: .public)")
            }
            if event.state == .roomReady, status.roomReadyMilliseconds == nil {
                status.roomReadyMilliseconds = max(0, (ProcessInfo.processInfo.systemUptime - status.startedAt) * 1000)
                launchLogger.notice("game=\(context.gameID, privacy: .public) room-connected-ms=\(status.roomReadyMilliseconds ?? 0, privacy: .public)")
            }
            let gameID = event.room?.gameId ?? status.room?.gameId ?? (context.gameID == "room" ? nil : context.gameID)
            if event.state == .ready, let gameID, isRegisteredGameID(gameID), status.recordedGameID != gameID {
                status.recordedGameID = gameID
                onGameReady?(gameID, context.modeID, profileAccountID)
            }
        }
        gameSessionStatuses[context.gameID] = status
        browser.updateRoomInviteControls()
    }

    private func roomForInvitation(applicationID: String, browser: WebViewController) -> NativeGameRoomIntent? {
        guard !isClearingIdentity, sessions[applicationID]?.browser === browser,
              let context = gameContexts[applicationID], context.identity == identityReset,
              let status = gameSessionStatuses[context.gameID], status.launchID == context.launchID,
              status.phase == .roomReady || status.phase == .roomState || status.phase == .ready,
              !isClosedRoom(status), let confirmed = status.room,
              let visible = browser.currentDocumentURL.flatMap(NativeGameLaunchURL.publicURL).flatMap(NativeGameRoomIntent.parse),
              visible.inviteCode == confirmed.inviteCode, confirmed.role == "player",
              let user = accounts?.user, user.isUsable, user.id == profileAccountID else { return nil }
        return try? NativeGameRoomIntent(input: confirmed.inviteCode)
    }

    func configureAccounts(_ accounts: AccountStore) {
        self.accounts = accounts
        if profileAccountID != accounts.user?.id { resetIdentity(to: accounts.user?.id) }
    }

    func configureCommerce(wallet: WalletStore, purchases: PurchaseCoordinator) {
        self.wallet = wallet; self.purchases = purchases
    }

    func acquire(_ app: CloudApplication, intent: ApplicationAcquisitionIntent, catalog: CatalogStore, library: HomeLibrary) {
        guard app.accessWorkshopID == nil, app.accessOwnerID == nil, app.personalMarketOwnerLogin == nil else { return }
        guard let accounts, let wallet, let purchases,
              var presenter = presentationRootController(), acquisitionController == nil, !isClearingIdentity else { return }
        let requestID = UUID(); acquisitionID = requestID
        let store = ApplicationAcquisitionStore(application: app, accounts: accounts)
        let page = UIHostingController(rootView: ApplicationAcquisitionView(store: store, intent: intent) { [weak self] permit in
            guard let self, self.acquisitionID == requestID, accounts.user?.isUsable == true, accounts.identityGeneration == permit.boundary.generation,
                  accounts.user?.id == permit.boundary.uid, !self.isClearingIdentity,
                  let page = self.acquisitionController, page.presentingViewController != nil, !page.isBeingDismissed else { return }
            if intent == .install {
                guard library.accountID == permit.boundary.uid else { return }
                library.add(permit.application)
                guard library.contains(permit.application) else { store.storageFailed(); return }
            }
            page.dismiss(animated: true) { [weak self] in
                guard let self, self.acquisitionID == requestID, accounts.user?.isUsable == true, accounts.identityGeneration == permit.boundary.generation,
                      accounts.user?.id == permit.boundary.uid, !self.isClearingIdentity else { return }
                if intent == .open, let url = permit.application.launchURL {
                    self.present(permit.application, url: url, catalog: catalog, library: library)
                }
            }
        }.environmentObject(accounts).environmentObject(wallet).environmentObject(purchases))
        page.modalPresentationStyle = .pageSheet
        while let presented = presenter.presentedViewController { presenter = presented }
        guard !presenter.isBeingDismissed, !presenter.isBeingPresented else { return }
        invalidateOpenRequest()
        acquisitionController = page
        presenter.present(page, animated: true)
    }

    func open(_ app: CloudApplication, catalog: CatalogStore, library: HomeLibrary) {
        // A handled new intent, including an unavailable application, must not
        // later be replaced by an earlier asynchronous publication lookup.
        invalidateOpenRequest()
        if app.runtimeScope == "public", app.canOpenAsGuest,
           let game = registeredGame(for: app), let url = app.launchURL,
           url.host?.lowercased() == "play.yunle.fun",
           url.path == "/games/\(game.gameId)" || url.path.hasPrefix("/games/\(game.gameId)/") {
            if gameContexts[app.id] != nil, sessions[app.id] != nil {
                resumeGame(game.gameId, catalog: catalog, library: library)
                return
            }
            let mode = game.availableModes.first(where: { $0.id == "computer" })
                ?? game.availableModes.first(where: { $0.id == "local" }) ?? game.availableModes.first
            if let mode {
                openGame(game, mode: mode, catalog: catalog, library: library)
                return
            }
        }
        guard app.isUnavailable != true else {
            unavailableApplication = app
            return
        }
        guard !isClearingIdentity else {
            issue = RuntimeIssue(title: "正在切换账号", message: "请稍后再打开应用。")
            return
        }
        if app.personalMarketOwnerLogin != nil {
            let identity = identityReset, operationID = UUID()
            scopedOpenID = operationID; verifyingScopedApplicationID = app.id
            scopedOpenTask = Task { [weak self] in
                guard let self else { return }
                defer { if self.scopedOpenID == operationID { self.verifyingScopedApplicationID = nil; self.scopedOpenTask = nil } }
                do {
                    let current = try await PersonalMarketLaunchAuthorization(service: self.personalMarketService).resolve(app)
                    guard !Task.isCancelled, self.scopedOpenID == operationID, self.identityReset == identity,
                          !self.isClearingIdentity, let url = current.launchURL else { return }
                    self.present(current, url: url, catalog: catalog, library: library)
                } catch {
                    guard !Task.isCancelled, self.scopedOpenID == operationID, self.identityReset == identity else { return }
                    self.issue = RuntimeIssue(title: "无法打开作者作品", message: (error as? DeveloperProfileError)?.message ?? DeveloperProfileError.unavailable.message)
                }
            }
            return
        }
        if app.accessWorkshopID != nil || app.accessOwnerID != nil {
            guard let accounts, let uid = accounts.user?.id, accounts.user?.isUsable == true else {
                issue = RuntimeIssue(title: "请先登录", message: app.accessOwnerID != nil ? "登录作品所属账号后再预览。" : "登录工坊坊客账号后再打开这个应用。")
                return
            }
            scopedOpenTask?.cancel()
            let boundary = AccountRequestBoundary(uid: uid, generation: accounts.identityGeneration)
            let operationID = UUID(); scopedOpenID = operationID; verifyingScopedApplicationID = app.id
            scopedOpenTask = Task { [weak self] in
                guard let self else { return }
                defer { if self.scopedOpenID == operationID { self.verifyingScopedApplicationID = nil; self.scopedOpenTask = nil } }
                do {
                    let current: CloudApplication
                    if app.accessOwnerID != nil {
                        current = try await OwnerPreviewAuthorization(accounts: accounts, service: self.publishingService).resolve(app, boundary: boundary)
                    } else {
                        current = try await WorkshopLaunchAuthorization(accounts: accounts).resolve(app, boundary: boundary)
                    }
                    guard !Task.isCancelled, self.scopedOpenID == operationID,
                          accounts.identityGeneration == boundary.generation, !self.isClearingIdentity,
                          let url = current.launchURL else { return }
                    self.present(current, url: url, catalog: catalog, library: library)
                } catch {
                    guard !Task.isCancelled, self.scopedOpenID == operationID,
                          accounts.identityGeneration == boundary.generation else { return }
                    self.issue = RuntimeIssue(title: "无法打开作品", message: app.accessOwnerID != nil ? PublishingError.message(for: error) : WorkshopError.message(for: error))
                }
            }
            return
        }
        guard app.canOpenAsGuest, let url = app.launchURL else {
            if app.launchURL != nil {
                acquire(app, intent: .open, catalog: catalog, library: library)
                return
            }
            issue = RuntimeIssue(title: app.accessLabel ?? "暂时无法打开",
                                 message: app.accessLabel == nil ? "这个应用暂时没有可用的网址。" : "请先确认这个应用的使用权限。")
            return
        }
        present(app, url: url, catalog: catalog, library: library)
    }

    func open(_ app: CloudApplication, targetURL: URL, catalog: CatalogStore, library: HomeLibrary) {
        invalidateOpenRequest()
        guard app.isUnavailable != true else {
            unavailableApplication = app
            return
        }
        guard !isClearingIdentity else {
            issue = RuntimeIssue(title: "正在切换账号", message: "请稍后再打开应用。")
            return
        }
        guard app.accessWorkshopID == nil,
              app.accessOwnerID == nil,
              app.personalMarketOwnerLogin == nil,
              let baseURL = app.launchURL,
              let baseParts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let targetParts = URLComponents(url: targetURL, resolvingAgainstBaseURL: false),
              baseParts.scheme?.lowercased() == "https",
              targetParts.scheme?.lowercased() == "https",
              let baseHost = baseParts.host?.lowercased(), !baseHost.isEmpty,
              targetParts.host?.lowercased() == baseHost,
              (targetParts.port ?? 443) == (baseParts.port ?? 443),
              targetParts.user == nil, targetParts.password == nil,
              NativeLink.isSafeRelativePath(targetParts.path.isEmpty ? "/" : targetParts.path) else {
            issue = RuntimeIssue(title: "无法打开链接", message: "目标页面不属于该应用。")
            return
        }
        let basePath = NativeLink.normalizedBasePath(baseParts.path)
        let targetPath = targetParts.path.isEmpty ? "/" : targetParts.path
        if basePath != "/", targetPath != basePath, !targetPath.hasPrefix(basePath + "/") {
            issue = RuntimeIssue(title: "无法打开链接", message: "目标页面不属于该应用。")
            return
        }
        guard app.canOpenAsGuest else {
            acquire(app, intent: .open, catalog: catalog, library: library)
            return
        }
        present(app, url: targetURL, catalog: catalog, library: library)
    }

    private func present(_ app: CloudApplication, url: URL, catalog: CatalogStore, library: HomeLibrary) {
        pendingOpen = PendingOpen(application: app, url: url, catalog: catalog, library: library, identity: identityReset)
        drainPendingOpen()
    }

    private func invalidateOpenRequest() {
        scopedOpenTask?.cancel(); scopedOpenID = UUID(); scopedOpenTask = nil
        verifyingScopedApplicationID = nil; pendingOpen = nil
        unavailableApplication = nil
    }

    private func drainPendingOpen() {
        guard presentationTransition == nil, !isClearingIdentity, let request = pendingOpen else { return }
        guard request.identity == identityReset else { pendingOpen = nil; return }
        guard let presenter = presentationRootController() else {
            pendingOpen = nil
            issue = RuntimeIssue(title: "暂时无法打开", message: "请稍后再试。")
            return
        }
        if let saved = sessions[request.application.id], presenter.presentedViewController === saved.presentation,
           saved.browser.url == request.url,
           applications.first(where: { $0.id == request.application.id })?.runtimeScope == request.application.runtimeScope {
            pendingOpen = nil
            return
        }
        if let presented = presenter.presentedViewController {
            let transition = UUID()
            presentationTransition = transition
            if presented.isBeingPresented || presented.isBeingDismissed {
                guard let coordinator = presented.transitionCoordinator,
                      coordinator.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.finishPresentation(transition) }) else {
                    presentationTransition = nil; pendingOpen = nil
                    issue = RuntimeIssue(title: "界面正在切换", message: "请稍后再打开应用。")
                    return
                }
            } else {
                for session in sessions.values where session.presentation.presentingViewController != nil {
                    session.browser.cancelPendingAuthorizations()
                    session.presentation.prepareDismissTransition()
                }
                // Dismiss from the owner of the entire hierarchy, including first-party sheets.
                presenter.dismiss(animated: true) { [weak self] in self?.finishPresentation(transition) }
            }
            return
        }
        pendingOpen = nil
        showSession(request, from: presenter)
    }

    private func finishPresentation(_ transition: UUID) {
        guard presentationTransition == transition else { return }
        presentationTransition = nil
        drainPendingOpen()
    }

    private func presentationRootController() -> UIViewController? {
        guard let anchor else { return nil }
        if let window = anchor.viewIfLoaded?.window { presentationWindow = window }
        guard let root = presentationWindow?.rootViewController else { return nil }
        // Full-screen presentation removes the covered anchor's view from its window.
        // Its containment must still belong to this root before using the cached window.
        var ancestor = anchor
        while let parent = ancestor.parent { ancestor = parent }
        return ancestor === root ? root : nil
    }

    private func showSession(_ request: PendingOpen, from presenter: UIViewController) {
        let app = request.application, url = request.url, catalog = request.catalog, library = request.library
        if let saved = sessions[app.id], saved.browser.url != url || applications.first(where: { $0.id == app.id })?.runtimeScope != app.runtimeScope {
            removeSession(app)
        }
        let controller: WebViewController
        if let saved = sessions[app.id] {
            if saved.presentation.presentingViewController != nil { return }
            controller = saved.browser
        } else {
            controller = WebViewController()
            var profile: WebProfileRepository.Selection?
            if #available(iOS 17, *) {
                do {
                    let selected = try webProfiles.select(profileAccountID.map(WebProfileRepository.Principal.account) ?? .guest,
                                                         application: gameContexts[app.id]?.profileApplication ?? app)
                    profile = selected
                    controller.websiteDataStore = WKWebsiteDataStore(forIdentifier: selected.identifier)
                    if let origin = ApplicationStaticResourcePolicy.origin(for: url) {
                        applicationCache.staticResources.register(selected.identifier, origin: origin)
                    }
                } catch {
                    issue = RuntimeIssue(title: "无法安全打开应用", message: "原有应用数据已保留。请稍后重试。")
                    return
                }
            }
            // iOS 16 remains on the existing compatibility path until its
            // persistent isolation and migration policy is implemented.
            let usesPlayAccount = app.runtimeScope == "public" && url.scheme == "https"
                && url.host?.lowercased() == "play.yunle.fun" && (url.port == nil || url.port == 443)
                && url.user == nil && url.password == nil
                && (gameContexts[app.id]?.modeID ?? "online") == "online"
            if usesPlayAccount, controller.websiteDataStore == nil {
                controller.websiteDataStore = .nonPersistent()
            }
            if #available(iOS 17, *), !usesPlayAccount, let profile, let store = controller.websiteDataStore,
               store.identifier == profile.identifier, let site = WebAuthorizationSite(launchURL: url), let accounts {
                controller.webAuthorization = WebAuthorizationCoordinator(site: site, store: store, accounts: accounts, profileID: profileAccountID) {
                    [weak self, weak catalog, weak library] in
                    guard let self, let catalog, let library else { return }
                    self.open(app, catalog: catalog, library: library)
                }
            }
            controller.url = url
            if let game = gameContexts[app.id] {
                controller.usesGameInteractionPolicy = true
                controller.gameInteractionSettings = gameInteractionSettings
                controller.showsApplicationDetails = catalog.application(id: app.id) != nil
                controller.publicLinkURL = { NativeGameLaunchURL.publicURL($0) ?? NativeGameLaunchURL.publicURL(url) }
                controller.gameLifecycleOrigin = game.messageOrigin
                controller.preferredGameOrientation = game.orientation
                controller.hostsPaperStar = game.gameID == "paper-star"
                // Keep edge drag input on the playfield in Star Paper. The explicit back button still uses WebKit history.
                controller.allowsWebHistorySwipe = game.gameID != "paper-star"
                controller.roomForInvitation = { [weak self, weak controller] in
                    guard let self, let controller else { return nil }
                    return self.roomForInvitation(applicationID: app.id, browser: controller)
                }
                controller.makeRoomInvitePicker = { [weak self, weak controller] room in
                    guard let self, let controller, let accounts = self.accounts else { return nil }
                    let generation = accounts.identityGeneration
                    let gameID = self.resolvedGameID(game)
                    let name = self.registeredGames.values.first { $0.gameId == gameID }?.name
                    return UIHostingController(rootView: RoomInvitePicker(accounts: accounts, service: self.roomInviteService,
                                                                          room: room, gameName: name) { [weak controller, weak accounts] in
                        guard accounts?.identityGeneration == generation else { return nil }
                        return controller?.roomForInvitation?()
                    })
                }
                controller.onGameLifecycleMessage = { [weak self, weak controller] body, source in
                    guard let self, let controller else { return }
                    self.receiveGameLifecycle(body, source: source, applicationID: app.id, browser: controller)
                }
                controller.onGameNavigationFailure = { [weak self, weak controller] in
                    guard let self, let controller, self.sessions[app.id]?.browser === controller,
                          let game = self.gameContexts[app.id], game.identity == self.identityReset else { return }
                    self.gameSessionStatuses[game.gameID]?.phase = .failed
                    controller.updateRoomInviteControls()
                }
            }
            let identity = identityReset
            controller.initialContentLoader = { [weak self, weak controller] web, url, prepared in
                Task { @MainActor [weak self, weak controller] in
                    defer { prepared() }
                    guard let self, let controller else { return }
                    if usesPlayAccount, let accounts = self.accounts,
                       let uid = self.profileAccountID, accounts.user?.id == uid, accounts.user?.isUsable == true {
                        let access = AccountRequestAccess<NativeRoomCreationError>(accounts: accounts)
                        let boundary = access.boundary
                        let cookie = try? await access.perform(boundary: boundary) { account in
                            try await NativeRoomCreationService().exchangeSession(account)
                        }
                        guard self.identityReset == identity, access.isCurrent(boundary),
                              self.sessions[app.id]?.browser === controller else { return }
                        let store = web.configuration.websiteDataStore.httpCookieStore
                        if let cookie {
                            await store.setCookie(cookie)
                        } else {
                            // Never fall back to a different identity left by web login.
                            for old in await store.allCookies() where old.name == "__Host-ylf_play_session"
                                && old.domain == NativeRoomCreationService.api.host {
                                await store.delete(old)
                            }
                        }
                        guard self.identityReset == identity, access.isCurrent(boundary),
                              self.sessions[app.id]?.browser === controller else { return }
                    }
                    if let game = self.gameContexts[app.id] {
                        guard self.identityReset == game.identity, self.sessions[app.id]?.browser === controller else { return }
                        if game.modeID != "online", url.host != "127.0.0.1",
                           let cache = self.gameResources, cache.hasOfflineBundle(gameID: game.gameID) {
                            controller.initialContentFailure = { [weak self, weak controller] web in
                                guard let self, let controller, self.identityReset == identity,
                                      self.sessions[app.id]?.browser === controller else { return }
                                Task { @MainActor [weak self, weak controller] in
                                    guard let self, let controller else { return }
                                    guard let server = try? await LocalGameServer.shared.startLoopback(gameID: game.gameID, store: cache.offlineStore) else { return }
                                    var localParts = URLComponents(url: server.loopbackOrigin.appendingPathComponent(String(url.path.dropFirst())), resolvingAgainstBaseURL: false)!
                                    localParts.queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                                    guard let localURL = localParts.url else { return }
                                    self.localServerAppID = app.id
                                    controller.enableLocalLifecycleOrigin(server.loopbackOrigin)
                                    self.gameContexts[app.id] = GameContext(gameID: game.gameID, modeID: game.modeID,
                                        launchID: game.launchID, launchURL: localURL,
                                        profileApplication: game.profileApplication,
                                        messageOrigin: server.loopbackOrigin, orientation: game.orientation, identity: game.identity)
                                    web.load(URLRequest(url: localURL))
                                }
                            }
                        }
                        // Game resources use the selected persistent WebKit
                        // network cache. Never load an archived gameplay page.
                        self.applicationCache.sessionStarted(app, revision: nil)
                        web.load(URLRequest(url: url))
                        return
                    }
                    let snapshot: (entry: ApplicationCacheEntry, archive: Data)?
                    var unreadable: Error?
                    do { snapshot = try await self.applicationCache.repository.snapshot(for: app) }
                    catch { snapshot = nil; unreadable = error }
                    guard self.identityReset == identity, self.sessions[app.id]?.browser === controller else { return }
                    if #available(iOS 17, *), ApplicationStaticResourcePolicy.supports(app) {
                        // Always navigate to the live server. Only public subresources
                        // can come from the selected account/application's HTTP cache.
                        let receipt = snapshot.flatMap { try? JSONDecoder().decode(ApplicationStaticResourceReceipt.self, from: $0.archive) }
                        let matches = receipt?.profileIdentifier == web.configuration.websiteDataStore.identifier
                        self.applicationCache.sessionStarted(app, revision: matches ? snapshot?.entry.downloadedAt : nil)
                        self.launchLogger.notice("application=\(app.id, privacy: .public) source=live-page public-resource-cache=\(matches, privacy: .public)")
                        web.load(ApplicationStaticResourcePolicy.navigationRequest(to: url))
                        return
                    }
                    self.applicationCache.sessionStarted(app, revision: snapshot?.entry.downloadedAt)
                    if let snapshot {
                        controller.initialContentFailure = { [weak self, weak controller] web in
                            guard let self, let controller, self.identityReset == identity,
                                  self.sessions[app.id]?.browser === controller else { return }
                            self.launchLogger.error("application=\(app.id, privacy: .public) source=network reason=archive-load-failed")
                            self.applicationCache.sessionStarted(app, revision: nil)
                            web.load(URLRequest(url: url))
                        }
                        self.launchLogger.notice("application=\(app.id, privacy: .public) source=archive bytes=\(snapshot.entry.byteCount, privacy: .public) resources=\(snapshot.entry.resourceCount, privacy: .public) downloaded-at=\(snapshot.entry.downloadedAt.timeIntervalSince1970, privacy: .public)")
                        web.load(snapshot.archive, mimeType: "application/x-webarchive", characterEncodingName: "UTF-8", baseURL: url)
                    } else {
                        if let unreadable {
                            let failure = unreadable as NSError
                            self.launchLogger.error("application=\(app.id, privacy: .public) source=network reason=cache-unreadable error-domain=\(failure.domain, privacy: .public) error-code=\(failure.code, privacy: .public)")
                        } else {
                            let reason = ApplicationCacheEntry.supports(app) ? "not-downloaded" : "unsupported"
                            self.launchLogger.notice("application=\(app.id, privacy: .public) source=network reason=\(reason, privacy: .public)")
                        }
                        web.load(URLRequest(url: url))
                    }
                }
            }
            controller.displayMode = .titlebar
            controller.usesSystemNavigationBar = true
            controller.onClose = { [weak self, weak controller] in
                guard let self, let controller, self.sessions[app.id]?.browser === controller else { return }
                self.end(app)
            }
            controller.onMinimize = { [weak self, weak controller] in
                guard let self, let controller, !self.isClearingIdentity, self.sessions[app.id]?.browser === controller else { return }
                controller.cancelPendingAuthorizations()
                self.markRecent(self.applications.first(where: { $0.id == app.id }) ?? app)
            }
            controller.localPageFactory = { [weak self] path, kind, target in
                guard let self else { return UIViewController() }
                let current = self.applications.first(where: { $0.id == app.id }) ?? app
                if kind == "developer-sheet" {
                    let login = String(path.split(separator: "/").last ?? "").removingPercentEncoding ?? ""
                    return self.localPage(DeveloperApplicationsView(login: login), applicationID: app.id, runtimeScope: current.runtimeScope,
                                          launchURL: current.launchURL, catalog: catalog, library: library)
                }
                if target == "reviews", current.personalMarketOwnerLogin == nil {
                    return self.localPage(ApplicationReviewsView(application: current), applicationID: app.id, runtimeScope: current.runtimeScope,
                                          launchURL: current.launchURL, catalog: catalog, library: library)
                }
                return self.localPage(ApplicationDetailView(application: current), applicationID: app.id, runtimeScope: current.runtimeScope,
                                      launchURL: current.launchURL, catalog: catalog, library: library)
            }
            let navigation = NativeWebNavigationController(rootViewController: controller)
            navigation.modalPresentationStyle = .fullScreen
            sessions[app.id] = Session(browser: controller, presentation: navigation, profile: profile)
        }
        controller.localMenuPageFactory = { [weak self, weak controller] currentURL, perform in
            guard let self, let controller, let accounts = self.accounts,
                  self.sessions[app.id]?.browser === controller, !self.isClearingIdentity else { return nil }
            let identity = self.identityReset
            let generation = accounts.identityGeneration
            let current = self.applications.first(where: { $0.id == app.id }) ?? app
            let menu = NativeApplicationMenuView(application: current, currentURL: currentURL,
                                                 hasMarketEntry: catalog.application(id: app.id) != nil,
                                                 isGame: self.gameContexts[app.id] != nil, perform: perform)
                .environmentObject(catalog).environmentObject(library)
                .environmentObject(self).environmentObject(accounts)
            return WebAppMenuPage(controller: UIHostingController(rootView: menu), isCurrent: { [weak self, weak controller] in
                guard let self, let controller else { return false }
                return self.identityReset == identity && !self.isClearingIdentity
                    && accounts.identityGeneration == generation && self.sessions[app.id]?.browser === controller
            })
        }
        controller.customTitle = app.name
        controller.extraTrustedHosts = app.runtimeTrustedHosts
        controller.appInfo = WebAppInfo(
            id: app.id, slug: app.publicKey, name: app.name, emoji: app.emoji ?? "",
            logo: app.iconCandidates(dark: false, downloaded: CatalogIconStore.shared.assets).first?.url.absoluteString ?? "", themeColor: app.themeColor ?? "#007AFF",
            description: app.summary, category: app.browseCategory,
            developer: app.personalMarketOwnerLogin ?? app.ownerLogin ?? "", developerName: app.developerName ?? "",
            rating: app.displayRating ?? 0, ratingCount: app.ratingCount ?? 0)
        markRecent(app)
        evictIfNeeded(except: app.id)
        guard let session = sessions[app.id] else { return }
        let transition = UUID()
        presentationTransition = transition
        presenter.present(session.presentation, animated: true) { [weak self] in self?.finishPresentation(transition) }
        // Games without a market entry have their own recent list. Do not
        // introduce an unresolvable ID into the user's cloud-synced library.
        if gameContexts[app.id] == nil || (NativeGameHostEnvironment.previewOrigin == nil && catalog.application(id: app.id) != nil) {
            library.recordUse(app)
        }
    }

    func thumbnail(for app: CloudApplication) -> UIImage? {
        guard !isClearingIdentity else { return nil }
        return sessions[app.id]?.browser.sessionThumbnail
    }

    func end(_ app: CloudApplication) {
        if verifyingScopedApplicationID == app.id { invalidateOpenRequest() }
        if pendingOpen?.application.id == app.id { pendingOpen = nil }
        guard let session = sessions[app.id] else { return }
        session.presentation.prepareDismissTransition()
        session.presentation.presentingViewController?.dismiss(animated: true)
        removeSession(app)
    }

    func revealHostForNavigation(_ navigate: @escaping () -> Void) {
        guard let root = presentationRootController(), let presented = root.presentedViewController,
              let session = sessions.values.first(where: { $0.presentation === presented })
        else { navigate(); return }
        if presented.isBeingPresented || presented.isBeingDismissed,
           let transition = presented.transitionCoordinator,
           transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
               self?.revealHostForNavigation(navigate)
           }) { return }
        session.browser.onMinimize?()
        session.presentation.prepareDismissTransition()
        root.dismiss(animated: true, completion: navigate)
    }

    func retireAccount(_ id: String) throws {
        if #available(iOS 17, *) { try webProfiles.retire(id) }
    }

    struct ProfileRecoverySnapshot {
        let application: CloudApplication
        let profileApplication: CloudApplication
        let boundary: AccountRequestBoundary
        let profiles: WebProfileRepository.Snapshot
    }

    func profileRecovery(for application: CloudApplication) throws -> ProfileRecoverySnapshot {
        guard #available(iOS 17, *), let accounts, let user = accounts.user, user.isUsable,
              profileAccountID == user.id, !isClearingIdentity else { throw AccountError.sessionChanged }
        let profileApplication = gameContexts[application.id]?.profileApplication ?? application
        return ProfileRecoverySnapshot(application: application, profileApplication: profileApplication,
            boundary: AccountRequestBoundary(uid: user.id, generation: accounts.identityGeneration),
            profiles: try webProfiles.snapshot(for: .account(user.id), application: profileApplication))
    }

    func restoreWebProfile(_ selected: WebProfileRepository.Selection, from snapshot: ProfileRecoverySnapshot) throws {
        guard #available(iOS 17, *), let accounts, let user = accounts.user, user.isUsable,
              snapshot.boundary == AccountRequestBoundary(uid: user.id, generation: accounts.identityGeneration),
              profileAccountID == user.id, !isClearingIdentity else { throw AccountError.sessionChanged }
        try webProfiles.activateRetained(selected, accountID: user.id, application: snapshot.profileApplication,
                                        replacing: snapshot.profiles.active)
        // The previous store remains retained. Close its page only after the
        // durable swap succeeds; reopening still goes through normal access checks.
        end(snapshot.application)
    }

    func resetIdentity(to id: String? = nil) {
        unavailableApplication = nil
        preparedGameStores.removeAll()
        profileAccountID = id
        scopedOpenID = UUID(); scopedOpenTask?.cancel(); scopedOpenTask = nil; verifyingScopedApplicationID = nil
        let reset = UUID()
        identityReset = reset
        pendingOpen = nil
        isClearingIdentity = true
        for session in sessions.values {
            session.browser.cancelPendingAuthorizations()
            session.presentation.presentingViewController?.dismiss(animated: false)
        }
        if localServerAppID != nil {
            LocalGameServer.shared.stop()
            localServerAppID = nil
        }
        sessions.removeAll()
        gameContexts.removeAll()
        gameSessionStatuses.removeAll()
        for app in applications { applicationCache.sessionEnded(app) }
        applications.removeAll()
        issue = nil
        let complete: () -> Void = { [weak self] in
            guard let self, self.identityReset == reset else { return }
            self.isClearingIdentity = false
            self.drainPendingOpen()
        }
        if #available(iOS 17, *) {
            complete()
        } else { HostIdentitySessions.clear(completion: complete) }
    }

    private func removeSession(_ app: CloudApplication) {
        if localServerAppID == app.id {
            LocalGameServer.shared.stop()
            localServerAppID = nil
        }
        if let game = gameContexts.removeValue(forKey: app.id) { gameSessionStatuses[game.gameID] = nil }
        applicationCache.sessionEnded(applications.first(where: { $0.id == app.id }) ?? app)
        sessions.removeValue(forKey: app.id)?.browser.cancelPendingAuthorizations()
        applications.removeAll { $0.id == app.id }
    }

    private func localPage<Content: View>(_ content: Content, applicationID: String, runtimeScope: String, launchURL: URL?, catalog: CatalogStore, library: HomeLibrary) -> UIViewController {
        guard let accounts else {
            return UIHostingController(rootView: Text("账号服务暂时不可用，请返回主界面重试。").padding())
        }
        return UIHostingController(rootView: RuntimeLocalPage(content: content, applicationID: applicationID, runtimeScope: runtimeScope, launchURL: launchURL)
            .environmentObject(catalog).environmentObject(library).environmentObject(self).environmentObject(accounts))
    }

    private func markRecent(_ app: CloudApplication) {
        if applications.first == app { return }
        applications.removeAll { $0.id == app.id }
        applications.insert(app, at: 0)
    }

    private func evictIfNeeded(except activeID: String) {
        while sessions.count > limit {
            guard let oldest = applications.last(where: {
                $0.id != activeID && sessions[$0.id]?.presentation.presentingViewController == nil
            }) else { return }
            end(oldest)
        }
    }

    private func releasePausedSessions() {
        let hasForeground = sessions.values.contains { $0.presentation.presentingViewController != nil }
        let keep = hasForeground ? nil : applications.first?.id
        for app in applications where app.id != keep && sessions[app.id]?.presentation.presentingViewController == nil { end(app) }
    }
}

private extension WebGameInteractionSettings {
    static let defaultsKey = "native.game-interactions.v2"

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    static func load(from defaults: UserDefaults) -> Self {
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: defaultsKey), let settings = try? decoder.decode(Self.self, from: data) {
            return settings
        }

        struct LegacySettings: Decodable {
            let allowsPageBounce: Bool
            let allowsLongPress: Bool
        }
        let savedGames = defaults.dictionaryRepresentation().compactMap { key, value -> LegacySettings? in
            guard key.hasPrefix("native.game-interactions.v1."), let data = value as? Data else { return nil }
            return try? decoder.decode(LegacySettings.self, from: data)
        }
        var settings = Self()
        // Keep each choice that agreed across saved games. Conflicts use the off default.
        if !savedGames.isEmpty {
            settings.allowsPageBounce = savedGames.allSatisfy(\.allowsPageBounce)
            settings.allowsLongPress = savedGames.allSatisfy(\.allowsLongPress)
        }
        settings.save(to: defaults)
        return settings
    }
}

struct LandscapeDismissSnapshot {
    let view: UIView
    let size: CGSize
    let orientation: UIInterfaceOrientation
}

@MainActor
private enum LandscapeMotion {
    static let scale: CGFloat = 0.94

    static func duration(_ context: UIViewControllerContextTransitioning?) -> TimeInterval {
        guard UIView.areAnimationsEnabled, context?.isAnimated != false else { return 0 }
        return UIAccessibility.isReduceMotionEnabled ? 0.16 : 0.26
    }

    static func animator(duration: TimeInterval) -> UIViewPropertyAnimator {
        UIViewPropertyAnimator(
            duration: duration,
            controlPoint1: CGPoint(x: 0.24, y: 0.62),
            controlPoint2: CGPoint(x: 0.36, y: 1)
        )
    }
}

@MainActor
final class LandscapePresentAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        LandscapeMotion.duration(transitionContext)
    }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        guard let controller = context.viewController(forKey: .to),
              let game = context.view(forKey: .to) ?? controller.view else {
            context.completeTransition(false)
            return
        }

        let container = context.containerView
        let frame = context.finalFrame(for: controller)
        game.frame = frame.isEmpty ? container.bounds : frame
        container.addSubview(game)
        game.layoutIfNeeded()

        let duration = transitionDuration(using: context)
        guard duration > 0 else {
            context.completeTransition(!context.transitionWasCancelled)
            return
        }

        // Keep UIKit's orientation transform intact when returning to a retained game.
        let transform = game.transform
        let alpha = game.alpha
        game.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled {
            game.transform = transform.scaledBy(x: LandscapeMotion.scale, y: LandscapeMotion.scale)
        }
        let animator = LandscapeMotion.animator(duration: duration)
        animator.addAnimations {
            game.transform = transform
            game.alpha = alpha
        }
        animator.addCompletion { _ in
            if context.transitionWasCancelled { game.removeFromSuperview() }
            context.completeTransition(!context.transitionWasCancelled)
        }
        animator.startAnimation()
    }
}

@MainActor
final class LandscapeDismissAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let prepared: LandscapeDismissSnapshot?

    init(prepared: LandscapeDismissSnapshot?) {
        self.prepared = prepared
        super.init()
    }

    static func rotationAngle(from initial: UIInterfaceOrientation, to final: UIInterfaceOrientation) -> CGFloat {
        func angle(for orientation: UIInterfaceOrientation) -> CGFloat {
            switch orientation {
            case .landscapeRight: return .pi / 2
            case .portraitUpsideDown: return .pi
            case .landscapeLeft: return -.pi / 2
            default: return 0
            }
        }
        var delta = angle(for: initial) - angle(for: final)
        while delta > .pi { delta -= 2 * .pi }
        while delta <= -.pi { delta += 2 * .pi }
        return delta
    }

    static func resolvedFinalOrientation(
        containerBounds: CGRect,
        sceneOrientation: UIInterfaceOrientation?,
        initialOrientation: UIInterfaceOrientation
    ) -> UIInterfaceOrientation {
        let isBoundsLandscape = containerBounds.width > containerBounds.height
        if let sceneOrientation, sceneOrientation != .unknown,
           sceneOrientation.isLandscape == isBoundsLandscape || containerBounds.width == containerBounds.height {
            return sceneOrientation
        }
        if containerBounds.height > containerBounds.width {
            return .portrait
        }
        return initialOrientation
    }

    static func targetTransform(
        initialTransform: CGAffineTransform,
        rotation: CGFloat,
        initialSize: CGSize
    ) -> CGAffineTransform {
        let verticalTravel: CGFloat = rotation == 0
            ? min(initialSize.height * 0.04, 18)
            : 0
        return CGAffineTransform(scaleX: LandscapeMotion.scale, y: LandscapeMotion.scale)
            .concatenating(initialTransform)
            .concatenating(CGAffineTransform(translationX: 0, y: verticalTravel))
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        LandscapeMotion.duration(transitionContext)
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        let containerView = transitionContext.containerView
        let fromView = transitionContext.view(forKey: .from) ?? transitionContext.viewController(forKey: .from)?.view
        let toVC = transitionContext.viewController(forKey: .to)
        let toView = transitionContext.view(forKey: .to) ?? toVC?.view

        if let toView {
            if let toVC {
                let finalFrame = transitionContext.finalFrame(for: toVC)
                toView.frame = finalFrame.isEmpty ? containerView.bounds : finalFrame
            } else {
                toView.frame = containerView.bounds
            }
            if toView.superview !== containerView {
                containerView.insertSubview(toView, at: 0)
            } else {
                containerView.sendSubviewToBack(toView)
            }
            toView.layoutIfNeeded()
        }

        guard transitionContext.isAnimated, UIView.areAnimationsEnabled else {
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            return
        }

        let duration = transitionDuration(using: transitionContext)
        let snapshotView: UIView?
        let initialSize: CGSize
        let initialOrientation: UIInterfaceOrientation

        if let prepared {
            snapshotView = prepared.view
            initialSize = prepared.size
            initialOrientation = prepared.orientation
        } else if let fromView,
                  fromView.bounds.width > 0,
                  fromView.bounds.height > 0,
                  let fallbackSnapshot = fromView.snapshotView(afterScreenUpdates: false) {
            snapshotView = fallbackSnapshot
            initialSize = fromView.bounds.size
            let sceneOrientation = containerView.window?.windowScene?.interfaceOrientation
            let isFromLandscape = fromView.bounds.width > fromView.bounds.height
            if let sceneOrientation, sceneOrientation != .unknown,
               sceneOrientation.isLandscape == isFromLandscape || fromView.bounds.width == fromView.bounds.height {
                initialOrientation = sceneOrientation
            } else {
                initialOrientation = isFromLandscape ? .landscapeRight : .portrait
            }
        } else {
            snapshotView = nil
            initialSize = fromView?.bounds.size ?? containerView.bounds.size
            initialOrientation = .portrait
        }

        guard let snapshotView, initialSize.width > 0, initialSize.height > 0 else {
            let fromWasHidden = fromView?.isHidden ?? false
            let fromOriginalAlpha = fromView?.alpha ?? 1
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                fromView?.alpha = 0
            } completion: { _ in
                fromView?.isHidden = fromWasHidden
                fromView?.alpha = fromOriginalAlpha
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            }
            return
        }

        let scrim = UIView(frame: containerView.bounds)
        scrim.backgroundColor = .black
        scrim.alpha = 0.20
        scrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        containerView.addSubview(scrim)

        let card = UIView(frame: CGRect(origin: .zero, size: initialSize))
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = fromView?.backgroundColor ?? .systemBackground
        card.clipsToBounds = true
        card.layer.cornerCurve = .continuous
        card.layer.cornerRadius = 0

        snapshotView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(snapshotView)
        containerView.addSubview(card)

        NSLayoutConstraint.activate([
            snapshotView.topAnchor.constraint(equalTo: card.topAnchor),
            snapshotView.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            snapshotView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            snapshotView.trailingAnchor.constraint(equalTo: card.trailingAnchor),

            card.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: containerView.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: initialSize.width),
            card.heightAnchor.constraint(equalToConstant: initialSize.height),
        ])
        containerView.layoutIfNeeded()

        let finalOrientation = Self.resolvedFinalOrientation(
            containerBounds: containerView.bounds,
            sceneOrientation: containerView.window?.windowScene?.interfaceOrientation,
            initialOrientation: initialOrientation
        )
        let rotation = Self.rotationAngle(from: initialOrientation, to: finalOrientation)
        let initialTransform = CGAffineTransform(rotationAngle: rotation)
        card.transform = initialTransform

        let fromWasHidden = fromView?.isHidden ?? false
        fromView?.isHidden = true

        let animator = LandscapeMotion.animator(duration: duration)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        animator.addAnimations {
            scrim.alpha = 0
            if !reduceMotion {
                card.transform = Self.targetTransform(
                    initialTransform: initialTransform,
                    rotation: rotation,
                    initialSize: initialSize
                )
                card.layer.cornerRadius = 28
            }
        }
        // Fade on the same timeline so the snapshot never disappears before motion ends.
        animator.addAnimations({ card.alpha = 0 }, delayFactor: reduceMotion ? 0 : 0.12)
        animator.addCompletion { _ in
            card.removeFromSuperview()
            scrim.removeFromSuperview()
            fromView?.isHidden = fromWasHidden
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        }
        animator.startAnimation()
    }
}

final class NativeWebNavigationController: UINavigationController, UIViewControllerTransitioningDelegate, WebDismissTransitionPreparable {
    private var pendingDismissSnapshot: LandscapeDismissSnapshot?

    override init(rootViewController: UIViewController) {
        super.init(rootViewController: rootViewController)
        transitioningDelegate = self
    }

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        transitioningDelegate = self
    }

    override init(navigationBarClass: AnyClass?, toolbarClass: AnyClass?) {
        super.init(navigationBarClass: navigationBarClass, toolbarClass: toolbarClass)
        transitioningDelegate = self
    }

    required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        transitioningDelegate = self
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        transitioningDelegate = self
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        pendingDismissSnapshot = nil
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        pendingDismissSnapshot = nil
    }

    override var childForStatusBarStyle: UIViewController? { topViewController }
    override var childForStatusBarHidden: UIViewController? { topViewController }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { topViewController?.supportedInterfaceOrientations ?? super.supportedInterfaceOrientations }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { topViewController?.preferredInterfaceOrientationForPresentation ?? super.preferredInterfaceOrientationForPresentation }

    private func shouldUseLandscapeDismissTransition(currentOrientation: UIInterfaceOrientation?) -> Bool {
        if (topViewController as? WebViewController)?.preferredGameOrientation == "landscape" {
            return true
        }
        return currentOrientation?.isLandscape == true
    }

    func prepareDismissTransition() {
        let hasNestedPresentation = presentedViewController != nil || topViewController?.presentedViewController != nil
        guard UIView.areAnimationsEnabled,
              !hasNestedPresentation,
              isViewLoaded,
              let window = view.window,
              let orientation = window.windowScene?.interfaceOrientation,
              orientation != .unknown,
              shouldUseLandscapeDismissTransition(currentOrientation: orientation),
              view.bounds.width > 0,
              view.bounds.height > 0,
              let snapshot = view.snapshotView(afterScreenUpdates: false) else {
            pendingDismissSnapshot = nil
            return
        }
        pendingDismissSnapshot = LandscapeDismissSnapshot(
            view: snapshot,
            size: view.bounds.size,
            orientation: orientation
        )
    }

    func animationController(
        forPresented presented: UIViewController,
        presenting: UIViewController,
        source: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? {
        guard presented === self, modalPresentationStyle == .fullScreen,
              UIView.areAnimationsEnabled,
              (topViewController as? WebViewController)?.preferredGameOrientation == "landscape" else {
            return nil
        }
        return LandscapePresentAnimator()
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        let prepared = pendingDismissSnapshot
        pendingDismissSnapshot = nil
        let hasNestedPresentation = presentedViewController != nil || topViewController?.presentedViewController != nil
        guard dismissed === self,
              UIView.areAnimationsEnabled,
              !hasNestedPresentation else {
            return nil
        }
        let currentOrientation = viewIfLoaded?.window?.windowScene?.interfaceOrientation
        guard prepared != nil || shouldUseLandscapeDismissTransition(currentOrientation: currentOrientation) else {
            return nil
        }
        return LandscapeDismissAnimator(prepared: prepared)
    }
}

struct RuntimePresentationAnchor: UIViewControllerRepresentable {
    let runtime: NativeWebRuntime
    let catalog: CatalogStore
    let library: HomeLibrary

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        runtime.anchor = controller
        return controller
    }
    func updateUIViewController(_ controller: UIViewController, context: Context) { runtime.anchor = controller }
}

private struct RuntimeLocalPage<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let content: Content
    let applicationID: String
    let runtimeScope: String
    let launchURL: URL?

    var body: some View {
        NavigationStack {
            content
        }
        .environment(\.runtimeMenu, RuntimeMenuContext(applicationID: applicationID, runtimeScope: runtimeScope, launchURL: launchURL, dismiss: { dismiss() }))
    }
}
