import Foundation

/// The browser completes the registered admin-web redirect. The verifier never
/// leaves this process until the cookie-free back-channel exchange with Admin.
enum AdminWebAuthorization {
    static let origin = WebAuthorizationSite.admin.origin
    static let endpoint = URL(string: origin + "/auth/native")!

    static func startURL(_ pkce: YunleAuthService.PKCEChallenge) -> URL {
        var url = URLComponents(string: origin + "/auth/oidc")!
        url.queryItems = [.init(name: "nativeState", value: pkce.state),
                          .init(name: "challenge", value: pkce.codeChallenge)]
        return url.url!
    }

    static func code(from url: URL, state: String) throws -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "yunlefun", parts.host == "admin", parts.percentEncodedPath == "/oidc",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let items = parts.queryItems, items.count == 2,
              items.contains(URLQueryItem(name: "state", value: state)) else { throw AccountError.invalidResponse }
        if items.contains(URLQueryItem(name: "error", value: "access_denied")) { throw AccountError.cancelled }
        guard let code = items.first(where: { $0.name == "code" })?.value,
              !code.isEmpty, code.utf8.count <= 2048 else { throw AccountError.invalidResponse }
        return code
    }

    enum Failure: String, Error {
        case denied = "not_allowed"
        case verify = "phone_verification_required"
        case mismatch = "account_mismatch"
    }

    static func exchange(code: String, verifier: String, account: String) async throws -> HTTPCookie {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("ios", forHTTPHeaderField: "X-YLF-Native")
        request.httpBody = try JSONEncoder().encode(["code": code, "codeVerifier": verifier, "account": account])
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: AuthRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == endpoint, http.statusCode == 200,
              let result = try JSONDecoder().decode([String: String].self, from: data)["result"]
        else { throw AccountError.invalidResponse }
        if let failure = Failure(rawValue: result) { throw failure }
        guard result == "ok" else { throw AccountError.invalidResponse }
        return try WebAuthorizationSite.admin.sessionCookie(session.configuration.httpCookieStorage?.cookies(for: endpoint) ?? [])
    }
}
