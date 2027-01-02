import Foundation

/// Native allowlist. Page parameters never supply an issuer, identity, cookie
/// name, display name, exchange endpoint or consent text.
enum WebAuthorizationSite: String {
    case drive = "drive.yunle.fun"
    case cms = "cms.yunle.fun"
    case home = "home.yunle.fun"
    case resume = "resume.yunle.fun"
    case admin = "admin.yunle.fun"
    case support = "support.yunle.fun"

    init?(launchURL url: URL) {
        guard let host = url.host?.lowercased(), url.scheme == "https",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        self.init(rawValue: host)
    }

    var origin: String { "https://" + rawValue }
    var name: String {
        switch self {
        case .drive: return "云乐网盘"
        case .cms: return "云栈"
        case .home: return "云居"
        case .resume: return "云乐简历"
        case .admin: return "管理后台"
        case .support: return "支持中心"
        }
    }

    var cookieName: String {
        switch self {
        case .drive, .cms, .home, .resume: return ""
        case .admin: return "nuxt-session"
        case .support: return SupportCenterService.cookieName
        }
    }

    var permissions: String {
        switch self {
        case .drive, .cms: return "账号标识、昵称、头像和手机号验证状态"
        case .home: return "账号标识、昵称和头像，允许云居保持登录。"
        case .resume: return "账号标识、昵称、头像、邮箱和手机号验证状态"
        case .admin: return "账号标识、昵称、头像、邮箱和手机号验证状态"
        case .support: return "账号标识、昵称和头像，用于查看和提交你的工单。"
        }
    }

    var notice: String {
        switch self {
        case .drive, .cms, .home: return "将通过系统浏览器核对当前账号。首次使用或撤销授权后，需再次确认应用权限。"
        case .resume: return "将通过系统浏览器核对当前账号。登录不会上传本地简历，也不会覆盖本地联系资料。"
        case .admin: return "将通过系统浏览器核对账号和管理员权限。使用其他账号会切换云乐坊当前账号。"
        case .support: return "使用其他账号会切换云乐坊当前账号。"
        }
    }

    func allows(document: URL?) -> Bool {
        guard let document, Self(launchURL: document) == self else { return false }
        switch self {
        case .drive, .cms, .home:
            return document.path.isEmpty || document.path == "/" || document.path == "/login"
                || (self == .cms && ["/desktop-link", "/ios-link"].contains(document.path))
                || (self == .home && document.path == "/ha")
        case .resume:
            return ["", "/", "/user", "/editor", "/explore", "/settings"].contains(document.path)
        case .admin: return document.path == "/login"
        case .support:
            guard SupportCenterService.origin.absoluteString == origin else { return false }
            return ["/tickets", "/manage", "/contact", "/feedback", "/trust-safety"].contains {
                document.path == $0 || document.path.hasPrefix($0 + "/")
            }
        }
    }

    func sessionCookie(_ cookies: [HTTPCookie]) throws -> HTTPCookie {
        guard webClient == nil else { throw AccountError.invalidResponse }
        let matches = cookies.filter { $0.name == cookieName && $0.domain == rawValue
            && $0.path == "/" && $0.isSecure && $0.isHTTPOnly && !$0.value.isEmpty
            && ($0.expiresDate ?? .distantFuture) > Date() }
        guard matches.count == 1 else { throw AccountError.invalidResponse }
        return matches[0]
    }
}

extension WebAuthorizationSite {
    var webClient: String? {
        switch self {
        case .drive: return "drive-web"
        case .cms: return "cms-web"
        case .home: return "home-web"
        case .resume: return "web-resume-web"
        case .admin, .support: return nil
        }
    }

    var webResource: String {
        switch self {
        case .resume: return "https://api.yunle.fun"
        default: return origin
        }
    }

    var webScope: String {
        switch self {
        case .home: return "openid profile offline_access"
        case .resume: return "openid profile email"
        default: return "openid profile"
        }
    }

    var callbackHost: String {
        String(rawValue.split(separator: ".")[0])
    }
}

/// The site holds its PKCE verifier. Only its challenge and state cross into the host.
struct WebsitePKCE {
    let url: URL
    let state: String
    private let host: String
    private static let issuer = "https://auth.yunle.fun/api/auth"

    init?(site: WebAuthorizationSite, params: [String: Any]) {
        guard let client = site.webClient, let state = params["state"] as? String,
              let challenge = params["challenge"] as? String, params.count == 2,
              [state, challenge].allSatisfy({ value in
                  value.utf8.count == 43 && value.utf8.allSatisfy {
                      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
                  }
              }) else { return nil }
        var parts = URLComponents(string: Self.issuer + "/oauth2/authorize")!
        parts.queryItems = [
            .init(name: "client_id", value: client),
            .init(name: "resource", value: site.webResource),
            .init(name: "redirect_uri", value: site.origin + "/auth/callback"),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: site.webScope),
            .init(name: "state", value: "ylf_ios_" + state),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge)
        ]
        guard let url = parts.url else { return nil }
        self.url = url
        self.state = state
        host = site.callbackHost
    }

    func code(from callback: URL) throws -> String {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme == "yunlefun", parts.host == host, parts.percentEncodedPath == "/oidc",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let items = parts.queryItems, items.count == 3,
              items.contains(.init(name: "state", value: "ylf_ios_" + state)),
              items.contains(.init(name: "iss", value: Self.issuer)) else { throw AccountError.invalidResponse }
        if items.contains(.init(name: "error", value: "access_denied")) { throw AccountError.cancelled }
        guard let code = items.first(where: { $0.name == "code" })?.value,
              !code.isEmpty, code.utf8.count <= 2048 else { throw AccountError.invalidResponse }
        return code
    }
}
