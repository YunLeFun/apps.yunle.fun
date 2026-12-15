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
        case phoneNumber = "phone_number"
        case description = "user_desc"
        case bio = "description"
        case isAnonymous = "is_anonymous"
    }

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
        picture = try container.decodeIfPresent(String.self, forKey: .picture)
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
        if let known = error as? WeChatAccountError { return known.errorDescription ?? "微信授权未完成，请重试。" }
        if error is URLError { return "网络暂时无法连接，请检查网络后重试。" }
        return "操作未能完成，请稍后重试。"
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
