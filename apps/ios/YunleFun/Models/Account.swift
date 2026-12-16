import Foundation

struct AccountUser: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String?
    var username: String?
    var email: String?
    var phoneNumber: String?
    var picture: String?
    var description: String?
    var status: String?
    var isAnonymous: Bool?

    enum CodingKeys: String, CodingKey {
        case id = "sub"
        case name, nickname, username
        case preferredUsername = "preferred_username"
        case email, picture, status
        case metadata = "user_metadata"
        case phoneNumber = "phone_number"
        case description = "user_desc"
        case bio = "description"
        case isAnonymous = "is_anonymous"
    }

    private enum MetadataKeys: String, CodingKey { case avatarUrl, picture }

    init(id: String, name: String? = nil, username: String? = nil, email: String? = nil,
         phoneNumber: String? = nil, picture: String? = nil, description: String? = nil,
         status: String? = nil, isAnonymous: Bool? = nil) {
        self.id = id
        self.name = name
        self.username = username
        self.email = email
        self.phoneNumber = phoneNumber
        self.picture = picture
        self.description = description
        self.status = status
        self.isAnonymous = isAnonymous
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
            ?? container.decodeIfPresent(String.self, forKey: .nickname)
        username = try container.decodeIfPresent(String.self, forKey: .username)
            ?? container.decodeIfPresent(String.self, forKey: .preferredUsername)
        email = try container.decodeIfPresent(String.self, forKey: .email)
        phoneNumber = try container.decodeIfPresent(String.self, forKey: .phoneNumber)
        let metadata = try? container.nestedContainer(keyedBy: MetadataKeys.self, forKey: .metadata)
        let pictures = [
            try? container.decode(String.self, forKey: .picture),
            try? metadata?.decode(String.self, forKey: .avatarUrl),
            try? metadata?.decode(String.self, forKey: .picture)
        ]
        picture = pictures.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }.first
        description = try container.decodeIfPresent(String.self, forKey: .description)
            ?? container.decodeIfPresent(String.self, forKey: .bio)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        isAnonymous = try container.decodeIfPresent(Bool.self, forKey: .isAnonymous)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(username, forKey: .username)
        try container.encodeIfPresent(email, forKey: .email)
        try container.encodeIfPresent(phoneNumber, forKey: .phoneNumber)
        try container.encodeIfPresent(picture, forKey: .picture)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(status, forKey: .status)
        try container.encodeIfPresent(isAnonymous, forKey: .isAnonymous)
    }

    var avatarURL: URL? {
        guard let picture, let url = URL(string: picture),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    var displayName: String { name?.nilIfEmpty ?? username?.nilIfEmpty ?? "云乐坊用户" }
    var detail: String {
        if let username = username?.nilIfEmpty { return "@\(username)" }
        if let phone = phoneNumber?.nilIfEmpty {
            let digits = phone.filter(\.isNumber)
            return digits.count >= 7 ? "\(digits.prefix(3))••••\(digits.suffix(4))" : "手机号账号"
        }
        if let email = email?.nilIfEmpty, let at = email.firstIndex(of: "@") {
            return "\(email.prefix(1))•••\(email[at...])"
        }
        return "云乐坊账号"
    }

    var isUsable: Bool { !id.isEmpty && isAnonymous != true && status != "BLOCKED" }
}

struct AuthTokenResponse: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
    let subject: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", refreshToken = "refresh_token"
        case expiresIn = "expires_in", subject = "sub"
    }

    func credential(at now: Date) throws -> AccountCredential {
        guard !accessToken.isEmpty, !refreshToken.isEmpty, !subject.isEmpty, expiresIn > 0 else {
            throw AccountError.invalidResponse
        }
        return AccountCredential(accessToken: accessToken, refreshToken: refreshToken,
                                 expiresAt: now.addingTimeInterval(TimeInterval(expiresIn)))
    }
}

struct AccountCredential: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
}

struct SavedAccount: Codable, Equatable, Sendable {
    var user: AccountUser
    var credential: AccountCredential
}

struct AccountVaultState: Codable, Equatable, Sendable {
    var version = 1
    var deviceID = UUID().uuidString
    var accounts: [SavedAccount] = []
    var activeID: String?
}

struct AccountOverview: Equatable, Sendable {
    var revision = 0
    var users: [AccountUser] = []
    var activeID: String?
    var activeUser: AccountUser? { users.first { $0.id == activeID } }
}

struct AuthorizedAccount: Sendable {
    let userID: String
    let accessToken: String
}

struct OidcSignInRequest: Equatable, Sendable {
    let code: String
    let codeVerifier: String
    let redirectURI: String
}

enum WeChatAccountError: LocalizedError {
    case authorizationFailed

    var errorDescription: String? {
        switch self {
        case .authorizationFailed: return "微信授权未完成，请重试。"
        }
    }
}

enum AccountError: Error, Equatable, LocalizedError, Sendable {
    case invalidResponse, sessionChanged, signedOut, expiredSession, blockedAccount
    case rateLimited, unavailable, cancelled, storage, unsupportedVault

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "账号服务暂时无法使用，请稍后重试。"
        case .sessionChanged: return "账号已发生变化，请重新操作。"
        case .signedOut: return "请先登录云乐坊账号。"
        case .expiredSession: return "登录已过期，请重新登录。"
        case .blockedAccount: return "当前账号暂时无法登录，请联系支持。"
        case .rateLimited: return "操作有些频繁，请稍后再试。"
        case .unavailable: return "暂时无法连接账号服务，请稍后重试。"
        case .cancelled: return "已取消登录。"
        case .storage: return "无法安全保存账号，请解锁设备后重试。"
        case .unsupportedVault: return "本机账号数据暂时无法读取，原有数据已保留。"
        }
    }

    static func message(for error: Error) -> String {
        if let known = error as? AccountError { return known.errorDescription ?? "操作失败，请重试。" }
        if let problem = error as? ProfileProblem { return problem.message }
        if let known = error as? WeChatAccountError { return known.errorDescription ?? "微信授权未完成，请重试。" }
        if error is URLError { return "网络暂时无法连接，请检查网络后重试。" }
        return "操作未能完成，请稍后重试。"
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct PublicCloudAchievement: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let description: String?
    let effect: String?
    let condition: String?
    let goal: Int?
    let progress: Int?
    let unlockedAt: Double?

    var isUnlocked: Bool {
        if unlockedAt != nil { return true }
        if let progress, let goal, goal > 0 { return progress >= goal }
        return false
    }
}

struct PublicCloudAchievements: Decodable, Equatable, Sendable {
    let items: [PublicCloudAchievement]
    let equippedId: String?

    private enum CodingKeys: String, CodingKey {
        case items, equippedId
    }

    init(items: [PublicCloudAchievement] = [], equippedId: String? = nil) {
        self.items = items
        self.equippedId = equippedId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? container.decodeIfPresent([PublicCloudAchievement].self, forKey: .items)) ?? []
        equippedId = try? container.decodeIfPresent(String.self, forKey: .equippedId)
    }

    var unlockedItems: [PublicCloudAchievement] {
        let unlocked = items.filter(\.isUnlocked)
        guard let equippedId,
              let index = unlocked.firstIndex(where: { $0.id == equippedId }) else {
            return unlocked
        }
        var ordered = unlocked
        let equippedItem = ordered.remove(at: index)
        ordered.insert(equippedItem, at: 0)
        return ordered
    }

    var equipped: PublicCloudAchievement? {
        guard let equippedId else { return nil }
        return unlockedItems.first { $0.id == equippedId }
    }
}

struct PublicAccountProfile: Decodable, Equatable, Sendable {
    let userId: String
    let nickname: String?
    let login: String?
    let avatar: String?
    let description: String?
    let followersCount: Int?
    let followingCount: Int?
    let hideFollowers: Bool?
    let hideFollowing: Bool?
    let isMember: Bool?
    let cloudAchievements: PublicCloudAchievements?

    private enum CodingKeys: String, CodingKey {
        case userId, nickname, login, avatar, description
        case followersCount, followingCount, hideFollowers, hideFollowing, isMember, cloudAchievements
    }

    init(userId: String, nickname: String? = nil, login: String? = nil, avatar: String? = nil,
         description: String? = nil, followersCount: Int? = nil, followingCount: Int? = nil,
         hideFollowers: Bool? = nil, hideFollowing: Bool? = nil, isMember: Bool? = nil,
         cloudAchievements: PublicCloudAchievements? = nil) {
        self.userId = userId
        self.nickname = nickname
        self.login = login
        self.avatar = avatar
        self.description = description
        self.followersCount = followersCount
        self.followingCount = followingCount
        self.hideFollowers = hideFollowers
        self.hideFollowing = hideFollowing
        self.isMember = isMember
        self.cloudAchievements = cloudAchievements
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        userId = try container.decode(String.self, forKey: .userId)
        nickname = try container.decodeIfPresent(String.self, forKey: .nickname)
        login = try container.decodeIfPresent(String.self, forKey: .login)
        avatar = try container.decodeIfPresent(String.self, forKey: .avatar)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        followersCount = try? container.decodeIfPresent(Int.self, forKey: .followersCount)
        followingCount = try? container.decodeIfPresent(Int.self, forKey: .followingCount)
        hideFollowers = try? container.decodeIfPresent(Bool.self, forKey: .hideFollowers)
        hideFollowing = try? container.decodeIfPresent(Bool.self, forKey: .hideFollowing)
        isMember = try? container.decodeIfPresent(Bool.self, forKey: .isMember)
        cloudAchievements = try? container.decodeIfPresent(PublicCloudAchievements.self, forKey: .cloudAchievements)
    }

    var displayName: String {
        nickname?.trimmed.nilIfEmpty ?? login?.trimmed.nilIfEmpty ?? "云乐坊用户"
    }

    var trimmedBio: String? {
        description?.trimmed.nilIfEmpty
    }

    var visibleFollowingCount: Int? {
        hideFollowing != true ? followingCount.flatMap { $0 >= 0 ? $0 : nil } : nil
    }

    var visibleFollowersCount: Int? {
        hideFollowers != true ? followersCount.flatMap { $0 >= 0 ? $0 : nil } : nil
    }

    func applying(to identity: AccountUser) throws -> AccountUser {
        guard userId == identity.id else { throw AccountError.invalidResponse }
        var result = identity
        result.name = nickname?.trimmed.nilIfEmpty ?? identity.name
        result.username = login?.trimmed.nilIfEmpty ?? identity.username
        result.description = description ?? identity.description
        if let avatar, Self.displayURL(avatar) != nil { result.picture = avatar }
        return result
    }

    static func managed(_ value: String) -> Bool {
        value.range(of: #"^https://assets\.yunle\.fun/avatars/[a-z0-9_-]+\.(webp|png|jpe?g)\z"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func displayURL(_ value: String) -> URL? {
        guard managed(value) || value.range(
            of: #"^https://(avatars\.githubusercontent\.com|(thirdwx|wx|thirdqq|q[1-4])\.qlogo\.cn|lh[3-6]\.googleusercontent\.com)/[^\s\\]+\z"#,
            options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        return URL(string: value)
    }
}

struct ProfileChanges: Encodable, Sendable {
    var nickname: String?
    var description: String?
    var login: String?
    var avatar: String?

    static func temporary(_ value: String) -> Bool {
        value.range(of: #"^tmp_[0-9a-z]{6,16}\z"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func validLogin(_ value: String) -> Bool {
        !temporary(value) && value.range(of: #"^[a-z][0-9a-z_-]{5,19}\z"#, options: .regularExpression) != nil
    }
}

enum ProfileProblem: String, Error {
    case taken = "login_already_exists"
    case immutable = "login_immutable"
    case reserved = "login_reserved"

    var message: String {
        switch self {
        case .taken: return "该用户名已被占用，请换一个试试。"
        case .immutable: return "用户名已设置，无法再次修改。"
        case .reserved: return "该用户名为系统保留格式，请换一个试试。"
        }
    }
}
