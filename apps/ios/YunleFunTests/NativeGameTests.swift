import XCTest
@testable import YunleFun

final class NativeGameTests: XCTestCase {
    @MainActor
    func testDeferredSnapshotFallsBackAndMultipleWaitersShareResult() async throws {
        let data = try catalogData()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("invalid".utf8).write(to: url)
        let store = NativeGameCatalogStore(cacheURL: url, bundledData: { data }, deferSnapshot: true)
        XCTAssertNil(store.catalog)
        let other = Task { await store.restoreSnapshot() }
        await store.restoreSnapshot()
        await other.value
        XCTAssertFalse(store.isRestoringSnapshot)
        XCTAssertEqual(store.source, .bundled)
        XCTAssertEqual(store.catalog, try NativeGameCatalog.decode(data))
    }

    func testCatalogReadsModeSpecificCapabilitiesAndFractionalDate() throws {
        let catalog = try NativeGameCatalog.decode(catalogData())
        let game = try XCTUnwrap(catalog.games.first)
        XCTAssertEqual(game.players?.label, "1–2 人")
        XCTAssertEqual(try game.launchURL(for: XCTUnwrap(game.mode(id: "computer"))).path, "/games/gomoku/computer")
        XCTAssertTrue(game.matchesFirstRelease)
        let online = try XCTUnwrap(game.mode(id: "online"))
        XCTAssertFalse(online.available)
        XCTAssertThrowsError(try game.launchURL(for: online))
    }

    func testUnknownSchemaMissingAvailableAndDuplicateIdentitiesFailClosed() throws {
        XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(schema: 2)))
        let original = gameFields()
        XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(games: [original, original])))
        var second = original
        second["gameId"] = "flight-chess"
        XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(games: [original, second])))
        var game = original
        var modes = game["launchModes"] as! [[String: Any]]
        modes[0].removeValue(forKey: "available")
        game["launchModes"] = modes
        XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(games: [game])))
        game = original
        game["gameId"] = "gomoku\n"
        XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(games: [game])))
    }

    func testLaunchDoesNotTrustArbitraryOriginPathOrPreinsertedHostParameters() throws {
        let invalid = [
            "http://play.yunle.fun/games/gomoku/computer",
            "https://play.yunle.fun.evil.test/games/gomoku/computer",
            "https://user:secret@play.yunle.fun/games/gomoku/computer",
            "https://play.yunle.fun:8443/games/gomoku/computer",
            "https://play.yunle.fun/games/paper-star/computer",
            "https://play.yunle.fun/games/gomoku/local",
            "https://play.yunle.fun/games/gomoku/%63omputer",
            "https://play.yunle.fun/games/gomoku/computer/",
            "https://play.yunle.fun/games/gomoku/computer?ylfLaunchId=injected",
            "https://play.yunle.fun/games/gomoku/computer#token",
        ]
        for url in invalid {
            XCTAssertThrowsError(try NativeGame.validatedLaunchURL(url, gameID: "gomoku", modeID: "computer"), url)
        }
        XCTAssertThrowsError(try NativeGame.validatedLaunchURL("https://play.yunle.fun/games/gomoku/new-mode", gameID: "gomoku", modeID: "new-mode"))
        XCTAssertEqual(
            try NativeGame.validatedLaunchURL("https://play.yunle.fun/games/watermelon", gameID: "watermelon", modeID: "local").path,
            "/games/watermelon"
        )
        XCTAssertThrowsError(try NativeGame.validatedLaunchURL("https://play.yunle.fun/games/watermelon/", gameID: "watermelon", modeID: "local"))
        XCTAssertThrowsError(try NativeGame.validatedLaunchURL("https://play.yunle.fun/games/watermelon?x=1", gameID: "watermelon", modeID: "local"))
        XCTAssertThrowsError(try NativeGame.validatedLaunchURL("https://play.yunle.fun/games/watermelon", gameID: "watermelon", modeID: "online"))
    }

    @MainActor
    func testDynamicCatalogSupportsDirectLocalGamesAndBundledSnapshotIncludesWatermelon() throws {
        let watermelonFields: [String: Any] = [
            "gameId": "watermelon",
            "appId": "watermelon",
            "name": "合成大西瓜",
            "description": "3D 物理合成",
            "lifecycle": "playable",
            "players": ["min": 1, "max": 1],
            "type": "arcade",
            "launchModes": [[
                "id": "local",
                "title": "开始合成",
                "requiresLogin": false,
                "requiresNetwork": false,
                "launchURL": "https://play.yunle.fun/games/watermelon",
                "orientation": "portrait",
                "available": true,
            ]],
        ]
        let dynamicFields: [String: Any] = [
            "gameId": "snake",
            "appId": "snake",
            "name": "贪吃蛇",
            "description": "本地或联机贪吃蛇",
            "lifecycle": "playable",
            "players": ["min": 1, "max": 4],
            "type": "arcade",
            "launchModes": [[
                "id": "local",
                "title": "单人挑战",
                "requiresLogin": false,
                "requiresNetwork": false,
                "launchURL": "https://play.yunle.fun/games/snake/local",
                "available": true,
            ]],
        ]
        let decoded = try NativeGameCatalog.decode(catalogData(games: [gameFields(), watermelonFields, dynamicFields]))
        let store = NativeGameCatalogStore(
            service: GameCatalogStub(result: .success(decoded)),
            cacheURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            bundledData: try catalogData(games: [gameFields(), watermelonFields, dynamicFields])
        )
        XCTAssertEqual(store.games.map(\.gameId), ["gomoku", "watermelon", "snake"])
        XCTAssertEqual(try store.game(id: "watermelon")?.launchURL(for: XCTUnwrap(store.game(id: "watermelon")?.mode(id: "local"))).path, "/games/watermelon")

        var mismatched = watermelonFields
        mismatched["appId"] = "cook"
        XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(games: [mismatched])))

        let bundledURL = try XCTUnwrap(Bundle.main.url(forResource: "native-game-catalog-v1", withExtension: "json"))
        let bundledCatalog = try NativeGameCatalog.decode(Data(contentsOf: bundledURL))
        XCTAssertEqual(bundledCatalog.games.map(\.gameId), [
            "gomoku", "stone-chess", "animal-chess", "dark-animal-chess",
            "gem-duel", "flight-chess", "ganyandyan", "storm-cloud",
            "chaos-athletics", "snake", "paper-star", "pachinko", "watermelon",
        ])
        XCTAssertEqual(bundledCatalog.games.first(where: { $0.gameId == "watermelon" })?.displayEmoji, "🍉")
        XCTAssertEqual(bundledCatalog.games.first(where: { $0.gameId == "pachinko" })?.iconURL, "https://play.yunle.fun/games/pachinko/icon-512.png")
        XCTAssertEqual(bundledCatalog.games.first(where: { $0.gameId == "gem-duel" })?.iconURL, "https://assets.play.yunle.fun/games/gem-duel/runtime/v1/icon.png")
        XCTAssertEqual(bundledCatalog.games.first(where: { $0.gameId == "gem-duel" })?.displayEmoji, "💎")
        XCTAssertEqual(bundledCatalog.games.first(where: { $0.gameId == "chaos-athletics" })?.iconURL, "https://play.yunle.fun/games/chaos-athletics/icon-512.png")
        XCTAssertEqual(bundledCatalog.games.first(where: { $0.gameId == "chaos-athletics" })?.displayEmoji, "🏁")
    }

    func testCatalogCannotRepurposeAnotherMarketIdentityOrResourceManifest() throws {
        var fields = gameFields()
        fields["appId"] = "cook"
        XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(games: [fields])))
        fields = gameFields()
        for manifest in ["https://play.yunle.fun/native/resources/paper-star-v1.json",
                         "https://assets.play.yunle.fun/native/resources/gomoku-v1.json",
                         "https://play.yunle.fun/native/resources/gomoku-v1.json?token=secret"] {
            fields["resourceManifestURL"] = manifest
            XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(games: [fields])), manifest)
        }
    }

    func testModeMustBelongToCurrentGameAndOnlineNeedsExplicitRequirements() throws {
        let game = try XCTUnwrap(NativeGameCatalog.decode(catalogData()).games.first)
        let rogue = NativeGameMode(id: "computer", title: "Other", requiresLogin: false, requiresNetwork: false,
                                   launchURL: "https://play.yunle.fun/games/gomoku/computer", available: true,
                                   unavailableReason: nil, orientation: nil)
        XCTAssertThrowsError(try game.launchURL(for: rogue))
        var fields = gameFields()
        var modes = fields["launchModes"] as! [[String: Any]]
        modes[1]["requiresLogin"] = false
        fields["launchModes"] = modes
        XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(games: [fields])))
    }

    func testRoomParsingPreservesSpectatorAndRejectsUntrustedInvitations() throws {
        let code = try NativeGameRoomIntent(input: "  ab23cd\n", role: .spectator)
        XCTAssertEqual(code.inviteCode, "AB23CD")
        XCTAssertEqual(code.role, .spectator)
        XCTAssertEqual(code.url.absoluteString, "https://play.yunle.fun/room/AB23CD?role=spectator")
        XCTAssertEqual(try NativeGameRoomIntent(input: code.url.absoluteString), code)
        XCTAssertEqual(try NativeGameRoomIntent(input: "https://play.yunle.fun/room/AB23CD").role, .player)
        for value in [
            "http://play.yunle.fun/room/AB23CD", "https://evil.test/room/AB23CD",
            "https://play.yunle.fun.evil.test/room/AB23CD", "https://secret@play.yunle.fun/room/AB23CD",
            "https://play.yunle.fun:8443/room/AB23CD", "https://play.yunle.fun/room/AB23CD/",
            "https://play.yunle.fun/room/AB23CD?role=owner", "https://play.yunle.fun/room/AB23CD?token=secret",
            "https://play.yunle.fun/room/AB23CD?role=player&role=spectator",
            "https://play.yunle.fun/room/%41B23CD", "https://play.yunle.fun/room/AB23CD#fragment",
            "ABC", "AB23CD/path",
        ] { XCTAssertThrowsError(try NativeGameRoomIntent(input: value), value) }
    }

    func testRoomInvitationRoundTripsLabelsAndJoinsTheSameRoom() throws {
        let room = try NativeGameRoomIntent(input: "AB23CD")
        let invitation = try XCTUnwrap(NativeGameRoomInvitation(room: room, gameName: "五子棋 & 好友", inviterName: "小云 + 小乐 #1"))
        XCTAssertEqual(NativeGameRoomInvitation.parse(invitation.url), invitation)
        XCTAssertEqual(try NativeGameRoomIntent(input: invitation.url.absoluteString), room)
        XCTAssertEqual(NativeGameLaunchURL.publicURL(invitation.url), room.url)
    }

    func testRoomInvitationRejectsUntrustedRoutesAndMalformedLabels() {
        for value in [
            "https://evil.test/room/AB23CD#invite?game=Gomoku&from=Friend",
            "https://play.yunle.fun/room/AB23CD?role=spectator#invite?game=Gomoku&from=Friend",
            "https://play.yunle.fun/room/AB23CD?token=secret#invite?game=Gomoku&from=Friend",
            "https://play.yunle.fun/room/AB23CD#invite?game=Gomoku&game=Other",
            "https://play.yunle.fun/room/AB23CD#invite?game=Gomoku&from=Friend%0ANew",
            "https://play.yunle.fun/room/AB23CD#invite?game=Gomoku&from=",
        ] {
            XCTAssertNil(NativeGameRoomInvitation.parse(URL(string: value)!), value)
        }
    }

    func testRoomInboxBindsTheSenderAndTheExactPlayerRoom() async throws {
        let host = "room-inbox.test"
        let fixture = AuthHTTPFixture(replies: [(200, """
        {"items":[{"id":"invite1","actor":{"nickname":"小云"},"roomInvite":{"inviteCode":"AB23CD","gameId":"gomoku"}}],"nextSkip":null}
        """)])
        AuthHTTPProtocol.register(host, fixture: fixture)
        defer { AuthHTTPProtocol.unregister(host) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuthHTTPProtocol.self]
        let service = RoomInviteService(session: URLSession(configuration: configuration),
                                        apiOrigin: URL(string: "https://" + host)!)
        let messages = try await service.messages(skip: 0, identity: AuthorizedAccount(userID: "recipient", accessToken: "fixture-token"))
        let message = try XCTUnwrap(messages.items.first)
        XCTAssertEqual(message.actor.nickname, "小云")
        let invite = try XCTUnwrap(message.roomInvite)
        XCTAssertEqual(invite.gameId, "gomoku")
        XCTAssertEqual(invite.intent, try NativeGameRoomIntent(input: "AB23CD", role: .player))
        XCTAssertNil(RoomInviteMessage.Room(inviteCode: "https://example.test", gameId: nil).intent)
        XCTAssertEqual(fixture.requests.first?.url?.path, "/v1/social/room-invites")
        XCTAssertEqual(fixture.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
    }

    @MainActor
    func testCatalogFailurePreservesVerifiedSnapshotAndNeverMarksItOnline() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = GameCatalogStub(result: .failure(NativeGameError.http(503)))
        let store = NativeGameCatalogStore(service: service, cacheURL: directory.appendingPathComponent("catalog.json"), bundledData: try catalogData())
        XCTAssertEqual(store.source, .bundled)
        await store.load()
        XCTAssertEqual(store.source, .bundled)
        XCTAssertEqual(store.games.map(\.gameId), ["gomoku"])
        XCTAssertNotNil(store.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("catalog.json").path))
    }

    @MainActor
    func testOnlyValidatedNetworkCatalogReplacesSuccessfulSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = directory.appendingPathComponent("catalog.json")
        let valid = try NativeGameCatalog.decode(catalogData())
        let initial = NativeGameCatalogStore(service: GameCatalogStub(result: .success(valid)), cacheURL: cache, bundledData: nil)
        await initial.load()
        XCTAssertEqual(initial.source, .online)
        let before = try Data(contentsOf: cache)
        let invalid = NativeGameCatalog(schemaVersion: 99, catalogVersion: "future", generatedAt: valid.generatedAt, games: [])
        let restored = NativeGameCatalogStore(service: GameCatalogStub(result: .success(invalid)), cacheURL: cache, bundledData: nil)
        XCTAssertEqual(restored.source, .saved)
        await restored.load()
        XCTAssertEqual(restored.catalog, valid)
        XCTAssertEqual(restored.source, .saved)
        XCTAssertEqual(try Data(contentsOf: cache), before)
        XCTAssertNotNil(restored.error)
    }

    @MainActor
    func testReadyHistoryIsAccountScopedAndRejectsDelayedGenerations() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = NativeGameHistoryStore(directory: directory)
        store.activate(accountID: "account-a")
        let oldGeneration = store.generation
        store.recordReady(gameID: "gomoku", modeID: "computer", accountID: "account-a")
        XCTAssertEqual(store.entries.map(\.gameID), ["gomoku"])
        store.activate(accountID: "account-b")
        XCTAssertTrue(store.entries.isEmpty)
        store.recordReady(gameID: "paper-star", modeID: "local", accountID: "account-a")
        XCTAssertTrue(store.entries.isEmpty)
        store.activate(accountID: "account-a")
        store.recordReady(gameID: "paper-star", modeID: "local", accountID: "account-a", expectedGeneration: oldGeneration)
        XCTAssertEqual(store.entries.map(\.gameID), ["gomoku"])
        store.recordReady(gameID: "gomoku", modeID: "local", accountID: "account-a", expectedGeneration: store.generation)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries.first?.modeID, "local")
        let restored = NativeGameHistoryStore(directory: directory)
        restored.activate(accountID: "account-a")
        XCTAssertEqual(restored.entries, store.entries)
        restored.activate(accountID: nil)
        XCTAssertTrue(restored.entries.isEmpty)
    }

    func testPublicCatalogRequestDoesNotSendHostCredentialsAndRejectsHTML() async throws {
        let host = UUID().uuidString.lowercased() + ".native-games.test"
        let fixture = AuthHTTPFixture(replies: [(200, String(data: try catalogData(), encoding: .utf8)!)])
        AuthHTTPProtocol.register(host, fixture: fixture)
        defer { AuthHTTPProtocol.unregister(host) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthHTTPProtocol.self]
        let service = NativeGameCatalogService(session: URLSession(configuration: config), endpoint: URL(string: "https://\(host)/native/catalog-v1.json")!)
        _ = try await service.catalog()
        XCTAssertEqual(fixture.requests.count, 1)
        XCTAssertNil(fixture.requests.first?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(fixture.requests.first?.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(fixture.requests.first?.value(forHTTPHeaderField: "Accept"), "application/json")
        let htmlHost = UUID().uuidString.lowercased() + ".native-games.test"
        AuthHTTPProtocol.register(htmlHost, fixture: AuthHTTPFixture(replies: [(200, "<html>fallback</html>")], contentType: "text/html"))
        defer { AuthHTTPProtocol.unregister(htmlHost) }
        let html = NativeGameCatalogService(session: URLSession(configuration: config), endpoint: URL(string: "https://\(htmlHost)/native/catalog-v1.json")!)
        do { _ = try await html.catalog(); XCTFail("HTML fallback cannot become a game catalog") } catch { }
    }

    @MainActor
    func testNewerBundledCatalogOverridesStaleSavedCacheAndFailedLoadRetries() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cache = directory.appendingPathComponent("catalog.json")
        let olderSaved = try catalogData(generatedAt: "2026-11-19T00:00:00.000Z")
        try olderSaved.write(to: cache, options: .atomic)
        var watermelon = gameFields()
        watermelon["gameId"] = "watermelon"
        watermelon["appId"] = "watermelon"
        watermelon["name"] = "合成大西瓜"
        watermelon["launchModes"] = [[
            "id": "local", "title": "开始合成", "requiresLogin": false, "requiresNetwork": false,
            "launchURL": "https://play.yunle.fun/games/watermelon", "available": true,
        ]]
        let newerBundled = try catalogData(games: [gameFields(), watermelon], generatedAt: "2026-11-29T12:00:00.000Z")
        let networkCatalog = try NativeGameCatalog.decode(newerBundled)
        let stub = SequenceCatalogStub(outcomes: [.failure(NativeGameError.http(503)), .success(networkCatalog)])
        let store = NativeGameCatalogStore(service: stub, cacheURL: cache, bundledData: newerBundled)
        XCTAssertEqual(store.source, .bundled)
        XCTAssertEqual(store.games.map(\.gameId), ["gomoku", "watermelon"])
        await store.load()
        XCTAssertNotNil(store.error)
        XCTAssertEqual(store.source, .bundled)
        await store.load()
        XCTAssertNil(store.error)
        XCTAssertEqual(store.source, .online)
    }

    func testGameFiltersAndMetadataValidation() throws {
        let bundledURL = try XCTUnwrap(Bundle.main.url(forResource: "native-game-catalog-v1", withExtension: "json"))
        let catalog = try NativeGameCatalog.decode(Data(contentsOf: bundledURL))
        let watermelon = try XCTUnwrap(catalog.games.first(where: { $0.gameId == "watermelon" }))
        let pachinko = try XCTUnwrap(catalog.games.first(where: { $0.gameId == "pachinko" }))
        let snake = try XCTUnwrap(catalog.games.first(where: { $0.gameId == "snake" }))
        let stone = try XCTUnwrap(catalog.games.first(where: { $0.gameId == "stone-chess" }))
        let gomoku = try XCTUnwrap(catalog.games.first(where: { $0.gameId == "gomoku" }))
        let storm = try XCTUnwrap(catalog.games.first(where: { $0.gameId == "storm-cloud" }))

        XCTAssertTrue(GamesView.GameFilter.solo.matches(watermelon))
        XCTAssertTrue(GamesView.GameFilter.arcade.matches(watermelon))
        XCTAssertFalse(GamesView.GameFilter.local.matches(watermelon))

        XCTAssertTrue(GamesView.GameFilter.solo.matches(pachinko))
        XCTAssertTrue(GamesView.GameFilter.arcade.matches(pachinko))
        XCTAssertFalse(GamesView.GameFilter.local.matches(pachinko))

        XCTAssertTrue(GamesView.GameFilter.solo.matches(snake))
        XCTAssertTrue(GamesView.GameFilter.online.matches(snake))
        XCTAssertTrue(GamesView.GameFilter.party.matches(snake))
        XCTAssertFalse(GamesView.GameFilter.local.matches(snake))

        XCTAssertFalse(GamesView.GameFilter.solo.matches(stone))
        XCTAssertTrue(GamesView.GameFilter.local.matches(stone))
        XCTAssertTrue(GamesView.GameFilter.online.matches(stone))
        XCTAssertTrue(GamesView.GameFilter.board.matches(stone))

        XCTAssertTrue(GamesView.GameFilter.solo.matches(gomoku))
        XCTAssertTrue(GamesView.GameFilter.local.matches(gomoku))
        XCTAssertTrue(GamesView.GameFilter.online.matches(gomoku))
        XCTAssertTrue(GamesView.GameFilter.board.matches(gomoku))

        XCTAssertTrue(GamesView.GameFilter.online.matches(storm))
        XCTAssertTrue(GamesView.GameFilter.party.matches(storm))
        XCTAssertFalse(GamesView.GameFilter.solo.matches(storm))

        XCTAssertTrue(GamesView.PlayerCountFilter.one.matches(watermelon))
        XCTAssertFalse(GamesView.PlayerCountFilter.two.matches(watermelon))
        XCTAssertTrue(GamesView.PlayerCountFilter.two.matches(gomoku))
        XCTAssertTrue(GamesView.PlayerCountFilter.threeToFour.matches(storm))
        XCTAssertTrue(GamesView.PlayerCountFilter.fivePlus.matches(storm))
        XCTAssertFalse(GamesView.PlayerCountFilter.fivePlus.matches(gomoku))
        XCTAssertEqual(GamesView.PlayerCountFilter.any.shortTitle, "人数")
        XCTAssertEqual(GamesView.PlayerCountFilter.threeToFour.shortTitle, "3–4 人")

        var custom = gameFields()
        custom["emoji"] = "🎯"
        custom["accent"] = "sunset"
        let decoded = try XCTUnwrap(NativeGameCatalog.decode(catalogData(games: [custom])).games.first)
        XCTAssertEqual(decoded.iconApplication.emoji, "🎯")
        XCTAssertEqual(decoded.accent, "sunset")

        var invalidAccent = custom
        invalidAccent["accent"] = "neon"
        XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(games: [invalidAccent])))

        var invalidEmoji = custom
        invalidEmoji["emoji"] = ""
        XCTAssertThrowsError(try NativeGameCatalog.decode(catalogData(games: [invalidEmoji])))
    }

    private func gameFields() -> [String: Any] {
        ["gameId": "gomoku", "appId": "gomoku", "name": "五子棋", "description": "测试规则与启动入口",
         "lifecycle": "playable", "players": ["min": 1, "max": 2], "type": "board", "launchModes": [
            ["id": "computer", "title": "电脑对手", "requiresLogin": false, "requiresNetwork": false,
             "launchURL": "https://play.yunle.fun/games/gomoku/computer", "available": true],
            ["id": "online", "title": "邀请联机", "requiresLogin": true, "requiresNetwork": true,
             "launchURL": "https://play.yunle.fun/games/gomoku/online", "available": false, "unavailableReason": "暂未开放"],
         ]]
    }

    private func catalogData(schema: Int = 1, games: [[String: Any]]? = nil, generatedAt: String = "2026-10-28T09:00:00.000Z") throws -> Data {
        try JSONSerialization.data(withJSONObject: ["schemaVersion": schema, "catalogVersion": "test-v1",
                                                    "generatedAt": generatedAt, "games": games ?? [gameFields()]])
    }
}

private struct GameCatalogStub: NativeGameCatalogServing {
    let result: Result<NativeGameCatalog, Error>
    func catalog() async throws -> NativeGameCatalog { try result.get() }
}

private final class SequenceCatalogStub: NativeGameCatalogServing, @unchecked Sendable {
    private var outcomes: [Result<NativeGameCatalog, Error>]
    init(outcomes: [Result<NativeGameCatalog, Error>]) { self.outcomes = outcomes }
    func catalog() async throws -> NativeGameCatalog {
        let next = outcomes.removeFirst()
        return try next.get()
    }
}
