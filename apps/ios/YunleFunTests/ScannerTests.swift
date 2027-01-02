import AVFoundation
import Combine
import CoreImage.CIFilterBuiltins
import ImageIO
import XCTest
@testable import YunleFun

final class ScanRoutingTests: XCTestCase {
    func testSocialDirectoryAndReadReceipt() async throws {
        let host = "social.test"
        let fixture = AuthHTTPFixture(replies: [
            (200, #"{"items":[{"userId":"alice","nickname":"云","playing":false,"inviteCode":"ABC234"}]}"#),
            (200, #"{"items":[]}"#), (200, #"{"items":[]}"#),
            (200, #"{"unread":1}"#),
            (200, #"{"items":[{"id":"one","read":false,"actor":{"userId":"alice","nickname":"云"}}]}"#),
            (200, #"{"ok":true}"#)
        ])
        AuthHTTPProtocol.register(host, fixture: fixture)
        defer { AuthHTTPProtocol.unregister(host) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthHTTPProtocol.self]
        let service = RoomInviteService(session: URLSession(configuration: config), apiOrigin: URL(string: "https://" + host)!)
        let user = AuthorizedAccount(userID: "viewer", accessToken: "fixture")
        let friends = try await service.directory(.mutual, skip: 0, identity: user)
        XCTAssertEqual(friends.items.first?.inviteCode, "ABC234")
        XCTAssertEqual(friends.items.first?.playing, false)
        _ = try await service.directory(.followers, skip: 0, identity: user)
        _ = try await service.directory(.following, skip: 0, identity: user)
        let unread = try await service.unread(user)
        XCTAssertTrue(unread)
        let page = try await service.notices(0, user)
        XCTAssertEqual(page.items.first?.actor?.nickname, "云")
        try await service.markRead([], user)
        try await service.markRead(page.items.map(\.id), user)
        XCTAssertEqual(fixture.requests.count, 6)
        XCTAssertEqual(fixture.requests[1].url?.path, "/v1/social/users/viewer/followers")
        XCTAssertEqual(fixture.requests[2].url?.path, "/v1/social/users/viewer/following")
        XCTAssertEqual(fixture.requests.last?.httpMethod, "POST")
        XCTAssertEqual(fixture.requests.last?.url?.path, "/v1/social/notifications/read")
    }

    func testRoomInviteFriendDecodingMetadataAndTolerance() throws {
        let richJSON = #"""
        {
          "userId": "1978032370372050944",
          "login": " yunyoujun ",
          "nickname": " 云游君 ",
          "avatar": "https://assets.yunle.fun/avatars/avatar.webp",
          "isMember": true,
          "isFollowing": false,
          "playing": true,
          "inviteCode": "ABC234"
        }
        """#
        let rich = try JSONDecoder().decode(RoomInviteFriend.self, from: Data(richJSON.utf8))
        XCTAssertTrue(rich.hasAvatarField)
        XCTAssertEqual(rich.displayName, "云游君")
        XCTAssertEqual(rich.normalizedLogin, "yunyoujun")
        XCTAssertEqual(rich.resolvedAvatarURLString, "https://assets.yunle.fun/avatars/avatar.webp")
        XCTAssertEqual(rich.isMember, true)
        XCTAssertEqual(rich.isFollowing, false)
        XCTAssertEqual(rich.accountUser().picture, "https://assets.yunle.fun/avatars/avatar.webp")

        let explicitNull = try JSONDecoder().decode(
            RoomInviteFriend.self,
            from: Data(#"{"userId":"u1","nickname":"云友","avatar":null}"#.utf8)
        )
        XCTAssertTrue(explicitNull.hasAvatarField)
        XCTAssertNil(explicitNull.resolvedAvatarURLString)

        let omittedAvatar = try JSONDecoder().decode(
            RoomInviteFriend.self,
            from: Data(#"{"userId":"u2","login":"friend_two","nickname":""}"#.utf8)
        )
        XCTAssertFalse(omittedAvatar.hasAvatarField)
        XCTAssertEqual(omittedAvatar.displayName, "friend_two")

        let malformed = try JSONDecoder().decode(
            RoomInviteFriend.self,
            from: Data(#"{"userId":"u3","login":123,"nickname":null,"avatar":42,"isMember":"yes","isFollowing":1,"playing":"true"}"#.utf8)
        )
        XCTAssertTrue(malformed.hasAvatarField)
        XCTAssertEqual(malformed.displayName, "云乐坊用户")
        XCTAssertNil(malformed.normalizedLogin)
        XCTAssertNil(malformed.resolvedAvatarURLString)
        XCTAssertNil(malformed.isMember)
        XCTAssertNil(malformed.isFollowing)
        XCTAssertNil(malformed.playing)
    }

    @MainActor
    func testPublicAvatarResolverCachesHitsAndMissesAndValidatesURLs() async {
        let host = UUID().uuidString.lowercased() + ".avatar-resolver.test"
        let fixture = AuthHTTPFixture(replies: [
            (200, #"{"userId":"1978032370372050944","nickname":"云游君","avatar":"https://assets.yunle.fun/avatars/alice.webp"}"#),
            (404, #"{}"#),
            (200, #"{"userId":"1978032370372050946","nickname":"外链用户","avatar":"https://evil.test/avatar.png"}"#)
        ])
        AuthHTTPProtocol.register(host, fixture: fixture)
        defer { AuthHTTPProtocol.unregister(host) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthHTTPProtocol.self]
        let service = RoomInviteService(session: URLSession(configuration: config), apiOrigin: URL(string: "https://" + host)!)
        let resolver = PublicAvatarResolver()

        let first = await resolver.resolve(userID: "1978032370372050944", service: service)
        let second = await resolver.resolve(userID: "1978032370372050944", service: service)
        XCTAssertEqual(first, "https://assets.yunle.fun/avatars/alice.webp")
        XCTAssertEqual(second, first)
        XCTAssertTrue(resolver.hasResolved("1978032370372050944"))

        let missingFirst = await resolver.resolve(userID: "1978032370372050945", service: service)
        let missingSecond = await resolver.resolve(userID: "1978032370372050945", service: service)
        XCTAssertNil(missingFirst)
        XCTAssertNil(missingSecond)
        XCTAssertTrue(resolver.hasResolved("1978032370372050945"))

        let untrusted = await resolver.resolve(userID: "1978032370372050946", service: service)
        XCTAssertNil(untrusted)
        XCTAssertTrue(resolver.hasResolved("1978032370372050946"))

        XCTAssertEqual(fixture.requests.count, 3)
        XCTAssertTrue(fixture.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
    }

    func testPlaymateDecodingBackwardCompatibility() throws {
        let legacy = try JSONDecoder().decode(
            Playmate.self,
            from: Data(#"{"userId":"guest","nickname":"客人","gameId":"gomoku"}"#.utf8)
        )
        XCTAssertNil(legacy.avatar)
        XCTAssertEqual(legacy.displayName, "客人")

        let modern = try JSONDecoder().decode(
            Playmate.self,
            from: Data(#"{"userId":"guest2","nickname":"","gameId":"gomoku","avatar":"https://assets.yunle.fun/avatars/guest.webp"}"#.utf8)
        )
        XCTAssertEqual(modern.avatar, "https://assets.yunle.fun/avatars/guest.webp")
        XCTAssertEqual(modern.displayName, "云乐坊用户")
    }

    func testHistoryIsScopedBoundedAndExcludesInvites() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SearchRecents("a", defaults: defaults)
        for term in ["设置", "用户", "好友", "钱包", "游戏", "工坊", "创建", "扫一扫", "关注", " 好友 ", "ABC234", "https://example.org/"] {
            store.save(term)
        }
        XCTAssertEqual(store.items.count, 8)
        XCTAssertEqual(store.items.first, "好友")
        XCTAssertTrue(SearchRecents("b", defaults: defaults).items.isEmpty)
        store.clear()
        XCTAssertTrue(store.items.isEmpty)
    }

    func testUserCodesAreScopedToPublicProfiles() throws {
        let link = UserLink.url("cloud-user")
        for purpose in [ScanPurpose.general, .friend] {
            XCTAssertEqual(ScanParser.parse(link.absoluteString, purpose: purpose), .destination(.user("cloud-user")))
        }
        XCTAssertEqual(UserLink.identifier(" @cloud-user "), "cloud-user")
        XCTAssertEqual(NativeLink.destination(URL(string: "https://apps.yunle.fun/u/cloud-user")!), .user("cloud-user"))
        XCTAssertEqual(ScanParser.parse(link.absoluteString, purpose: .room), .unsupportedLink)
        for text in ["https://yunle.fun.evil.test/u/cloud-user", "https://yunle.fun/u/a%2Fb",
                     "https://yunle.fun/u/a?code=x", "https://yunle.fun/u/a#private", "https://yunle.fun/u/..",
                     "https://play.yunle.fun/room/ABC234", "cloud-user"] {
            XCTAssertEqual(ScanParser.parse(text, purpose: .friend), .unsupportedLink)
        }
    }

    func testFriendLookupAndExplicitFollowRequests() async throws {
        let host = "friend-lookup.test"
        let fixture = AuthHTTPFixture(replies: [(404, "{}"), (200, #"{"userId":"cloud-user","nickname":"云"}"#),
            (200, #"{"isFollowing":false,"isFollowedBy":true}"#), (200, #"{"following":true}"#),
            (200, #"{"following":false}"#), (200, #"{"userId":"wrong","login":"someone-else"}"#)])
        AuthHTTPProtocol.register(host, fixture: fixture)
        defer { AuthHTTPProtocol.unregister(host) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthHTTPProtocol.self]
        let service = RoomInviteService(session: URLSession(configuration: config), apiOrigin: URL(string: "https://" + host)!)
        let account = AuthorizedAccount(userID: "viewer", accessToken: "fixture")
        let profile = try await service.publicUser("cloud-user")
        XCTAssertEqual(profile?.nickname, "云")
        XCTAssertNil(fixture.requests[0].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(fixture.requests[1].url?.query, "userId=cloud-user")
        let relation = try await service.relation(to: "cloud-user", identity: account)
        XCTAssertTrue(relation.isFollowedBy)
        XCTAssertFalse(relation.isFriend)
        XCTAssertEqual(fixture.requests.map(\.httpMethod), ["GET", "GET", "GET"])
        try await service.setFollowing(true, id: "cloud-user", identity: account)
        try await service.setFollowing(false, id: "cloud-user", identity: account)
        XCTAssertEqual(fixture.requests.suffix(2).map(\.httpMethod), ["PUT", "DELETE"])
        XCTAssertEqual(fixture.requests.last?.url?.path, "/v1/social/following/cloud-user")
        do { _ = try await service.publicUser("mismatch"); XCTFail("Accepted a mismatched account") }
        catch RoomInviteError.unavailable {}
        do { try await service.setFollowing(true, id: "viewer", identity: account); XCTFail("Self follow") }
        catch RoomInviteError.unavailable {}
        XCTAssertEqual(fixture.requests.count, 6)
    }

    func testPublicProfileDecodingStatsPrivacyAndAchievements() throws {
        let minimal = try JSONDecoder().decode(
            PublicAccountProfile.self,
            from: Data(#"{"userId":"cloud-user","nickname":"云"}"#.utf8)
        )
        XCTAssertEqual(minimal.displayName, "云")
        XCTAssertNil(minimal.visibleFollowersCount)
        XCTAssertNil(minimal.visibleFollowingCount)
        XCTAssertNil(minimal.cloudAchievements)
        XCTAssertNil(minimal.isMember)

        let richJSON = #"""
        {
          "userId": "1978032370372050944",
          "login": "yunyoujun",
          "nickname": "云游君",
          "avatar": "https://assets.yunle.fun/avatars/avatar.webp",
          "description": "  欢迎来到云乐坊  ",
          "followersCount": 12,
          "followingCount": 3,
          "hideFollowers": false,
          "hideFollowing": false,
          "isMember": true,
          "cloudAchievements": {
            "items": [
              {"id": "first-cloud", "name": "初见云", "description": "首次相遇", "effect": "first", "goal": 1, "progress": 1, "unlockedAt": 1793816897953},
              {"id": "locked-cloud", "name": "未解锁云", "effect": "cotton", "goal": 10, "progress": 2, "unlockedAt": null},
              {"id": "dawn-cloud", "name": "朝霞云", "description": "累计签到 7 天", "effect": "dawn", "goal": 7, "progress": 7, "unlockedAt": 1793817000000}
            ],
            "equippedId": "dawn-cloud"
          }
        }
        """#
        let rich = try JSONDecoder().decode(PublicAccountProfile.self, from: Data(richJSON.utf8))
        XCTAssertEqual(rich.displayName, "云游君")
        XCTAssertEqual(rich.trimmedBio, "欢迎来到云乐坊")
        XCTAssertEqual(rich.visibleFollowersCount, 12)
        XCTAssertEqual(rich.visibleFollowingCount, 3)
        XCTAssertEqual(rich.isMember, true)
        XCTAssertEqual(rich.cloudAchievements?.equipped?.id, "dawn-cloud")
        XCTAssertEqual(rich.cloudAchievements?.unlockedItems.map(\.id), ["dawn-cloud", "first-cloud"])

        let hiddenJSON = #"""
        {
          "userId": "u2",
          "followersCount": 8,
          "followingCount": 5,
          "hideFollowers": true,
          "hideFollowing": true
        }
        """#
        let hidden = try JSONDecoder().decode(PublicAccountProfile.self, from: Data(hiddenJSON.utf8))
        XCTAssertEqual(hidden.displayName, "云乐坊用户")
        XCTAssertNil(hidden.visibleFollowersCount)
        XCTAssertNil(hidden.visibleFollowingCount)

        let malformedJSON = #"""
        {
          "userId": "u3",
          "login": "tolerant",
          "followersCount": "bad",
          "followingCount": true,
          "isMember": "yes",
          "cloudAchievements": "unexpected"
        }
        """#
        let malformed = try JSONDecoder().decode(PublicAccountProfile.self, from: Data(malformedJSON.utf8))
        XCTAssertEqual(malformed.userId, "u3")
        XCTAssertEqual(malformed.displayName, "tolerant")
        XCTAssertNil(malformed.visibleFollowersCount)
        XCTAssertNil(malformed.visibleFollowingCount)
        XCTAssertNil(malformed.isMember)
        XCTAssertNil(malformed.cloudAchievements)
    }

    func testOnlyRegisteredFeaturesAndCanonicalGamesCanRoute() {
        for feature in HomeFeature.allCases {
            XCTAssertEqual(ScanParser.parse("yunlefun://feature/" + feature.rawValue, purpose: .general),
                           .route(.feature(feature)))
        }
        XCTAssertEqual(ScanParser.parse("https://play.yunle.fun/games/gomoku/computer", purpose: .general),
                       .route(.game("gomoku", mode: "computer")))
        for raw in ["yunlefun://feature/delete", "yunlefun://feature/settings?x=1", "yunlefun://feature/settings#x",
                    "https://play.yunle.fun/games/gomoku//computer", "https://play.yunle.fun/games/gomoku?token=x",
                    "https://play.yunle.fun.evil.test/games/gomoku"] {
            XCTAssertNil(HomeRoute.parse(URL(string: raw)!))
        }
    }

    func testRecognizesCanonicalWorkshopAndApplicationLinksWithoutLegacySlugGuessing() {
        XCTAssertEqual(ScanParser.parse("https://apps.yunle.fun/w/abc234", purpose: .general), .destination(.workshop("ABC234")))
        XCTAssertEqual(ScanParser.parse("ABC234", purpose: .workshop), .destination(.workshop("ABC234")))
        XCTAssertEqual(ScanParser.parse("https://apps.yunle.fun/app/ai-sfc", purpose: .general), .destination(.application("ai-sfc")))
        XCTAssertEqual(NativeLink.destination(URL(string: "yunlefun://workshop/abc234")!), .workshop("ABC234"))
        XCTAssertEqual(NativeLink.destination(URL(string: "yunlefun://w/abc234")!), .workshop("ABC234"))
        XCTAssertEqual(NativeLink.destination(URL(string: "yunlefun://app/record-one")!), .application("record-one"))
        let market = CloudApplication(id: "record-one", name: "公开作品", slug: "collision", marketShortName: "ai-sfc")
        let collision = CloudApplication(id: "record-two", name: "另一作者的同名作品", slug: "ai-sfc")
        XCTAssertEqual(NativeLink.publicApplication(key: "AI-SFC", in: [market, collision])?.id, "record-one")
        XCTAssertEqual(NativeLink.publicApplication(key: "record-two", in: [market, collision])?.id, "record-two")
        XCTAssertNil(NativeLink.publicApplication(key: "collision", in: [market, collision]))
        XCTAssertNil(NativeLink.publicApplication(key: "ai-sfc", in: [market, market]))
    }
    func testExternalURLAndPlainTextAreResultsRatherThanImplicitNavigation() {
        let external = URL(string: "https://example.invalid/app/123?q=hello")!
        XCTAssertEqual(ScanParser.parse(external.absoluteString, purpose: .general), .website(external))
        XCTAssertEqual(ScanParser.parse("http://example.invalid/", purpose: .general), .website(URL(string: "http://example.invalid/")!))
        XCTAssertEqual(ScanParser.parse("普通文本\n第二行", purpose: .general), .text("普通文本\n第二行"))
        XCTAssertEqual(ScanParser.parse(external.absoluteString, purpose: .workshop), .unsupportedWorkshop)
    }
    func testCodeCredentialsActiveSchemesAndForeignOriginsCannotBecomeNativeRoutes() {
        for value in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,hello", "https://name:secret@example.invalid/",
                      "yunlefun://auth/callback?code=secret&state=private", "https://apps.yunle.fun/app/%2E%2E", "https://apps.yunle.fun/app/a%2Fb",
                      "https://apps.yunle.fun:444/w/ABC234", "https://apps.yunle.fun/w/ABC234?access_token=secret", "https://apps.yunle.fun/unknown"] {
            XCTAssertEqual(ScanParser.parse(value, purpose: .general), .unsupportedLink, value)
            XCTAssertNil(NativeLink.destination(URL(string: value)!), value)
        }
        let foreign = "https://apps.yunle.fun.evil.invalid/w/ABC234"
        XCTAssertEqual(ScanParser.parse(foreign, purpose: .general), .website(URL(string: foreign)!))
        XCTAssertEqual(ScanParser.parse(foreign, purpose: .workshop), .unsupportedWorkshop)
        XCTAssertEqual(ScanParser.parse(String(repeating: "x", count: 10_001), purpose: .general), .unsupportedLink)
    }
    func testPublicCatalogRefreshNeverStripsTheWorkshopEditionFromAHomeEntry() {
        var saved = CloudApplication(id: "app-one", name: "工坊当前版本", websiteUrl: "https://example.invalid/current", accessMode: "public", audience: "workshop", accessWorkshopID: "ABC234")
        saved.homeReference = "legacy-reference"
        let publicEdition = CloudApplication(id: "app-one", name: "公开获批版本", websiteUrl: "https://example.invalid/old")
        let resolved = saved.refreshingPublicMetadata(with: publicEdition)
        XCTAssertEqual(resolved, saved)
        XCTAssertFalse(resolved.canOpenAsGuest)
        let publicHome = CloudApplication(id: "app-one", name: "旧资料", homeReference: "legacy-reference")
        XCTAssertEqual(publicHome.refreshingPublicMetadata(with: publicEdition).name, publicEdition.name)
        XCTAssertEqual(publicHome.refreshingPublicMetadata(with: publicEdition).homeKey, "legacy-reference")
    }

    func testCloudApplicationLaunchIntentValidationAndCanonicalRouting() throws {
        let httpsURL = try XCTUnwrap(URL(string: "https://apps.yunle.fun/app/yun-home?path=%2Fha#ha-connect=abc123"))
        let schemeURL = try XCTUnwrap(URL(string: "yunlefun://app/yun-home?path=/ha#ha-connect=abc123"))
        let httpsIntent = try XCTUnwrap(NativeLink.launchIntent(httpsURL))
        let schemeIntent = try XCTUnwrap(NativeLink.launchIntent(schemeURL))
        XCTAssertEqual(httpsIntent.applicationKey, "yun-home")
        XCTAssertEqual(httpsIntent.relativePath, "/ha")
        XCTAssertNil(httpsIntent.query)
        XCTAssertEqual(httpsIntent.fragment, "ha-connect=abc123")
        XCTAssertEqual(schemeIntent, httpsIntent)
        XCTAssertEqual(ScanParser.parse(httpsURL.absoluteString, purpose: .general), .route(.applicationLaunch(httpsIntent)))
        XCTAssertEqual(ScanParser.parse("https://apps.yunle.fun/app/ai-sfc", purpose: .general), .destination(.application("ai-sfc")))

        let invalid = [
            "https://apps.yunle.fun/app/yun-home?path=..%2Fsecret",
            "https://apps.yunle.fun/app/yun-home?path=%2F..%2Fsecret",
            "https://apps.yunle.fun/app/yun-home?path=%2F%2Fevil.test",
            "https://apps.yunle.fun/app/yun-home?path=https%3A%2F%2Fevil.test",
            "https://apps.yunle.fun/app/yun-home?path=%2Fha&extra=1",
            "https://apps.yunle.fun/app/yun-home?path=",
            "https://apps.yunle.fun/app/%2E%2E?path=%2Fha",
        ]
        for raw in invalid {
            XCTAssertNil(NativeLink.launchIntent(URL(string: raw)!), raw)
            XCTAssertEqual(ScanParser.parse(raw, purpose: .general), .unsupportedLink, raw)
        }
    }

    func testPublicApplicationMatchLongestPrefixDisambiguationAndRedaction() throws {
        let rootApp = CloudApplication(id: "play", name: "Play", websiteUrl: "https://play.yunle.fun/")
        let subApp = CloudApplication(id: "gomoku", name: "五子棋", websiteUrl: "https://play.yunle.fun/games/gomoku")
        let tieA = CloudApplication(id: "tie-a", name: "A", websiteUrl: "https://shared.example/tool")
        let tieB = CloudApplication(id: "tie-b", name: "B", websiteUrl: "https://shared.example/tool/")

        let homeURL = try XCTUnwrap(URL(string: "https://home.yunle.fun/ha#ha-connect=secretPayload"))
        let homeMatch = try XCTUnwrap(NativeLink.publicApplicationMatch(for: homeURL, in: []))
        XCTAssertEqual(homeMatch.application.id, "yun-home")
        XCTAssertEqual(homeMatch.intent.relativePath, "/ha")
        XCTAssertEqual(homeMatch.intent.fragment, "ha-connect=secretPayload")
        XCTAssertEqual(homeMatch.intent.resolvedTargetURL(for: homeMatch.application), homeURL)
        XCTAssertEqual(NativeLink.redactedDisplayURL(homeURL), "https://home.yunle.fun/ha")

        let subURL = try XCTUnwrap(URL(string: "https://play.yunle.fun/games/gomoku/rules?lang=zh"))
        XCTAssertEqual(NativeLink.publicApplicationMatch(for: subURL, in: [rootApp, subApp])?.application.id, "gomoku")

        let tieURL = try XCTUnwrap(URL(string: "https://shared.example/tool/run"))
        XCTAssertNil(NativeLink.publicApplicationMatch(for: tieURL, in: [tieA, tieB]))

        XCTAssertNil(NativeLink.publicApplicationMatch(for: URL(string: "http://home.yunle.fun/ha")!, in: []))
        XCTAssertNil(NativeLink.publicApplicationMatch(for: URL(string: "https://home.yunle.fun.evil.test/ha")!, in: []))

        let escapeIntent = CloudApplicationLaunchIntent(applicationKey: "gomoku", relativePath: "/other", query: nil, fragment: nil)
        XCTAssertNil(escapeIntent.resolvedTargetURL(for: subApp))
    }

    func testCatalogApplicationForLaunchPrefersRealEntryAndResolvesLegacyAlias() throws {
        let realHome = CloudApplication(
            id: "app_632f3fe2419547dc8187f8420418cdc0",
            name: "云之彼端",
            slug: "home",
            marketShortName: "home",
            websiteUrl: "https://home.yunle.fun/"
        )
        XCTAssertEqual(NativeLink.catalogApplicationForLaunch(key: "home", in: [realHome])?.id, realHome.id)
        XCTAssertEqual(NativeLink.catalogApplicationForLaunch(key: "yun-home", in: [realHome])?.id, realHome.id)
        XCTAssertNil(NativeLink.catalogApplicationForLaunch(key: "home", in: []))
        XCTAssertEqual(NativeLink.publicApplicationForLaunch(key: "home", in: [])?.id, "yun-home")
    }
}

final class PhotoQRCodeTests: XCTestCase {
    @MainActor
    func testRoomCardRoundTrip() async throws {
        for role in NativeGameRoomIntent.Role.allCases {
            let room = try NativeGameRoomIntent(input: "H7LF57", role: role)
            let qr = try ApplicationShareQRCode.image(payload: room.url.absoluteString)
            let card = RoomInvitationCard(room: room, gameName: "胡闹云动会", qr: qr)
            let image = try XCTUnwrap(card.export())
            let preview = XCTAttachment(image: image)
            preview.name = "room-invite-" + role.rawValue
            preview.lifetime = .keepAlways
            add(preview)
            let data = try XCTUnwrap(image.pngData())
            let decoded = try await PhotoQRCodeDecoder().payloads(in: data)
            XCTAssertEqual(decoded, [room.url.absoluteString])
            XCTAssertEqual(ScanParser.parse(decoded.first ?? "", purpose: .room), .room(room))
            XCTAssertEqual(ScanParser.parse(decoded.first ?? "", purpose: .general), .room(room))
        }
    }

    func testRoomScannerRejectsUnrelatedAndPrivatePayloads() {
        for payload in ["ABC234", "https://apps.yunle.fun/w/ABC234", "https://example.org/room/ABC234",
                        "https://play.yunle.fun/room/ABC234?token=private", "https://play.yunle.fun/room/ABC234#private"] {
            XCTAssertEqual(ScanParser.parse(payload, purpose: .room), .unsupportedLink)
        }
    }

    func testNativeDecoderDecodesAnActualGeneratedShareQRCode() async throws {
        let payload = "https://apps.yunle.fun/w/ABC234"
        let data = try qrImageData([(payload, CGRect(x: 80, y: 80, width: 440, height: 440))], canvas: CGSize(width: 600, height: 600))
        let decoded = try await PhotoQRCodeDecoder().payloads(in: data)
        XCTAssertEqual(decoded, [payload])
    }
    func testDownsampledJPEGWithOrientationAndUnicodeCanBeDecoded() async throws {
        let payload = "云乐坊：你好，世界 🌏"
        let data = try qrImageData([(payload, CGRect(x: 800, y: 800, width: 700, height: 700))], canvas: CGSize(width: 3200, height: 2400), jpeg: true, orientation: 6)
        let decoded = try await PhotoQRCodeDecoder().payloads(in: data)
        XCTAssertEqual(decoded, [payload])
    }
    func testMultipleActualCodesAreOfferedInsteadOfSilentlySelectingTheFirst() async throws {
        let data = try qrImageData([("https://apps.yunle.fun/w/ABC234", CGRect(x: 80, y: 100, width: 440, height: 440)),
                                   ("https://example.invalid/", CGRect(x: 680, y: 100, width: 440, height: 440))], canvas: CGSize(width: 1200, height: 660))
        let decoded = try await PhotoQRCodeDecoder().payloads(in: data)
        XCTAssertEqual(Set(decoded), Set(["https://apps.yunle.fun/w/ABC234", "https://example.invalid/"]))
        let locations = try await PhotoQRCodeDecoder().located(in: data)
        XCTAssertLessThan(try XCTUnwrap(locations.first { $0.text.contains("ABC234") }?.center?.x), 0.5)
        XCTAssertGreaterThan(try XCTUnwrap(locations.first { $0.text.contains("example") }?.center?.x), 0.5)
    }
    func testExportableAppQRCodeUsesTheSameNativeDecoder() async throws {
        let payload = "https://apps.yunle.fun/app/ai-sfc"
        let data = try qrImageData([(payload, CGRect(x: 80, y: 80, width: 440, height: 440))], canvas: CGSize(width: 600, height: 600))
        let decoded = try await PhotoQRCodeDecoder().payloads(in: data)
        XCTAssertEqual(decoded, [payload])
    }
    func testUnreadableImagesAndImagesWithoutACodeHaveDifferentFailures() async throws {
        do { _ = try await PhotoQRCodeDecoder().payloads(in: Data("not an image".utf8)); XCTFail() }
        catch { XCTAssertEqual(error as? ScanImageError, .invalidImage) }
        let empty = try qrImageData([], canvas: CGSize(width: 240, height: 240))
        do { _ = try await PhotoQRCodeDecoder().payloads(in: empty); XCTFail() }
        catch { XCTAssertEqual(error as? ScanImageError, .noCode) }
    }
    func testCancelledImageWorkDoesNotPublishAnEmptySuccess() async throws {
        let data = try qrImageData([("https://apps.yunle.fun/w/ABC234", CGRect(x: 40, y: 40, width: 240, height: 240))], canvas: CGSize(width: 320, height: 320))
        let task = Task { try Task.checkCancellation(); return try await PhotoQRCodeDecoder().payloads(in: data) }
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
    }
}

@MainActor
final class QRScannerModelTests: XCTestCase {
    func testEnteringScannerDoesNotRequestCameraPermissionForPhotoOnlyUse() async {
        let permission = ScannerPermission(.notDetermined), camera = ScannerCamera()
        let model = QRScannerModel(purpose: .general, permission: permission, camera: camera)
        model.appear()
        XCTAssertEqual(model.cameraState, .permissionRequired); XCTAssertEqual(permission.requests, 0); XCTAssertTrue(camera.starts.isEmpty)
        permission.allow = false
        await model.enableCamera()
        XCTAssertEqual(permission.requests, 1); XCTAssertEqual(model.cameraState, .denied); XCTAssertTrue(camera.starts.isEmpty)
    }
    func testDeniedRestrictedAndMissingCamerasKeepThePhotoFallbackWithoutRequestingAccessAgain() {
        for (permission, expected) in [(ScannerPermission(.denied), QRScannerCameraState.denied), (ScannerPermission(.restricted), .restricted), (ScannerPermission(.authorized, available: false), .unavailable)] {
            let camera = ScannerCamera(), model = QRScannerModel(purpose: .workshop, permission: permission, camera: camera)
            model.appear()
            XCTAssertEqual(model.cameraState, expected); XCTAssertEqual(permission.requests, 0); XCTAssertTrue(camera.starts.isEmpty)
        }
    }
    func testPermissionGrantedAfterDismissalDoesNotStartTheCamera() async {
        let gate = ScannerGate(), permission = ScannerPermission(.notDetermined, gate: gate), camera = ScannerCamera()
        let model = QRScannerModel(purpose: .general, permission: permission, camera: camera)
        model.appear()
        let request = Task { await model.enableCamera() }
        await fulfillment(of: [gate.entered], timeout: 3)
        model.disappear(); await gate.open(); await request.value
        XCTAssertTrue(camera.starts.isEmpty); XCTAssertNotEqual(model.cameraState, .running)
    }
    func testInactivePhotoPickerAndDismissalStopCameraAndTorch() async {
        let camera = ScannerCamera(), model = QRScannerModel(purpose: .general, permission: ScannerPermission(.authorized), camera: camera)
        model.appear(); await running(camera, model)
        let torch = expectation(description: "torch on")
        let observer = model.$torchOn.filter { $0 }.sink { _ in torch.fulfill() }
        model.toggleTorch(); camera.emit(.torch(true)); await fulfillment(of: [torch], timeout: 3)
        withExtendedLifetime(observer) {}
        XCTAssertEqual(camera.torches, [true])
        let stops = camera.stops
        model.sceneIsActive(false)
        XCTAssertGreaterThan(camera.stops, stops); XCTAssertFalse(model.torchOn); XCTAssertFalse(model.torchAvailable)
        model.sceneIsActive(true); await running(camera, model)
        model.beginInput()
        XCTAssertEqual(model.cameraState, .paused)
        let starts = camera.starts.count
        model.sceneIsActive(true)
        XCTAssertEqual(camera.starts.count, starts, "Returning active while Photos is open must not restart capture")
        model.cancelInput(); await running(camera, model)
        model.disappear(); XCTAssertEqual(model.cameraState, .paused); XCTAssertFalse(model.torchOn)
    }
    func testManualInputIgnoresLateCodesAndResumesOnlyOnCancel() async {
        let camera = ScannerCamera()
        let model = QRScannerModel(purpose: .general, permission: ScannerPermission(.authorized), camera: camera)
        model.appear()
        await running(camera, model)
        model.beginInput()
        XCTAssertTrue(model.previewSession === camera.session)
        camera.emit(.codes(["stale"]))
        model.sceneIsActive(false)
        model.sceneIsActive(true)
        await Task.yield()
        XCTAssertTrue(model.candidates.isEmpty)
        XCTAssertEqual(camera.starts.count, 1)
        model.cancelInput()
        await running(camera, model)
        model.beginInput()
        model.readEntry("  yunlefun://feature/settings  ")
        XCTAssertEqual(model.candidates.map(\.payload), ["yunlefun://feature/settings"])
        XCTAssertEqual(camera.starts.count, 2)
    }

    func testDimCameraAndMultipleSelection() async {
        let camera = ScannerCamera(), model = QRScannerModel(purpose: .general, permission: ScannerPermission(.authorized), camera: camera)
        model.appear(); await running(camera, model)
        let dark = expectation(description: "low light")
        let observer = model.$lowLight.filter { $0 }.prefix(1).sink { _ in dark.fulfill() }
        camera.emit(.dark(true))
        await fulfillment(of: [dark], timeout: 3); withExtendedLifetime(observer) {}
        let decoded = expectation(description: "located")
        let codes = model.$candidates.filter { $0.count == 2 }.prefix(1).sink { _ in decoded.fulfill() }
        camera.emit(.located([LocatedQR(text: "test", center: CGPoint(x: 0.2, y: 0.75)),
                              LocatedQR(text: "other", center: CGPoint(x: 0.3, y: 0.25))]))
        await fulfillment(of: [decoded], timeout: 3); withExtendedLifetime(codes) {}
        XCTAssertFalse(model.lowLight)
        XCTAssertEqual(model.positions["test"]?.x, 0.25)
        if let last = model.candidates.last { model.choose(last) }
        XCTAssertEqual(model.candidates.first?.payload, "other")
        model.continueScanning()
        XCTAssertTrue(model.positions.isEmpty)
    }

    func testOldCameraCallbackCannotReplaceAResultOrAnotherCaptureSession() async {
        let camera = ScannerCamera(), model = QRScannerModel(purpose: .workshop, permission: ScannerPermission(.authorized), camera: camera)
        model.appear(); await running(camera, model)
        let old = camera.starts[0]
        let decoded = expectation(description: "workshop result")
        let observer = model.$candidates.filter { !$0.isEmpty }.prefix(1).sink { _ in decoded.fulfill() }
        camera.emit(.codes(["https://apps.yunle.fun/w/ABC234", "https://apps.yunle.fun/w/ABC234"]))
        await fulfillment(of: [decoded], timeout: 3); withExtendedLifetime(observer) {}
        XCTAssertEqual(model.candidates.count, 1); XCTAssertEqual(model.cameraState, .paused)
        model.continueScanning(); await running(camera, model)
        let leaked = expectation(description: "old capture ignored"); leaked.isInverted = true
        let noOld = model.$candidates.filter { !$0.isEmpty }.sink { _ in leaked.fulfill() }
        camera.emit(.codes(["https://apps.yunle.fun/w/XYZ234"]), id: old)
        await fulfillment(of: [leaked], timeout: 0.1); withExtendedLifetime(noOld) {}
        XCTAssertTrue(model.candidates.isEmpty)
    }
    func testInterruptedCaptureCanBeRestartedInsteadOfKeepingAnUnusableSessionID() async {
        let camera = ScannerCamera(), model = QRScannerModel(purpose: .general, permission: ScannerPermission(.authorized), camera: camera)
        model.appear(); await running(camera, model)
        let interrupted = expectation(description: "interrupted")
        let observer = model.$cameraState.filter { $0 == .interrupted }.sink { _ in interrupted.fulfill() }
        camera.emit(.interrupted); await fulfillment(of: [interrupted], timeout: 3); withExtendedLifetime(observer) {}
        let count = camera.starts.count
        model.continueScanning(); XCTAssertEqual(camera.starts.count, count + 1)
        await running(camera, model)
    }
    func testPhotoFailureIsNotAResultAndCanBeRetriedWithoutCameraPermission() async throws {
        let permission = ScannerPermission(.denied), camera = ScannerCamera()
        let model = QRScannerModel(purpose: .general, permission: permission, camera: camera,
                                                           decoder: ScannerDecoder(error: .noCode))
        model.appear()
        for _ in 0..<2 {
            let read = try XCTUnwrap(model.readPhoto { Data([1]) })
            XCTAssertNil(model.issue, "A retry must clear the previous error")
            // Join the operation, including its deferred state cleanup, instead
            // of racing its task scheduling against a publisher deadline.
            await read.value
            XCTAssertEqual(model.issue, ScanImageError.noCode.message); XCTAssertTrue(model.candidates.isEmpty)
            XCTAssertFalse(model.isReadingPhoto); XCTAssertTrue(camera.starts.isEmpty)
            XCTAssertEqual(permission.requests, 0)
        }
    }
    func testDismissedScannerDiscardsAnUncooperativeLatePhotoDecode() async throws {
        let gate = ScannerGate(), camera = ScannerCamera(), model = QRScannerModel(purpose: .general, permission: ScannerPermission(.denied), camera: camera,
                                                                                 decoder: ScannerDecoder(gate: gate))
        model.appear()
        let read = try XCTUnwrap(model.readPhoto { Data([1]) })
        await fulfillment(of: [gate.entered], timeout: 3)
        var publishedLateResult = false
        let observer = model.$candidates.filter { !$0.isEmpty }.sink { _ in publishedLateResult = true }
        model.disappear(); await gate.open()
        await read.value
        withExtendedLifetime(observer) {}
        XCTAssertFalse(publishedLateResult)
        XCTAssertTrue(model.candidates.isEmpty); XCTAssertNil(model.issue); XCTAssertFalse(model.isReadingPhoto)
    }
    private func running(_ camera: ScannerCamera, _ model: QRScannerModel) async {
        let ready = expectation(description: "camera running")
        let observer = model.$cameraState.filter { $0 == .running }.prefix(1).sink { _ in ready.fulfill() }
        camera.emit(.running(torchAvailable: true))
        await fulfillment(of: [ready], timeout: 3); withExtendedLifetime(observer) {}
        XCTAssertEqual(model.cameraState, .running)
    }
}
private final class ScannerPermission: CameraPermissionChecking {
    var isAvailable: Bool
    var status: CameraPermission
    var requests = 0
    var allow = true
    let gate: ScannerGate?
    init(_ status: CameraPermission, available: Bool = true, gate: ScannerGate? = nil) { self.status = status; isAvailable = available; self.gate = gate }
    func request() async -> Bool { requests += 1; await gate?.wait(); status = allow ? .authorized : .denied; return allow }
}
private final class ScannerCamera: CameraQRReading {
    let session = AVCaptureSession()
    var starts: [UUID] = []
    var stops = 0
    var torches: [Bool] = []
    var callbacks: [UUID: (UUID, CameraReaderEvent) -> Void] = [:]
    func start(id: UUID, receive: @escaping (UUID, CameraReaderEvent) -> Void) { starts.append(id); callbacks[id] = receive }
    func stop() { stops += 1 }
    func torch(_ enabled: Bool) { torches.append(enabled) }
    func emit(_ event: CameraReaderEvent, id: UUID? = nil) { if let id = id ?? starts.last { callbacks[id]?(id, event) } }
}
private actor ScannerGate {
    let entered = XCTestExpectation(description: "scanner operation entered")
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    func wait() async { entered.fulfill(); if !opened { await withCheckedContinuation { continuation = $0 } } }
    func open() { opened = true; continuation?.resume(); continuation = nil }
}
private struct ScannerDecoder: PhotoQRCodeDecoding {
    var gate: ScannerGate?
    var error: ScanImageError?
    func payloads(in data: Data) async throws -> [String] {
        await gate?.wait()
        if let error { throw error }
        return ["https://apps.yunle.fun/w/ABC234"]
    }
}
private func qrImageData(_ items: [(String, CGRect)], canvas: CGSize, jpeg: Bool = false, orientation: Int = 1) throws -> Data {
    var image = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: CGRect(origin: .zero, size: canvas))
    for (payload, rect) in items {
        let filter = CIFilter.qrCodeGenerator(); filter.message = Data(payload.utf8); filter.correctionLevel = "M"
        let code = try XCTUnwrap(filter.outputImage)
        let scaled = code.transformed(by: CGAffineTransform(scaleX: rect.width / code.extent.width, y: rect.height / code.extent.height))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        image = scaled.composited(over: image)
    }
    let cgImage = try XCTUnwrap(CIContext().createCGImage(image, from: image.extent))
    let data = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, (jpeg ? "public.jpeg" : "public.png") as CFString, 1, nil))
    CGImageDestinationAddImage(destination, cgImage, [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    if ProcessInfo.processInfo.environment["YLF_EXPORT_SCAN_FIXTURES"] == "1", let payload = items.first?.0 {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qr-fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = items.count > 1 ? "multiple" : jpeg ? "rotated" : payload.contains("/w/") ? "workshop" : payload.contains("/app/") ? "application" : "external"
        let file = folder.appendingPathComponent(name).appendingPathExtension(jpeg ? "jpg" : "png")
        try (data as Data).write(to: file)
        print("Scanner test fixture: \(file.path)")
    }
    return data as Data
}
