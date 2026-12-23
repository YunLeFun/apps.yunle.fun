import XCTest
@testable import YunleFun

final class NativeRecentRoomTests: XCTestCase {
    func testDecodesRecentRoomsWithAvatarsStandingsAndExpiredState() throws {
        let json = """
        {
          "ok": true,
          "rooms": [
            {
              "roomId": "room-1",
              "inviteCode": "ABC234",
              "gameId": "chaos-athletics",
              "rulesetId": "grand-prix-4",
              "status": "playing",
              "visibility": "private",
              "capacity": 8,
              "memberCount": 3,
              "isCurrentMember": false,
              "canRejoin": true,
              "updatedAt": "2026-12-23T08:00:00.000Z",
              "players": [
                {
                  "userId": "u1",
                  "displayName": "小明",
                  "avatarUrl": "https://cdn.yunle.fun/a.png",
                  "online": true,
                  "isCurrentMember": true,
                  "isOwner": true,
                  "isGuest": false
                },
                {
                  "userId": "u2",
                  "displayName": "游客乙",
                  "avatarUrl": "javascript:alert(1)",
                  "online": false,
                  "isCurrentMember": false,
                  "isOwner": false,
                  "isGuest": true
                }
              ],
              "totalGames": 2,
              "recentGames": [
                {
                  "gameSessionId": "gs-1",
                  "sequence": 2,
                  "gameId": "chaos-athletics",
                  "rulesetId": "grand-prix-4",
                  "status": "completed",
                  "completedAt": "2026-12-23T07:55:00.000Z",
                  "winnerUserIds": ["u1"],
                  "winnerNames": ["小明"],
                  "standings": [
                    { "rank": 1, "userId": "u1", "displayName": "小明", "score": 18 },
                    { "rank": 2, "userId": "u2", "displayName": "游客乙", "score": 12.5 }
                  ]
                }
              ]
            },
            {
              "roomId": "room-2",
              "inviteCode": null,
              "gameId": null,
              "rulesetId": null,
              "status": "expired",
              "visibility": "public",
              "capacity": 4,
              "memberCount": 0,
              "isCurrentMember": false,
              "canRejoin": false,
              "updatedAt": "2026-12-22T08:00:00Z",
              "players": [],
              "totalGames": 0,
              "recentGames": []
            }
          ]
        }
        """
        let rooms = try NativeRecentRoom.decodeList(Data(json.utf8))
        XCTAssertEqual(rooms.count, 2)

        let live = rooms[0]
        XCTAssertEqual(live.inviteCode, "ABC234")
        XCTAssertEqual(live.players[0].safeAvatarURLString, "https://cdn.yunle.fun/a.png")
        XCTAssertNil(live.players[1].avatarUrl)
        XCTAssertEqual(live.rejoinIntent()?.role, .spectator)
        XCTAssertEqual(live.actionTitle, "观战")
        XCTAssertEqual(live.latestResultSummary, "🥇 小明(18) · 🥈 游客乙(12.5)")
        XCTAssertEqual(live.relativeTimeText(now: ISO8601DateFormatter().date(from: "2026-12-23T08:05:00Z")!), "5 分钟前")

        let expired = rooms[1]
        XCTAssertNil(expired.rejoinIntent())
        XCTAssertEqual(expired.gameName(in: []), "好友自由房")
        XCTAssertEqual(expired.statusTitle, "已结束")
    }

    func testRejectsMalformedRecentRoomPayloads() {
        let badPayloads = [
            #"{"ok":false,"rooms":[]}"#,
            #"{"ok":true,"rooms":[{"roomId":"r1","inviteCode":"bad","gameId":null,"rulesetId":null,"status":"waiting","visibility":"private","capacity":4,"memberCount":1,"isCurrentMember":true,"canRejoin":true,"updatedAt":"2026-12-23T08:00:00Z","players":[],"totalGames":0,"recentGames":[]}]}"#,
            #"{"ok":true,"rooms":[{"roomId":"r1","inviteCode":"ABC234","gameId":null,"rulesetId":null,"status":"waiting","visibility":"private","capacity":6,"memberCount":1,"isCurrentMember":true,"canRejoin":true,"updatedAt":"2026-12-23T08:00:00Z","players":[],"totalGames":0,"recentGames":[]}]}"#,
            #"{"ok":true,"rooms":[{"roomId":"r1","inviteCode":"ABC234","gameId":null,"rulesetId":null,"status":"waiting","visibility":"private","capacity":4,"memberCount":5,"isCurrentMember":true,"canRejoin":true,"updatedAt":"2026-12-23T08:00:00Z","players":[],"totalGames":0,"recentGames":[]}]}"#,
            #"{"ok":true,"rooms":[{"roomId":"dup","inviteCode":"ABC234","gameId":null,"rulesetId":null,"status":"waiting","visibility":"private","capacity":4,"memberCount":1,"isCurrentMember":true,"canRejoin":true,"updatedAt":"2026-12-23T08:00:00Z","players":[],"totalGames":0,"recentGames":[]},{"roomId":"dup","inviteCode":"DEF567","gameId":null,"rulesetId":null,"status":"waiting","visibility":"private","capacity":4,"memberCount":1,"isCurrentMember":true,"canRejoin":true,"updatedAt":"2026-12-23T08:00:00Z","players":[],"totalGames":0,"recentGames":[]}]}"#,
        ]
        for payload in badPayloads {
            XCTAssertThrowsError(try NativeRecentRoom.decodeList(Data(payload.utf8)), payload)
        }
    }

    @MainActor
    func testRecentRoomStoreLoadsAndIsolatesAccountSwitches() async {
        let accounts = RecentRoomTestAccounts(uid: "user-a")
        let service = MockRecentRoomService()
        let store = NativeRecentRoomStore(service: service, minimumRefreshInterval: 60)

        await store.refresh(accounts: accounts)
        XCTAssertEqual(store.rooms.count, 1)
        XCTAssertEqual(store.rooms[0].inviteCode, "ABC234")

        // Cached within refresh interval
        await store.refresh(accounts: accounts)
        let fetchCountAfterCache = await service.fetchCount
        XCTAssertEqual(fetchCountAfterCache, 1)

        // Switching accounts clears rooms immediately
        accounts.select("user-b")
        store.activate(accountID: "user-b")
        XCTAssertTrue(store.rooms.isEmpty)
        XCTAssertNil(store.error)

        // Stale in-flight response from user-a must not populate user-b
        await service.setBlock(true)
        let staleTask = Task { await store.refresh(accounts: accounts, force: true) }
        await service.waitForStart()
        accounts.select("user-c")
        store.activate(accountID: "user-c")
        await service.release()
        await staleTask.value
        XCTAssertTrue(store.rooms.isEmpty)
    }
}

@MainActor
private final class RecentRoomTestAccounts: IdentityScopedAccountAuthorizing {
    var user: AccountUser?
    var identityGeneration = UUID()
    init(uid: String) { user = AccountUser(id: uid) }
    func authorization(forceRefresh: Bool) async throws -> AuthorizedAccount {
        .init(userID: user!.id, accessToken: "synthetic-access")
    }
    func select(_ uid: String?) {
        user = uid.map { AccountUser(id: $0) }
        identityGeneration = UUID()
    }
}

private actor MockRecentRoomService: NativeRecentRoomServing {
    var fetchCount = 0
    private var shouldBlock = false
    private var waiter: CheckedContinuation<Void, Never>?

    func setBlock(_ block: Bool) { shouldBlock = block }
    func waitForStart() async { while waiter == nil { await Task.yield() } }
    func release() {
        shouldBlock = false
        waiter?.resume()
        waiter = nil
    }

    func recentRooms(limit: Int, identity: AuthorizedAccount) async throws -> [NativeRecentRoom] {
        fetchCount += 1
        if shouldBlock {
            await withCheckedContinuation { waiter = $0 }
        }
        return [
            NativeRecentRoom(
                roomId: "r-\(identity.userID)",
                inviteCode: "ABC234",
                gameId: "gomoku",
                rulesetId: "freestyle-15",
                status: .waiting,
                visibility: "private",
                capacity: 4,
                memberCount: 2,
                isCurrentMember: true,
                canRejoin: true,
                updatedAt: "2026-12-23T08:00:00Z",
                players: [],
                totalGames: 1,
                recentGames: []
            ),
        ]
    }
}
