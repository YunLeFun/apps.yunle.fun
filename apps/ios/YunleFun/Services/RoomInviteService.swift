import Foundation

struct RoomInviteFriend: Decodable, Identifiable {
    var playing: Bool?
    var inviteCode: String?
    let userId: String
    let login: String?
    let nickname: String
    let avatar: String?
    let isMember: Bool?
    let isFollowing: Bool?
    let hasAvatarField: Bool

    var id: String { userId }

    private enum CodingKeys: String, CodingKey {
        case playing, inviteCode, userId, login, nickname, avatar, isMember, isFollowing
    }

    init(playing: Bool? = nil, inviteCode: String? = nil, userId: String, login: String? = nil,
         nickname: String, avatar: String? = nil, isMember: Bool? = nil, isFollowing: Bool? = nil,
         hasAvatarField: Bool = true) {
        self.playing = playing
        self.inviteCode = inviteCode
        self.userId = userId
        self.login = login
        self.nickname = nickname
        self.avatar = avatar
        self.isMember = isMember
        self.isFollowing = isFollowing
        self.hasAvatarField = hasAvatarField
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        userId = try container.decode(String.self, forKey: .userId)
        nickname = (try? container.decodeIfPresent(String.self, forKey: .nickname)) ?? ""
        login = try? container.decodeIfPresent(String.self, forKey: .login)
        playing = try? container.decodeIfPresent(Bool.self, forKey: .playing)
        inviteCode = try? container.decodeIfPresent(String.self, forKey: .inviteCode)
        hasAvatarField = container.contains(.avatar)
        avatar = try? container.decodeIfPresent(String.self, forKey: .avatar)
        isMember = try? container.decodeIfPresent(Bool.self, forKey: .isMember)
        isFollowing = try? container.decodeIfPresent(Bool.self, forKey: .isFollowing)
    }

    var displayName: String {
        nickname.trimmed.nilIfEmpty ?? login?.trimmed.nilIfEmpty ?? "云乐坊用户"
    }

    var normalizedLogin: String? {
        login?.trimmed.nilIfEmpty
    }

    var resolvedAvatarURLString: String? {
        avatar?.trimmed.nilIfEmpty
    }

    func accountUser(fallbackAvatar: String? = nil) -> AccountUser {
        AccountUser(id: userId, name: displayName, username: normalizedLogin,
                    picture: resolvedAvatarURLString ?? fallbackAvatar)
    }
}

struct RoomInviteMessage: Decodable, Identifiable {
    struct Actor: Decodable { let nickname: String }
    struct Room: Decodable {
        let inviteCode: String
        let gameId: String?

        var intent: NativeGameRoomIntent? {
            guard NativeGameRoomIntent.validCode(inviteCode) else { return nil }
            return try? NativeGameRoomIntent(input: inviteCode)
        }
    }
    struct WebBuild: Decodable {
        let projectId: String
        let title: String
        let expiresAt: Double

        var isValid: Bool {
            WebBuildValue.id(projectId) && WebBuildValue.text(title, limit: 50) && CommunityValue.timestamp(expiresAt)
        }
    }

    let id: String
    var read: Bool?
    let actor: Actor
    let type: String?
    let roomInvite: Room?
    let roomInviteReply: String?
    let roomInviteGameId: String?
    let webBuildInvite: WebBuild?

    var webBuild: WebBuild? {
        guard type == "web_build_invite", WebBuildValue.inviteID(id),
              let webBuildInvite, webBuildInvite.isValid else { return nil }
        return webBuildInvite
    }

    var isLaterReply: Bool { type == "room_invite_reply" && roomInviteReply == "later" }
    var hasRepliedLater: Bool { roomInviteReply == "later" }
}

struct RoomInvitePage<Item: Decodable>: Decodable {
    let items: [Item]
    let nextSkip: Int?
    let repliesEnabled: Bool?
}

enum RoomInviteError: LocalizedError, AccountRequestFailure {
    case unauthorized, identityChanged, unavailable, roomUnavailable, inviteUnavailable, notMutual, recipientUnavailable

    var isUnauthorized: Bool { self == .unauthorized }
    var errorDescription: String? {
        switch self {
        case .unauthorized, .identityChanged: return "请确认当前账号后重试。"
        case .unavailable: return "暂时无法处理游戏邀请，请稍后重试。"
        case .roomUnavailable: return "这个房间已不可邀请，请返回房间后重试。"
        case .inviteUnavailable: return "这条邀请已无法回复。"
        case .notMutual: return "互相关注后才能发送邀请或回复。"
        case .recipientUnavailable: return "对方暂时无法接收邀请或回复。"
        }
    }
}

struct RoomInviteService {
    private let session: URLSession
    private let apiOrigin: URL
    private static let pageSize = 20

    init(session: URLSession? = nil, apiOrigin: URL = YunleAuthService.platformAPIOrigin) {
        self.apiOrigin = apiOrigin
        if let session { self.session = session }
        else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: config, delegate: RoomInviteRedirectPolicy(), delegateQueue: nil)
        }
    }

    func friends(skip: Int, identity: AuthorizedAccount) async throws -> RoomInvitePage<RoomInviteFriend> {
        try await page("v1/social/room-invites/friends", skip: skip, identity: identity)
    }

    func messages(skip: Int, identity: AuthorizedAccount) async throws -> RoomInvitePage<RoomInviteMessage> {
        try await page(
            "v1/social/room-invites",
            skip: skip,
            identity: identity,
            extraQuery: [
                URLQueryItem(name: "includeReplies", value: "true"),
                URLQueryItem(name: "includeWebBuild", value: "true"),
            ]
        )
    }

    func send(room: NativeGameRoomIntent, to friend: RoomInviteFriend, identity: AuthorizedAccount) async throws {
        let receipt: Receipt = try await call(
            "v1/social/room-invites",
            method: "POST",
            fields: ["targetId": friend.id, "inviteCode": room.inviteCode],
            identity: identity
        )
        try requireSuccess(receipt)
    }

    func replyLater(to inviteID: String, identity: AuthorizedAccount) async throws {
        guard !inviteID.isEmpty, !inviteID.contains("/"), !inviteID.contains("?"), !inviteID.contains("#"), inviteID != ".", inviteID != ".." else {
            throw RoomInviteError.inviteUnavailable
        }
        let encoded = inviteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? inviteID
        let receipt: Receipt = try await call(
            "v1/social/room-invites/\(encoded)/defer",
            method: "POST",
            fields: [:],
            identity: identity
        )
        try requireSuccess(receipt)
    }

    private func requireSuccess(_ receipt: Receipt) throws {
        guard receipt.ok else {
            switch receipt.code {
            case "room_unavailable", "invalid_room": throw RoomInviteError.roomUnavailable
            case "invite_unavailable": throw RoomInviteError.inviteUnavailable
            case "not_mutual": throw RoomInviteError.notMutual
            case "recipient_unavailable": throw RoomInviteError.recipientUnavailable
            default: throw RoomInviteError.unavailable
            }
        }
    }

    private struct Receipt: Decodable { let ok: Bool; let code: String? }

    private func page<Item: Decodable & Identifiable>(
        _ path: String,
        skip: Int,
        identity: AuthorizedAccount,
        extraQuery: [URLQueryItem] = []
    ) async throws -> RoomInvitePage<Item> {
        guard (0...1_000_000).contains(skip) else { throw RoomInviteError.unavailable }
        let query = [
            URLQueryItem(name: "skip", value: String(skip)),
            URLQueryItem(name: "limit", value: String(Self.pageSize)),
        ] + extraQuery
        let result: RoomInvitePage<Item> = try await call(path, method: "GET", query: query, identity: identity)
        guard result.items.count <= Self.pageSize, Set(result.items.map(\.id)).count == result.items.count,
              result.nextSkip == nil || result.nextSkip == skip + Self.pageSize else { throw RoomInviteError.unavailable }
        return result
    }

    private func call<Value: Decodable>(
        _ path: String,
        method: String,
        query: [URLQueryItem] = [],
        fields: [String: Any]? = nil,
        identity: AuthorizedAccount
    ) async throws -> Value {
        var components = URLComponents(url: apiOrigin.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let endpoint = components?.url else { throw RoomInviteError.unavailable }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("Bearer \(identity.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let fields {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RoomInviteError.unavailable }
        if http.statusCode == 401 { throw RoomInviteError.unauthorized }
        guard (200..<300).contains(http.statusCode), data.count <= 512 * 1024,
              let value = try? JSONDecoder().decode(Value.self, from: data) else { throw RoomInviteError.unavailable }
        return value
    }
}

private final class RoomInviteRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct FriendRelation: Decodable, Equatable {
    let isFollowing: Bool
    let isFollowedBy: Bool
    var isFriend: Bool { isFollowing && isFollowedBy }
}

extension RoomInviteService {
    /// Resolve public handles exactly as yunle.fun/u does. No bearer token is sent to this endpoint.
    func publicUser(_ identifier: String) async throws -> PublicAccountProfile? {
        guard UserLink.valid(identifier) else { throw RoomInviteError.unavailable }
        let canBeLogin = identifier.range(of: #"^[A-Za-z][A-Za-z0-9_-]{2,24}\z"#, options: .regularExpression) != nil
        for key in canBeLogin ? ["login", "userId"] : ["userId"] {
            var parts = URLComponents(url: apiOrigin.appendingPathComponent("v1/account/profiles"), resolvingAgainstBaseURL: false)
            parts?.queryItems = [URLQueryItem(name: key, value: identifier)]
            guard let url = parts?.url else { throw RoomInviteError.unavailable }
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else { throw RoomInviteError.unavailable }
            if http.statusCode == 404 { continue }
            guard http.statusCode == 200, data.count <= 512 * 1024,
                  let profile = try? JSONDecoder().decode(PublicAccountProfile.self, from: data),
                  UserLink.valid(profile.userId),
                  key == "login" ? profile.login?.lowercased() == identifier.lowercased() : profile.userId == identifier
            else { throw RoomInviteError.unavailable }
            return profile
        }
        return nil
    }

    func relation(to id: String, identity: AuthorizedAccount) async throws -> FriendRelation {
        guard UserLink.valid(id), id != identity.userID else { throw RoomInviteError.unavailable }
        return try await call("v1/social/relations/" + id, method: "GET", identity: identity)
    }

    func setFollowing(_ following: Bool, id: String, identity: AuthorizedAccount) async throws {
        struct Result: Decodable { let following: Bool }
        guard UserLink.valid(id), id != identity.userID else { throw RoomInviteError.unavailable }
        let result: Result = try await call("v1/social/following/" + id, method: following ? "PUT" : "DELETE", identity: identity)
        guard result.following == following else { throw RoomInviteError.unavailable }
    }
}

struct SocialNotice: Decodable, Identifiable {
    struct Reward: Decodable { let rewardName: String? }
    let id: String
    let read: Bool
    let actor: RoomInviteFriend?
    let reward: Reward?
}

/// Retain only the first page for each group, including successful empty results.
@MainActor
final class InvitePageCache<Item: Decodable> {
    private(set) var page: RoomInvitePage<Item>?
    private var updatedAt: Date?

    func store(_ page: RoomInvitePage<Item>, now: Date = Date()) {
        self.page = page
        updatedAt = now
    }

    func isFresh(now: Date = Date()) -> Bool {
        guard let updatedAt else { return false }
        return (0..<30).contains(now.timeIntervalSince(updatedAt))
    }

    func invalidate() { updatedAt = nil }
}

@MainActor
final class FriendDirectoryCache {
    private var groups: [FriendGroup: InvitePageCache<RoomInviteFriend>] = [:]

    func pages(for group: FriendGroup) -> InvitePageCache<RoomInviteFriend> {
        if let cached = groups[group] { return cached }
        let cache = InvitePageCache<RoomInviteFriend>()
        groups[group] = cache
        return cache
    }

    func invalidate() {
        for cache in groups.values { cache.invalidate() }
    }
}

enum FriendGroup: String, CaseIterable {
    case mutual, following, followers, recent
    var title: String {
        switch self {
        case .mutual: return "互关好友"
        case .following: return "关注"
        case .followers: return "粉丝"
        case .recent: return "最近玩伴"
        }
    }

    var systemImage: String {
        switch self {
        case .mutual: return "person.2.fill"
        case .following: return "person.badge.plus"
        case .followers: return "person.wave.2"
        case .recent: return "gamecontroller"
        }
    }
}

extension RoomInviteService {
    func directory(_ group: FriendGroup, skip: Int, identity: AuthorizedAccount) async throws -> RoomInvitePage<RoomInviteFriend> {
        guard group != .recent else { throw RoomInviteError.unavailable }
        if group == .mutual {
            return try await page("v1/social/room-invites/friends", skip: skip, identity: identity,
                                  extraQuery: [URLQueryItem(name: "presence", value: "true")])
        }
        guard UserLink.valid(identity.userID) else { throw RoomInviteError.unavailable }
        return try await page("v1/social/users/\(identity.userID)/\(group.rawValue)", skip: skip, identity: identity)
    }

    func notices(_ skip: Int, _ identity: AuthorizedAccount) async throws -> RoomInvitePage<SocialNotice> {
        try await page("v1/social/notifications", skip: skip, identity: identity)
    }

    func markRead(_ ids: [String], _ identity: AuthorizedAccount) async throws {
        guard !ids.isEmpty else { return }
        let result: Receipt = try await call("v1/social/notifications/read", method: "POST", fields: ["ids": ids], identity: identity)
        try requireSuccess(result)
    }

    func unread(_ identity: AuthorizedAccount) async throws -> Bool {
        struct Count: Decodable { let unread: Int }
        let count: Count = try await call("v1/social/notifications/unread-count", method: "GET", identity: identity)
        return count.unread > 0
    }
}
