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

    @MainActor func testFriendDirectoryVisualFixtures() async throws {
        let host = UUID().uuidString.lowercased() + ".friends-visual.test"
        let authFixture = AuthHTTPFixture(replies: [(200, #"{"sub":"alice","name":"云游君","status":"ACTIVE"}"#)])
        AuthHTTPProtocol.register(host, fixture: authFixture)
        defer { AuthHTTPProtocol.unregister(host) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthHTTPProtocol.self]
        var state = AccountVaultState()
        state.activeID = "alice"
        state.accounts = [SavedAccount(
            user: AccountUser(id: "alice", name: "云游君", username: "yunyoujun"),
            credential: AccountCredential(accessToken: "visual-only", refreshToken: "not-used", expiresAt: Date().addingTimeInterval(3600))
        )]
        let origin = URL(string: "https://\(host)")!
        let accounts = AccountStore(session: AccountSession(
            api: YunleAuthService(session: URLSession(configuration: config), authOrigin: origin, apiOrigin: origin),
            vault: BillingMemoryVault(data: try JSONEncoder().encode(state))
        ))
        await accounts.restore()

        let socialHost = UUID().uuidString.lowercased() + ".friends-social.test"
        let socialFixture = AuthHTTPFixture(replies: [])
        AuthHTTPProtocol.register(socialHost, fixture: socialFixture)
        defer { AuthHTTPProtocol.unregister(socialHost) }
        let socialConfig = URLSessionConfiguration.ephemeral
        socialConfig.protocolClasses = [AuthHTTPProtocol.self]
        let inviteService = RoomInviteService(
            session: URLSession(configuration: socialConfig),
            apiOrigin: URL(string: "https://\(socialHost)")!
        )

        let avatarA = "https://assets.yunle.fun/avatars/visual_a.webp"
        let avatarB = "https://assets.yunle.fun/avatars/visual_b.webp"
        let avatarC = "https://assets.yunle.fun/avatars/visual_c.webp"
        AvatarImageCache.shared.store(makeFixtureAvatar(color: .systemIndigo, label: "林"), for: URL(string: avatarA)!)
        AvatarImageCache.shared.store(makeFixtureAvatar(color: .systemTeal, label: "星"), for: URL(string: avatarB)!)
        AvatarImageCache.shared.store(makeFixtureAvatar(color: .systemOrange, label: "旅"), for: URL(string: avatarC)!)

        let suiteName = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let recent = RecentPlaymates(defaults: defaults)
        recent.select("alice")
        recent.add([
            Playmate(userId: "u1", nickname: "林小云", gameId: "gomoku", avatar: avatarA),
            Playmate(userId: "u5", nickname: "豆包玩家", gameId: "flight-chess", avatar: nil)
        ], for: "alice")

        let resolver = PublicAvatarResolver()
        resolver.record(userID: "u5", avatar: nil)

        let catalogURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-catalog.json")
        defer { try? FileManager.default.removeItem(at: catalogURL) }
        let catalog = NativeGameCatalogStore(cacheURL: catalogURL)
        let runtime = NativeWebRuntime()

        accounts.friendDirectory.pages(for: .mutual).store(RoomInvitePage(items: [
            RoomInviteFriend(playing: true, inviteCode: "ABC234", userId: "u1", login: "linxiao", nickname: "林小云", avatar: avatarA, isMember: true),
            RoomInviteFriend(playing: false, inviteCode: nil, userId: "u2", login: "qiqi", nickname: "七七", avatar: nil, isMember: false),
            RoomInviteFriend(playing: nil, inviteCode: nil, userId: "u3", login: "starlight", nickname: "星澜", avatar: avatarB, isMember: true),
            RoomInviteFriend(playing: nil, inviteCode: nil, userId: "u4", login: nil, nickname: "木子", avatar: nil, isMember: false)
        ], nextSkip: nil, repliesEnabled: nil))

        accounts.friendDirectory.pages(for: .followers).store(RoomInvitePage(items: [
            RoomInviteFriend(userId: "f1", login: "yunfriend", nickname: "云端旅人", avatar: avatarC, isMember: true, isFollowing: true),
            RoomInviteFriend(userId: "f2", login: "newcomer", nickname: "新朋友小新", avatar: avatarB, isMember: false, isFollowing: false)
        ], nextSkip: nil, repliesEnabled: nil))

        func renderDirectory(group: FriendGroup, name: String, dark: Bool = false, size: DynamicTypeSize = .large) async throws {
            let root = NavigationStack {
                FriendDirectory(initialGroup: group, service: inviteService, avatarResolver: resolver)
            }
            .environmentObject(accounts)
            .environmentObject(runtime)
            .environmentObject(recent)
            .environmentObject(catalog)
            .environment(\.requestGameRoom) { _ in }
            .environment(\.dynamicTypeSize, size)
            .preferredColorScheme(dark ? .dark : .light)

            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            let controller = UIHostingController(rootView: root)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
            try await Task.sleep(nanoseconds: 350_000_000)
            controller.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        try await renderDirectory(group: .mutual, name: "friend-directory-mutual-light")
        try await renderDirectory(group: .followers, name: "friend-directory-followers-dark-accessibility", dark: true, size: .accessibility2)
        try await renderDirectory(group: .recent, name: "friend-directory-recent-light")

        accounts.friendDirectory.pages(for: .mutual).store(RoomInvitePage(items: [], nextSkip: nil, repliesEnabled: nil))
        try await renderDirectory(group: .mutual, name: "friend-directory-empty-light")

        XCTAssertTrue(socialFixture.requests.isEmpty)
    }

    private func makeFixtureAvatar(color: UIColor, label: String) -> UIImage {
        let size = CGSize(width: 128, height: 128)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 56, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            let textSize = label.size(withAttributes: attrs)
            let rect = CGRect(
                x: (size.width - textSize.width) / 2,
                y: (size.height - textSize.height) / 2,
                width: textSize.width,
                height: textSize.height
            )
            label.draw(in: rect, withAttributes: attrs)
        }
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
        XCTAssertNil(body["allowGuestJoin"])
        XCTAssertThrowsError(try NativeRoomCreationDraft(gameID: "paper-star").payload())
    }

    func testAutomaticEightPlayerCapacityAndGuestJoinSerialization() throws {
        let autoGomoku = NativeRoomCreationDraft(gameID: "gomoku", isPublic: false, automaticCapacity: 8, allowGuestJoin: true)
        XCTAssertEqual(autoGomoku.roomCapacity, 8)
        let gomokuBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try autoGomoku.payload()) as? [String: Any])
        XCTAssertEqual(gomokuBody["roomCapacity"] as? Int, 8)
        XCTAssertEqual(gomokuBody["allowGuestJoin"] as? Bool, true)

        let publicGuest = NativeRoomCreationDraft(gameID: "gomoku", isPublic: true, automaticCapacity: 8, allowGuestJoin: true)
        let publicBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try publicGuest.payload()) as? [String: Any])
        XCTAssertNil(publicBody["allowGuestJoin"])

        let autoChaos = NativeRoomCreationDraft(gameID: "chaos-athletics", automaticCapacity: 8)
        let chaosBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try autoChaos.payload()) as? [String: Any])
        XCTAssertEqual(chaosBody["roomCapacity"] as? Int, 8)
        XCTAssertEqual((chaosBody["game"] as? [String: Any])?["rulesetId"] as? String, "grand-prix-8")
    }

    func testRoomCapacityStatusDetectsEightPlayerEntitlementAndUnavailableState() async throws {
        let eightFixture = CreationHTTPFixture(mode: "entitled-8")
        let eightStatus = try await makeService(eightFixture).roomCapacityStatus(
            identity: .init(userID: "create-user", accessToken: "synthetic-access")
        )
        XCTAssertEqual(eightStatus, .init(maxCapacity: 8, isUnavailable: false))

        let unavailableFixture = CreationHTTPFixture(mode: "capacity-unavailable")
        let unavailableStatus = try await makeService(unavailableFixture).roomCapacityStatus(
            identity: .init(userID: "create-user", accessToken: "synthetic-access")
        )
        XCTAssertEqual(unavailableStatus, .init(maxCapacity: 4, isUnavailable: true))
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

    func testRestoredRoomShowsEnterAndCreateAnotherWithoutResubmitting() async throws {
        let identity = CreationAccounts()
        let uid = UUID().uuidString
        identity.select(uid)
        let receipt = NativeRoomCreationStore(accounts: identity, service: CreationStoreService())
        defer { receipt.startAnother() }
        let room = await receipt.create(.init(gameID: "gomoku"))
        XCTAssertNotNil(room)

        let accounts = AccountStore()
        accounts.prepareInitialRestore(preloadedOverview: .init(revision: 1, users: [AccountUser(id: uid)], activeID: uid))
        let service = CreationStoreService()
        let view = NativeRoomCreationView(accounts: accounts, games: [gomoku], gameID: nil, service: service, onCreated: { _ in XCTFail() })
        let text = try await renderForm(view, name: "restored")
        XCTAssertTrue(text.contains("进入已创建的房间"), text)
        XCTAssertTrue(text.contains("创建另一个房间"), text)
        let calls = await service.calls.count
        XCTAssertEqual(calls, 0)
    }

    private func checkCreationForm(gameID: String?, expectedTitle: String) async throws {
        let accounts = AccountStore(), service = CreationStoreService()
        let view = NativeRoomCreationView(accounts: accounts, games: [gomoku], gameID: gameID, service: service, onCreated: { _ in XCTFail() })
        let text = try await renderForm(view, name: gameID ?? "private-default")
        XCTAssertTrue(text.contains(expectedTitle), text)
        XCTAssertTrue(text.contains(gameID == nil ? "选择" : "切换"), text)
        XCTAssertTrue(text.contains("公开房间"), text)
        XCTAssertTrue(text.contains("创建并进入房间"), text)
        let calls = await service.calls.count
        XCTAssertEqual(calls, 0, "Rendering the form must not create a production room")
    }

    private var gomoku: NativeGame {
        let online = NativeGameMode(id: "online", title: "联机", requiresLogin: true, requiresNetwork: true,
            launchURL: "https://play.yunle.fun/games/gomoku/online", available: true, unavailableReason: nil, orientation: nil)
        return NativeGame(gameId: "gomoku", appId: "gomoku", name: "五子棋", description: "", iconURL: nil,
            lifecycle: "playable", launchModes: [online], resourceManifestURL: nil, players: nil, type: "board")
    }

    private func renderForm(_ view: NativeRoomCreationView, name: String) async throws -> String {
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
        let attachment = XCTAttachment(image: image); attachment.name = "native-room-creation-\(name)"; attachment.lifetime = .keepAlways; add(attachment)
        let ocr = VNRecognizeTextRequest(); ocr.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([ocr])
        return (ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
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
            var user: [String: Any] = ["userId": mode == "wrong-user" ? "other" : "create-user"]
            if mode == "entitled-8" || mode == "capacity-unavailable" {
                user["entitlements"] = ["room.capacity.8"]
            }
            var reply: [String: Any] = ["ok": true, "user": user]
            if mode == "capacity-unavailable" {
                reply["roomCapacityUnavailable"] = true
            }
            return (reply, headers)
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
