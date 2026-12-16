import SwiftUI
import Vision
import XCTest
@testable import YunleFun

final class NativeRoomCreationLiveTests: XCTestCase {
    func testExplicitProductionManagedAccountCanCreateAndRetryOnePublicRoom() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["YUNLEFUN_NATIVE_CREATION_LIVE"] == "production", let path = env["YUNLEFUN_NATIVE_CREATION_ACCOUNT_FILE"] else {
            throw XCTSkip("Explicit production opt-in and one privately handed-off managed account are required")
        }
        struct Input: Decodable { let id: String; let environment: String; let userId: String; let accessToken: String }
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard attributes[.posixPermissions] as? Int == 0o600 else { return XCTFail("Account handoff must be private") }
        let input = try JSONDecoder().decode(Input.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        guard input.environment == "production", input.id == "production-play-m4-20261029-a" else { return XCTFail("Unexpected managed identity") }
        let identity = AuthorizedAccount(userID: input.userId, accessToken: input.accessToken)
        let key = UUID(), draft = NativeRoomCreationDraft(gameID: "gomoku", isPublic: true), service = NativeRoomCreationService()
        let room = try await service.create(draft, key: key, identity: identity, consent: true)
        let retried = try await service.create(draft, key: key, identity: identity, consent: true)
        XCTAssertEqual(room, retried, "A real retry must return the same room")
        // No WebSocket was opened: the test room must not appear as an online public room.
        let visible = try await NativePublicRoomService().rooms()
        XCTAssertFalse(visible.contains { $0.inviteCode == room.inviteCode })
        let receipt: [String: Any] = ["accountID": input.id, "environment": input.environment,
            "inviteCode": room.inviteCode, "sameRoomOnRetry": room == retried, "onlineConnectionOpened": false]
        let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: receipt), uniformTypeIdentifier: "public.json")
        attachment.name = "native-public-room-live-creation"; attachment.lifetime = .keepAlways; add(attachment)
    }
}

final class NativeRoomCreationServiceTests: XCTestCase {
    @MainActor func testFriendDirectoryKeepsEmptyResultsAndInvalidatesGroups() {
        let directory = FriendDirectoryCache()
        let start = Date()
        let mutual = directory.pages(for: .mutual)
        XCTAssertNil(mutual.page)
        mutual.store(RoomInvitePage(items: [], nextSkip: nil, repliesEnabled: nil), now: start)
        XCTAssertTrue(directory.pages(for: .mutual).isFresh(now: start.addingTimeInterval(29)))
        XCTAssertFalse(mutual.isFresh(now: start.addingTimeInterval(30)))
        XCTAssertEqual(mutual.page?.items.count, 0)

        let following = directory.pages(for: .following)
        XCTAssertNil(following.page)
        following.store(RoomInvitePage(items: [], nextSkip: nil, repliesEnabled: nil), now: start)
        directory.invalidate()
        XCTAssertFalse(mutual.isFresh(now: start))
        XCTAssertFalse(following.isFresh(now: start))
        XCTAssertNotNil(following.page)
    }

    @MainActor func testFriendDirectoryReentrySkipsFreshFetchAndSilentlyRetriesStalePage() async throws {
        let cache = FriendDirectoryCache().pages(for: .mutual)
        let friend = RoomInviteFriend(userId: "player", login: nil, nickname: "云友")
        cache.store(RoomInvitePage(items: [friend], nextSkip: 20, repliesEnabled: nil))
        var requests: [Int] = []
        var displayed: [String] = []
        func list() -> some View {
            RoomInviteList(emptyTitle: "暂无互关好友", emptyIcon: "person.2", fetch: { skip in
                requests.append(skip)
                throw RoomInviteError.unavailable
            }, cache: cache) { friend, _ in
                Text(friend.nickname).onAppear { displayed.append(friend.id) }
            }
        }
        let previous = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
        let window = UIWindow(windowScene: try XCTUnwrap(previous?.windowScene))
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        window.rootViewController = UIHostingController(rootView: list())
        window.makeKeyAndVisible()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(displayed, ["player"])
        XCTAssertTrue(requests.isEmpty)

        cache.invalidate()
        window.rootViewController = UIHostingController(rootView: list())
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(requests, [0])
        XCTAssertEqual(displayed, ["player", "player"])
        XCTAssertEqual(cache.page?.nextSkip, 20)
    }

    @MainActor func testPlaymatesAreBoundedAndAccountScoped() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let recent = RecentPlaymates(defaults: defaults)
        recent.select("a")
        let list = (0...35).map { Playmate(userId: "player-\($0)", nickname: "友\($0)", gameId: "gomoku") }
        recent.add(list, for: "a")
        recent.add([list[5], Playmate(userId: "a", nickname: "我", gameId: "gomoku")], for: "a")
        XCTAssertEqual(recent.items.count, 30)
        XCTAssertEqual(recent.items.first?.id, list[5].id)
        XCTAssertFalse(recent.items.contains { $0.id == "a" })
        recent.select("b")
        recent.add(list, for: "a")
        XCTAssertTrue(recent.items.isEmpty)
        recent.select("a")
        XCTAssertEqual(recent.items.count, 30)
        recent.removeAccount("a")
        recent.select("a")
        XCTAssertTrue(recent.items.isEmpty)
    }

    func testPlaymatesAndAlertStatusUseAuthenticatedSession() async throws {
        let fixture = CreationHTTPFixture()
        let service = makeService(fixture)
        let user = AuthorizedAccount(userID: "create-user", accessToken: "synthetic-access")
        let peers = try await service.playmates("ABC234", identity: user)
        XCTAssertEqual(peers.map(\.id), ["guest"])
        struct Status: Decodable { let enabled: Bool }
        let status: Status = try await service.sessionPost("v1/rooms/invite-push", fields: ["action": "status"], identity: user)
        XCTAssertFalse(status.enabled)
        let registration = try XCTUnwrap(fixture.requests.first { $0.url?.path == "/v1/rooms/invite-push" })
        XCTAssertEqual(registration.value(forHTTPHeaderField: "Cookie"), "__Host-ylf_play_session=synthetic-session")
        XCTAssertNil(registration.value(forHTTPHeaderField: "Authorization"))
    }

    func testAvailabilityRequiresAnExplicitAnswer() async throws {
        let user = AuthorizedAccount(userID: "create-user", accessToken: "synthetic-access")
        let room = try NativeGameRoomIntent(input: "ABC234")
        let available = try await makeService(CreationHTTPFixture(mode: "expired")).available(room, identity: user)
        XCTAssertFalse(available)
        do {
            _ = try await makeService(CreationHTTPFixture(mode: "unknown")).available(room, identity: user)
            XCTFail("No availability verdict on a failed check")
        } catch {}
    }

    func testBrowserSessionUsesOnlyVerifiedPlayCookieWithoutCreatingRoom() async throws {
        let fixture = CreationHTTPFixture()
        let cookie = try await makeService(fixture).exchangeSession(.init(userID: "create-user", accessToken: "synthetic-access"))
        XCTAssertEqual(cookie.domain, "api.play.yunle.fun")
        XCTAssertEqual(cookie.value, "synthetic-session")
        XCTAssertTrue(cookie.isSecure && cookie.isHTTPOnly)
        XCTAssertEqual(fixture.requests.compactMap(\.url?.path), ["/v1/session/exchange"])
    }

    func testOIDCExchangeAndCreationUseScopedCookieAndPublicPayload() async throws {
        let fixture = CreationHTTPFixture()
        let service = makeService(fixture), key = UUID()
        let room = try await service.create(.init(gameID: "gomoku", isPublic: true), key: key,
            identity: .init(userID: "create-user", accessToken: "synthetic-access"), consent: false)
        XCTAssertEqual(room.inviteCode, "ABC234")
        let requests = fixture.requests
        XCTAssertEqual(requests.prefix(2).compactMap(\.url?.absoluteString), [
            "https://api.play.yunle.fun/v1/session/exchange", "https://api.play.yunle.fun/v1/rooms"])
        XCTAssertEqual(try body(requests[0])["accessToken"] as? String, "synthetic-access")
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "Authorization"))
        let created = try body(requests[1])
        XCTAssertEqual(created["visibility"] as? String, "public"); XCTAssertEqual(created["roomCapacity"] as? Int, 4)
        XCTAssertEqual((created["game"] as? [String: Any])?["rulesetId"] as? String, "freestyle-15")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString.lowercased())
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Cookie"), "__Host-ylf_play_session=synthetic-session")
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Origin"), "https://play.yunle.fun")
        XCTAssertFalse(String(data: requests[1].httpBody!, encoding: .utf8)!.contains("synthetic-access"))
    }

    func testRaceLimitsAndLegacyRetry() async throws {
        let legacy = try JSONDecoder().decode(NativeRoomCreationDraft.self, from: Data(#"{"gameID":"chaos-athletics","isPublic":false}"#.utf8))
        XCTAssertEqual(legacy.roomCapacity, 4)
        for limit in NativeRoomCreationDraft.RaceLimit.allCases {
            let fixture = CreationHTTPFixture(mode: limit == .four ? "valid" : "large")
            let draft = NativeRoomCreationDraft(gameID: "chaos-athletics", raceLimit: limit)
            _ = try await makeService(fixture).create(draft, key: UUID(),
                identity: .init(userID: "create-user", accessToken: "synthetic-access"), consent: false)
            let payload = try body(XCTUnwrap(fixture.requests.first { $0.url?.path == "/v1/rooms" }))
            XCTAssertEqual(payload["roomCapacity"] as? Int, limit == .four ? 4 : 8)
            XCTAssertEqual((payload["game"] as? [String: Any])?["rulesetId"] as? String, "grand-prix-\(limit.rawValue)")
        }
        XCTAssertEqual(NativeRoomCreationDraft(gameID: "gomoku", raceLimit: .eight).roomCapacity, 4)
    }

    func testPrivateDefaultAndChooseLaterPayloadAndUnsupportedGameRejection() throws {
        let data = try NativeRoomCreationDraft(gameID: nil).payload()
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["visibility"] as? String, "private"); XCTAssertTrue(body["game"] is NSNull)
        XCTAssertThrowsError(try NativeRoomCreationDraft(gameID: "paper-star").payload())
    }

    func testIdentityChangeStopsBeforeRoomWrite() async throws {
        let fixture = CreationHTTPFixture()
        do {
            _ = try await makeService(fixture).create(.init(gameID: nil), key: UUID(),
                identity: .init(userID: "create-user", accessToken: "synthetic-access"), consent: false, isCurrent: { false })
            XCTFail("Changed identity cannot create")
        } catch { XCTAssertEqual(error as? NativeRoomCreationError, .identityChanged) }
        XCTAssertFalse(fixture.requests.contains { $0.url?.path == "/v1/rooms" })
    }

    func testWrongIdentityHTMLAndMalformedRoomAreRejected() async throws {
        for mode in ["wrong-user", "html", "bad-code"] {
            let fixture = CreationHTTPFixture(mode: mode)
            do {
                _ = try await makeService(fixture).create(.init(gameID: nil), key: UUID(),
                    identity: .init(userID: "create-user", accessToken: "synthetic-access"), consent: false)
                XCTFail(mode)
            } catch { }
            if mode != "bad-code" { XCTAssertFalse(fixture.requests.contains { $0.url?.path == "/v1/rooms" }) }
        }
    }

    private func makeService(_ fixture: CreationHTTPFixture) -> NativeRoomCreationService {
        let key = UUID().uuidString
        CreationHTTPProtocol.set(fixture, for: key)
        addTeardownBlock { CreationHTTPProtocol.set(nil, for: key) }
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Test-Fixture": key]
        config.protocolClasses = [CreationHTTPProtocol.self]; config.httpShouldSetCookies = false; config.httpCookieStorage = nil
        return NativeRoomCreationService(session: URLSession(configuration: config))
    }
    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
}

@MainActor
final class NativeRoomCreationStoreTests: XCTestCase {
    func testForbiddenLargeRaceCanBeChangedToStandardRoom() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)), accounts = CreationAccounts()
        let service = CreationStoreService()
        let store = NativeRoomCreationStore(accounts: accounts, service: service, defaults: defaults)
        let denied = await store.create(.init(gameID: "chaos-athletics", raceLimit: .eight))
        XCTAssertNil(denied)
        XCTAssertNil(store.operation)
        let restored = NativeRoomCreationStore(accounts: accounts, service: service, defaults: defaults)
        let created = await restored.create(.init(gameID: "chaos-athletics", raceLimit: .four))
        XCTAssertEqual(created?.inviteCode, "ABC234")
        restored.startAnother()
    }

    func testUnconfirmedCreationRestoresOriginalKeyAndVisibilityAcrossReopening() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)), accounts = CreationAccounts()
        defer { for key in defaults.dictionaryRepresentation().keys { defaults.removeObject(forKey: key) } }
        let service = CreationStoreService(failFirst: true)
        let first = NativeRoomCreationStore(accounts: accounts, service: service, defaults: defaults)
        let publicDraft = NativeRoomCreationDraft(gameID: "gomoku", isPublic: true)
        let failed = await first.create(publicDraft)
        XCTAssertNil(failed); XCTAssertNotNil(first.error)
        let restored = NativeRoomCreationStore(accounts: accounts, service: service, defaults: defaults)
        let room = await restored.create(.init(gameID: nil, isPublic: false))
        XCTAssertEqual(room?.inviteCode, "ABC234")
        let calls = await service.calls
        XCTAssertEqual(calls.count, 2); XCTAssertEqual(calls[0].key, calls[1].key)
        XCTAssertEqual(calls[1].draft, publicDraft)
        let receipt = NativeRoomCreationStore(accounts: accounts, service: service, defaults: defaults)
        let reopened = await receipt.create(publicDraft)
        XCTAssertEqual(reopened?.inviteCode, "ABC234")
        let afterReopen = await service.calls.count
        XCTAssertEqual(afterReopen, 2, "Opening a saved receipt must not POST another room")
        receipt.startAnother()
        XCTAssertNil(receipt.operation)
    }

    func testAccountSwitchAndABARejectLateCreationAndKeepJournalScoped() async throws {
        let name = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name)), accounts = CreationAccounts()
        defer { defaults.removePersistentDomain(forName: name) }
        let service = CreationStoreService(block: true)
        let model = NativeRoomCreationStore(accounts: accounts, service: service, defaults: defaults)
        let pending = Task { await model.create(.init(gameID: nil, isPublic: true)) }
        await service.waitForStart()
        accounts.select("another-user")
        let other = NativeRoomCreationStore(accounts: accounts, service: service, defaults: defaults)
        XCTAssertNil(other.operation)
        accounts.select("create-user")
        await service.release()
        let result = await pending.value
        XCTAssertNil(result)
        XCTAssertNil(model.operation?.inviteCode)
        XCTAssertFalse(model.isCreating)
    }

    func testProductionFormRendersPublicSettingWithoutCreatingARoom() async throws {
        try await checkCreationForm(gameID: nil, expectedTitle: "先开房")
    }

    func testProductionFormShowsSelectedGameAndSwitchAction() async throws {
        try await checkCreationForm(gameID: "gomoku", expectedTitle: "五子棋")
    }

    private func checkCreationForm(gameID: String?, expectedTitle: String) async throws {
        let accounts = AccountStore(), service = CreationStoreService()
        let online = NativeGameMode(id: "online", title: "联机", requiresLogin: true, requiresNetwork: true,
            launchURL: "https://play.yunle.fun/games/gomoku/online", available: true, unavailableReason: nil, orientation: nil)
        let game = NativeGame(gameId: "gomoku", appId: "gomoku", name: "五子棋", description: "", iconURL: nil,
            lifecycle: "playable", launchModes: [online], resourceManifestURL: nil, players: nil, type: "board")
        let view = NativeRoomCreationView(accounts: accounts, games: [game], gameID: gameID, service: service, onCreated: { _ in XCTFail() })
        let controller = UIHostingController(rootView: view)
        let previous = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }
        let scene = try XCTUnwrap(previous?.windowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852); window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        try await Task.sleep(nanoseconds: 500_000_000)
        controller.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image); attachment.name = "native-room-creation-\(gameID ?? "private-default")"; attachment.lifetime = .keepAlways; add(attachment)
        let ocr = VNRecognizeTextRequest(); ocr.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([ocr])
        let text = (ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        XCTAssertTrue(text.contains(expectedTitle), text)
        XCTAssertTrue(text.contains(gameID == nil ? "选择" : "切换"), text)
        XCTAssertTrue(text.contains("公开房间"), text)
        XCTAssertTrue(text.contains("创建并进入房间"), text)
        let calls = await service.calls.count
        XCTAssertEqual(calls, 0, "Rendering the form must not create a production room")
    }
}

private final class CreationHTTPFixture: @unchecked Sendable {
    let mode: String
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return recorded }
    init(mode: String = "valid") { self.mode = mode }
    func receive(_ request: URLRequest) -> ([String: Any], [String: String]) {
        lock.lock(); defer { lock.unlock() }; recorded.append(request)
        var headers = ["Content-Type": mode == "html" ? "text/html" : "application/json"]
        switch request.url!.path {
        case "/v1/session/exchange":
            headers["Set-Cookie"] = "__Host-ylf_play_session=synthetic-session; Path=/; Secure; HttpOnly; SameSite=Lax"
            return (["ok": true, "user": ["userId": mode == "wrong-user" ? "other" : "create-user"]], headers)
        case "/v1/rooms/invite-push": return (["ok": true, "enabled": false], headers)
        case "/v1/rooms/availability": return (["ok": mode != "unknown", "available": mode == "valid",
            "playmates": [["userId": "guest", "nickname": "客人", "gameId": "gomoku"]]], headers)
        case "/v1/rooms": return (["ok": true, "room": ["inviteCode": mode == "bad-code" ? "bad" : "ABC234", "roomCapacity": mode == "large" ? 8 : 4]], headers)
        default: return (["ok": true], headers)
        }
    }
}

private final class CreationHTTPProtocol: URLProtocol {
    // Session cleanup may complete after another test starts.
    private static let lock = NSLock()
    private static var fixtures: [String: CreationHTTPFixture] = [:]
    static func set(_ fixture: CreationHTTPFixture?, for key: String) {
        lock.lock(); defer { lock.unlock() }
        fixtures[key] = fixture
    }
    private static func fixture(for request: URLRequest) -> CreationHTTPFixture? {
        lock.lock(); defer { lock.unlock() }
        return fixtures[request.value(forHTTPHeaderField: "X-Test-Fixture") ?? ""]
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let fixture = Self.fixture(for: request) else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        var recorded = request
        if recorded.httpBody == nil, let stream = recorded.httpBodyStream {
            stream.open(); defer { stream.close() }; var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while true { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(buffer, count: count) }
            recorded.httpBody = data
        }
        let (body, headers) = fixture.receive(recorded)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

@MainActor private final class CreationAccounts: IdentityScopedAccountAuthorizing {
    var user: AccountUser? = AccountUser(id: "create-user")
    var identityGeneration = UUID()
    func authorization(forceRefresh: Bool) async throws -> AuthorizedAccount { .init(userID: user!.id, accessToken: "synthetic-access") }
    func select(_ uid: String) { user = AccountUser(id: uid); identityGeneration = UUID() }
}

private actor CreationStoreService: NativeRoomCreating {
    struct Call { let key: UUID; let draft: NativeRoomCreationDraft }
    var calls: [Call] = []
    private var failFirst: Bool
    private var block: Bool
    private var waiter: CheckedContinuation<Void, Never>?
    init(failFirst: Bool = false, block: Bool = false) { self.failFirst = failFirst; self.block = block }
    func create(_ draft: NativeRoomCreationDraft, key: UUID, identity: AuthorizedAccount, consent: Bool,
                isCurrent: @escaping @Sendable () async -> Bool) async throws -> NativeGameRoomIntent {
        calls.append(.init(key: key, draft: draft))
        if block { await withCheckedContinuation { waiter = $0 } }
        guard await isCurrent() else { throw NativeRoomCreationError.identityChanged }
        if draft.roomCapacity == 8 { throw NativeRoomCreationError.forbidden }
        if failFirst { failFirst = false; throw URLError(.timedOut) }
        return try NativeGameRoomIntent(input: "ABC234")
    }
    func waitForStart() async { while calls.isEmpty { await Task.yield() } }
    func release() { block = false; waiter?.resume(); waiter = nil }
}
