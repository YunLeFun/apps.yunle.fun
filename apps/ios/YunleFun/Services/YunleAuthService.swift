import CryptoKit
import Foundation
import Security

protocol AccountAuthenticating: Sendable {
    func exchangeAuthorizationCode(_ request: OidcSignInRequest, deviceID: String) async throws -> AuthTokenResponse
    func refresh(_ refreshToken: String, deviceID: String) async throws -> AuthTokenResponse
    func user(accessToken: String, deviceID: String) async throws -> AccountUser
    func signOut(accessToken: String, deviceID: String) async throws
    func updateProfile(userID: String, name: String, description: String, accessToken: String, deviceID: String) async throws
}

struct YunleAuthService: AccountAuthenticating {
    static let authOrigin = URL(string: "https://auth.yunle.fun")!
    static let platformAPIOrigin = URL(string: "https://api.yunle.fun")!
    static let profileNamespace = "https://auth.yunle.fun/api/auth"
    static let clientID = "apps-native"
    static let redirectURI = "yunlefun://auth/callback"
    static let defaultScopes = "openid profile email offline_access"
    static let resource = "https://api.yunle.fun"

    struct PKCEChallenge: Equatable, Sendable {
        let state: String
        let codeVerifier: String
        let codeChallenge: String
    }

    let session: URLSession
    let authOrigin: URL
    let apiOrigin: URL
    let clientID: String
    let redirectURI: String

    init(
        session: URLSession? = nil,
        authOrigin: URL = authOrigin,
        apiOrigin: URL = platformAPIOrigin,
        clientID: String = clientID,
        redirectURI: String = redirectURI
    ) {
        self.authOrigin = authOrigin
        self.apiOrigin = apiOrigin
        self.clientID = clientID
        self.redirectURI = redirectURI
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: config, delegate: AuthRedirectPolicy(), delegateQueue: nil)
        }
    }

    static func makePKCEChallenge() -> PKCEChallenge {
        let verifier = randomBase64URL(byteCount: 32)
        let digest = Data(SHA256.hash(data: Data(verifier.utf8)))
        let challenge = digest.base64URLEncodedString()
        let state = randomBase64URL(byteCount: 24)
        return PKCEChallenge(state: state, codeVerifier: verifier, codeChallenge: challenge)
    }

    func authorizationURL(state: String, codeChallenge: String, prompt: String? = nil,
                          scope: String = Self.defaultScopes, resource: String = Self.resource) throws -> URL {
        guard !state.isEmpty, !codeChallenge.isEmpty,
              var components = URLComponents(
                  url: authOrigin.appendingPathComponent("api/auth/oauth2/authorize"),
                  resolvingAgainstBaseURL: false
              ) else {
            throw AccountError.invalidResponse
        }
        var items = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "resource", value: resource),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        if let prompt = prompt?.nilIfEmpty {
            items.append(URLQueryItem(name: "prompt", value: prompt))
        }
        components.queryItems = items
        guard let url = components.url else { throw AccountError.invalidResponse }
        return url
    }

    func signInRequest(from callbackURL: URL, expectedState: String, codeVerifier: String) throws -> OidcSignInRequest {
        guard let expected = URLComponents(string: redirectURI),
              let incoming = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              incoming.scheme?.lowercased() == expected.scheme?.lowercased(),
              (incoming.host ?? "").lowercased() == (expected.host ?? "").lowercased(),
              incoming.path == expected.path else {
            throw AccountError.invalidResponse
        }
        let items = Dictionary(
            (incoming.queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } },
            uniquingKeysWith: { _, latest in latest }
        )
        if let errorCode = items["error"] {
            if errorCode == "access_denied" { throw AccountError.cancelled }
            throw Self.error(status: 400, code: errorCode)
        }
        guard !expectedState.isEmpty, items["state"] == expectedState,
              let code = items["code"]?.nilIfEmpty, !codeVerifier.isEmpty else {
            throw AccountError.invalidResponse
        }
        return OidcSignInRequest(code: code, codeVerifier: codeVerifier, redirectURI: redirectURI)
    }

    func exchangeAuthorizationCode(_ request: OidcSignInRequest, deviceID: String) async throws -> AuthTokenResponse {
        guard !request.code.isEmpty, !request.codeVerifier.isEmpty, !request.redirectURI.isEmpty else {
            throw AccountError.invalidResponse
        }
        return try await tokenRequest(
            form: [
                ("grant_type", "authorization_code"),
                ("client_id", clientID),
                ("code", request.code),
                ("redirect_uri", request.redirectURI),
                ("code_verifier", request.codeVerifier),
                ("resource", Self.resource),
            ],
            fallbackRefreshToken: nil,
            deviceID: deviceID
        )
    }

    func refresh(_ refreshToken: String, deviceID: String) async throws -> AuthTokenResponse {
        guard !refreshToken.isEmpty else { throw AccountError.expiredSession }
        return try await tokenRequest(
            form: [
                ("grant_type", "refresh_token"),
                ("client_id", clientID),
                ("refresh_token", refreshToken),
                ("resource", Self.resource),
            ],
            fallbackRefreshToken: refreshToken,
            deviceID: deviceID
        )
    }

    func user(accessToken: String, deviceID: String) async throws -> AccountUser {
        let data = try await send(
            url: authOrigin.appendingPathComponent("api/auth/oauth2/userinfo"),
            method: "GET",
            accessToken: accessToken,
            deviceID: deviceID
        )
        do { return try JSONDecoder().decode(AccountUser.self, from: data) }
        catch { throw AccountError.invalidResponse }
    }

    func signOut(accessToken: String, deviceID: String) async throws {
        // OIDC public tokens are cleared locally; auth.yunle.fun does not expose an oauth2 revocation endpoint.
    }

    func updateProfile(userID: String, name: String, description: String, accessToken: String, deviceID: String) async throws {
        _ = try await patchProfile(ProfileChanges(nickname: name, description: description),
                                   accessToken: accessToken, deviceID: deviceID)
    }

    private func tokenRequest(
        form: [(String, String)],
        fallbackRefreshToken: String?,
        deviceID: String
    ) async throws -> AuthTokenResponse {
        guard let body = formURLEncodedBody(form) else { throw AccountError.invalidResponse }
        let data = try await send(
            url: authOrigin.appendingPathComponent("api/auth/oauth2/token"),
            method: "POST",
            body: body,
            contentType: "application/x-www-form-urlencoded; charset=utf-8",
            accessToken: nil,
            deviceID: deviceID
        )
        let payload: OAuthTokenPayload
        do { payload = try JSONDecoder().decode(OAuthTokenPayload.self, from: data) }
        catch { throw AccountError.invalidResponse }

        guard let accessToken = payload.accessToken.nilIfEmpty,
              let refreshToken = payload.refreshToken?.nilIfEmpty ?? fallbackRefreshToken?.nilIfEmpty,
              payload.expiresIn > 0 else {
            throw AccountError.invalidResponse
        }

        let subject: String
        if let direct = payload.subject?.nilIfEmpty ?? Self.jwtSubject(payload.idToken) ?? Self.jwtSubject(accessToken) {
            subject = direct
        } else {
            let profile = try await user(accessToken: accessToken, deviceID: deviceID)
            guard let id = profile.id.nilIfEmpty else { throw AccountError.invalidResponse }
            subject = id
        }
        return AuthTokenResponse(accessToken: accessToken, refreshToken: refreshToken,
                                 expiresIn: payload.expiresIn, subject: subject)
    }

    private func send(
        url: URL,
        method: String,
        body: Data? = nil,
        contentType: String? = nil,
        accessToken: String?,
        deviceID: String
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if accessToken == nil && method == "GET" { request.timeoutInterval = 6 }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(deviceID, forHTTPHeaderField: "x-device-id")
        if let body { request.httpBody = body }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let accessToken { request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccountError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let body = try? JSONDecoder().decode(ServiceFailure.self, from: data)
            if let code = body?.code ?? body?.error, let problem = ProfileProblem(rawValue: code) { throw problem }
            throw Self.error(status: http.statusCode, code: body?.error ?? body?.code)
        }
        return data
    }

    static func error(status: Int, code: String?) -> AccountError {
        switch code {
        case "invalid_grant", "invalid_token", "unauthenticated", "access_token_expired": return .expiredSession
        case "invalid_status", "user_disabled", "account_restricted": return .blockedAccount
        case "access_denied": return .cancelled
        default:
            if status == 429 { return .rateLimited }
            if status == 401 { return .expiredSession }
            return .unavailable
        }
    }

    static func jwtSubject(_ token: String?) -> String? {
        guard let token = token?.nilIfEmpty else { return nil }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let payloadData = Data(base64URLEncoded: String(parts[1])),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let sub = json["sub"] as? String else { return nil }
        return sub.nilIfEmpty
    }

    private func formURLEncodedBody(_ items: [(String, String)]) -> Data? {
        let encoded = items.map { key, value in
            "\(key.formURLEncoded)=\(value.formURLEncoded)"
        }.joined(separator: "&")
        return encoded.data(using: .utf8)
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return Data(bytes).base64URLEncodedString()
    }

    private struct OAuthTokenPayload: Decodable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Int
        let idToken: String?
        let subject: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
            case idToken = "id_token"
            case subject = "sub"
        }
    }

    private struct ServiceFailure: Decodable {
        let error: String?
        let code: String?
    }
}

final class AuthRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded value: String) {
        var normalized = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder > 0 { normalized.append(String(repeating: "=", count: 4 - remainder)) }
        self.init(base64Encoded: normalized)
    }
}

private extension String {
    var formURLEncoded: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}

protocol AccountProfileServing: Sendable {
    func profile(userID: String, deviceID: String) async throws -> PublicAccountProfile
    func uploadAvatar(_ jpeg: Data, accessToken: String, deviceID: String) async throws -> String
    func saveProfile(_ changes: ProfileChanges, accessToken: String, deviceID: String) async throws -> PublicAccountProfile
}

extension YunleAuthService: AccountProfileServing {
    func profile(userID: String, deviceID: String) async throws -> PublicAccountProfile {
        var components = URLComponents(url: apiOrigin.appendingPathComponent("v1/account/profiles"),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "userId", value: userID)]
        guard let url = components?.url else { throw AccountError.invalidResponse }
        let data = try await send(url: url, method: "GET", accessToken: nil, deviceID: deviceID)
        return try JSONDecoder().decode(PublicAccountProfile.self, from: data)
    }

    func uploadAvatar(_ jpeg: Data, accessToken: String, deviceID: String) async throws -> String {
        struct Upload: Decodable { let fileID: String }
        guard !jpeg.isEmpty, jpeg.count <= 2 * 1024 * 1024 else { throw AccountError.invalidResponse }
        let body = ["contentType": "image/jpeg", "data": "data:image/jpeg;base64," + jpeg.base64EncodedString()]
        let data = try await send(url: apiOrigin.appendingPathComponent("v1/avatars"), method: "POST",
                                  body: JSONEncoder().encode(body), contentType: "application/json",
                                  accessToken: accessToken, deviceID: deviceID)
        let url = try JSONDecoder().decode(Upload.self, from: data).fileID
        guard PublicAccountProfile.managed(url) else { throw AccountError.invalidResponse }
        return url
    }

    func saveProfile(_ changes: ProfileChanges, accessToken: String, deviceID: String) async throws -> PublicAccountProfile {
        let data = try await patchProfile(changes, accessToken: accessToken, deviceID: deviceID)
        return try JSONDecoder().decode(PublicAccountProfile.self, from: data)
    }

    private func patchProfile(_ changes: ProfileChanges, accessToken: String, deviceID: String) async throws -> Data {
        try await send(url: apiOrigin.appendingPathComponent("v1/account/profiles/me"), method: "PATCH",
                                  body: JSONEncoder().encode(changes), contentType: "application/json",
                                  accessToken: accessToken, deviceID: deviceID)
    }
}

enum SettingsGrant: String {
    case contacts, security, deletion

    var client: YunleAuthService {
        if self == .deletion { return YunleAuthService() }
        return YunleAuthService(clientID: "apps-ios-" + rawValue, redirectURI: "yunlefun://auth/" + rawValue)
    }

    var scope: String {
        self == .deletion ? "openid account:deletion:read account:deletion:write" : "openid account:" + rawValue
    }

    var resource: String {
        self == .deletion ? YunleAuthService.resource : YunleAuthService.authOrigin.absoluteString
    }

    func authorizeURL(_ pkce: YunleAuthService.PKCEChallenge) throws -> URL {
        try client.authorizationURL(state: pkce.state, codeChallenge: pkce.codeChallenge,
                                    prompt: self == .deletion ? "login" : "login consent select_account",
                                    scope: scope, resource: resource)
    }
}

extension YunleAuthService {
    // A one-off authorization never replaces the signed-in account or enters its keychain.
    func settingsToken(_ request: OidcSignInRequest, grant: SettingsGrant, userID: String) async throws -> String {
        guard clientID == grant.client.clientID, request.redirectURI == redirectURI else { throw AccountError.invalidResponse }
        let body = formURLEncodedBody([
            ("grant_type", "authorization_code"), ("client_id", clientID), ("code", request.code),
            ("redirect_uri", redirectURI), ("code_verifier", request.codeVerifier), ("resource", grant.resource)
        ])
        let data = try await send(url: authOrigin.appendingPathComponent("api/auth/oauth2/token"), method: "POST",
                                  body: body, contentType: "application/x-www-form-urlencoded; charset=utf-8",
                                  accessToken: nil, deviceID: UUID().uuidString)
        let payload = try JSONDecoder().decode(OAuthTokenPayload.self, from: data)
        guard payload.expiresIn > 0, Self.jwtSubject(payload.accessToken) == userID else { throw AccountError.sessionChanged }
        return payload.accessToken
    }
}
