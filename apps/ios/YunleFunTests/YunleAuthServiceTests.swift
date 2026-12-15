import CryptoKit
import XCTest
#if os(macOS)
@testable import YunleFunMac
#else
@testable import YunleFun
#endif

final class YunleAuthServiceTests: XCTestCase {
    private var fixtures: [String] = []
    override func tearDown() { fixtures.forEach(AuthHTTPProtocol.unregister); super.tearDown() }

    func testPKCEAndAuthorizationURLUseExpectedOIDCContractWithoutDeletionWriteScope() throws {
        let auth = YunleAuthService()
        let pkce = YunleAuthService.makePKCEChallenge()
        XCTAssertGreaterThanOrEqual(pkce.codeVerifier.count, 43)
        XCTAssertGreaterThanOrEqual(pkce.state.count, 32)
        let expectedDigest = Data(SHA256.hash(data: Data(pkce.codeVerifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(pkce.codeChallenge, expectedDigest)

        let url = try auth.authorizationURL(state: pkce.state, codeChallenge: pkce.codeChallenge, prompt: "login")
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = Dictionary(
            (components.queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } },
            uniquingKeysWith: { _, latest in latest }
        )
        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, "auth.yunle.fun")
        XCTAssertEqual(components.path, "/api/auth/oauth2/authorize")
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["client_id"], "apps-native")
        XCTAssertEqual(query["redirect_uri"], "yunlefun://auth/callback")
        XCTAssertEqual(query["scope"], "openid profile email offline_access")
        XCTAssertFalse(query["scope"]?.contains("account:deletion:write") ?? true)
        XCTAssertEqual(query["resource"], "https://api.yunle.fun")
        XCTAssertEqual(query["state"], pkce.state)
        XCTAssertEqual(query["code_challenge"], pkce.codeChallenge)
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["prompt"], "login")
    }

    func testCallbackValidationEnforcesRedirectStateAndCancelMapping() throws {
        let auth = YunleAuthService()
        let pkce = YunleAuthService.makePKCEChallenge()
        let validURL = URL(string: "yunlefun://auth/callback?code=auth-code-123&state=\(pkce.state)")!
        let signIn = try auth.signInRequest(from: validURL, expectedState: pkce.state, codeVerifier: pkce.codeVerifier)
        XCTAssertEqual(signIn.code, "auth-code-123")
        XCTAssertEqual(signIn.codeVerifier, pkce.codeVerifier)
        XCTAssertEqual(signIn.redirectURI, "yunlefun://auth/callback")

        XCTAssertThrowsError(try auth.signInRequest(
            from: URL(string: "yunlefun://auth/callback?code=c&state=wrong")!,
            expectedState: pkce.state,
            codeVerifier: pkce.codeVerifier
        )) { XCTAssertEqual($0 as? AccountError, .invalidResponse) }

        XCTAssertThrowsError(try auth.signInRequest(
            from: URL(string: "yunlefun://auth/other?code=c&state=\(pkce.state)")!,
            expectedState: pkce.state,
            codeVerifier: pkce.codeVerifier
        )) { XCTAssertEqual($0 as? AccountError, .invalidResponse) }

        XCTAssertThrowsError(try auth.signInRequest(
            from: URL(string: "yunlefun://auth/callback?error=access_denied&state=\(pkce.state)")!,
            expectedState: pkce.state,
            codeVerifier: pkce.codeVerifier
        )) { XCTAssertEqual($0 as? AccountError, .cancelled) }
    }

    func testExchangeAuthorizationCodeExtractsSubjectFromJWTOrUserInfo() async throws {
        let idToken = Self.makeJWT(payload: ["sub": "user-jwt-1"])
        let (auth, fixture) = service([
            (200, #"{"access_token":"at-1","refresh_token":"rt-1","expires_in":3600,"id_token":"\#(idToken)"}"#),
        ])
        let token = try await auth.exchangeAuthorizationCode(
            OidcSignInRequest(code: "code-1", codeVerifier: "verifier-1", redirectURI: YunleAuthService.redirectURI),
            deviceID: "device-1"
        )
        XCTAssertEqual(token, AuthTokenResponse(accessToken: "at-1", refreshToken: "rt-1", expiresIn: 3600, subject: "user-jwt-1"))
        XCTAssertEqual(fixture.requests.count, 1)
        XCTAssertEqual(fixture.requests[0].url?.path, "/api/auth/oauth2/token")
        let form = try formBody(fixture.requests[0])
        XCTAssertEqual(form["grant_type"], "authorization_code")
        XCTAssertEqual(form["client_id"], "apps-native")
        XCTAssertEqual(form["code"], "code-1")
        XCTAssertEqual(form["code_verifier"], "verifier-1")
        XCTAssertEqual(form["redirect_uri"], "yunlefun://auth/callback")
        XCTAssertEqual(form["resource"], "https://api.yunle.fun")

        // Fallback to /userinfo when token payload and opaque tokens lack `sub`.
        let (fallbackAuth, fallbackFixture) = service([
            (200, #"{"access_token":"opaque-at","refresh_token":"opaque-rt","expires_in":1800}"#),
            (200, #"{"sub":"user-info-2","preferred_username":"alice","nickname":"Alice"}"#),
        ])
        let fallbackToken = try await fallbackAuth.exchangeAuthorizationCode(
            OidcSignInRequest(code: "code-2", codeVerifier: "verifier-2", redirectURI: YunleAuthService.redirectURI),
            deviceID: "device-2"
        )
        XCTAssertEqual(fallbackToken.subject, "user-info-2")
        XCTAssertEqual(fallbackFixture.requests.map { $0.url?.path }, ["/api/auth/oauth2/token", "/api/auth/oauth2/userinfo"])
    }

    func testRefreshUserInfoProfilePatchAndNoOpSignOut() async throws {
        let accessJWT = Self.makeJWT(payload: ["sub": "user-1"])
        let (auth, fixture) = service([
            (200, #"{"access_token":"\#(accessJWT)","expires_in":900}"#),
            (200, #"{"sub":"user-1","preferred_username":"yunyou","nickname":"云游","description":"Hello"}"#),
            (200, #"{"ok":true}"#),
        ])
        let refreshed = try await auth.refresh("keep-refresh", deviceID: "device-1")
        XCTAssertEqual(refreshed.refreshToken, "keep-refresh")
        XCTAssertEqual(refreshed.subject, "user-1")

        let user = try await auth.user(accessToken: refreshed.accessToken, deviceID: "device-1")
        XCTAssertEqual(user.id, "user-1")
        XCTAssertEqual(user.username, "yunyou")
        XCTAssertEqual(user.name, "云游")
        XCTAssertEqual(user.description, "Hello")

        try await auth.updateProfile(userID: "user-1", name: "新昵称", description: "新简介", accessToken: refreshed.accessToken, deviceID: "device-1")
        try await auth.signOut(accessToken: refreshed.accessToken, deviceID: "device-1")
        XCTAssertEqual(fixture.requests.count, 3)
        XCTAssertEqual(fixture.requests[2].httpMethod, "PATCH")
        XCTAssertEqual(fixture.requests[2].url?.path, "/v1/account/profiles/me")
        let patch = try jsonBody(fixture.requests[2])
        XCTAssertEqual(patch, ["nickname": "新昵称", "description": "新简介"])
    }

    func testErrorMappingForExpiredBlockedRateLimitedAndUnavailable() async throws {
        let (auth, fixture) = service([
            (400, #"{"error":"invalid_grant"}"#),
            (403, #"{"error":"user_disabled"}"#),
            (429, #"{"error":"too_many_requests"}"#),
            (503, #"{"error":"temporarily_unavailable"}"#),
        ])
        for expected in [AccountError.expiredSession, .blockedAccount, .rateLimited, .unavailable] {
            do { _ = try await auth.refresh("rt", deviceID: "dev"); XCTFail() }
            catch { XCTAssertEqual(error as? AccountError, expected) }
        }
        XCTAssertEqual(fixture.requests.count, 4)
    }

    private static func makeJWT(payload: [String: Any]) -> String {
        let headerData = try! JSONSerialization.data(withJSONObject: ["alg": "HS256", "typ": "JWT"])
        let payloadData = try! JSONSerialization.data(withJSONObject: payload)
        let encode: (Data) -> String = {
            $0.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return "\(encode(headerData)).\(encode(payloadData)).sig"
    }

    private func bodyData(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { throw AccountError.invalidResponse }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 4096)
        var collected = Data()
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { break }
            collected.append(bytes, count: count)
        }
        return collected
    }

    private func jsonBody(_ request: URLRequest) throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: bodyData(request))
    }

    private func formBody(_ request: URLRequest) throws -> [String: String] {
        let text = String(decoding: try bodyData(request), as: UTF8.self)
        var result: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                let k = String(parts[0]).removingPercentEncoding ?? String(parts[0])
                let v = String(parts[1]).removingPercentEncoding ?? String(parts[1])
                result[k] = v
            }
        }
        return result
    }

    private func service(_ replies: [(Int, String)]) -> (YunleAuthService, AuthHTTPFixture) {
        let host = UUID().uuidString.lowercased() + ".invalid"
        fixtures.append(host)
        let fixture = AuthHTTPFixture(replies: replies)
        AuthHTTPProtocol.register(host, fixture: fixture)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthHTTPProtocol.self]
        let origin = URL(string: "https://\(host)")!
        return (YunleAuthService(session: URLSession(configuration: config), authOrigin: origin, apiOrigin: origin), fixture)
    }
}

final class AuthHTTPFixture: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [URLRequest] = []
    private var replies: [(Int, String)]
    private var transportErrors: [URLError.Code]
    let contentType: String
    init(replies: [(Int, String)], contentType: String = "application/json", transportErrors: [URLError.Code] = []) {
        self.replies = replies; self.contentType = contentType; self.transportErrors = transportErrors
    }
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return received }
    func take(_ request: URLRequest) -> Result<(Int, String), URLError> {
        lock.lock(); defer { lock.unlock() }
        received.append(request)
        if !transportErrors.isEmpty { return .failure(URLError(transportErrors.removeFirst())) }
        return .success(replies.isEmpty ? (500, "{}") : replies.removeFirst())
    }
}

final class AuthHTTPProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var fixtures: [String: AuthHTTPFixture] = [:]
    static func register(_ host: String, fixture: AuthHTTPFixture) { lock.lock(); defer { lock.unlock() }; fixtures[host] = fixture }
    static func unregister(_ host: String) { lock.lock(); defer { lock.unlock() }; fixtures[host] = nil }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let fixture = Self.fixtures[request.url?.host ?? ""]
        Self.lock.unlock()
        guard let fixture else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let status: Int, body: String
        switch fixture.take(request) {
        case .success(let reply): (status, body) = reply
        case .failure(let error): client?.urlProtocol(self, didFailWithError: error); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                                            headerFields: ["Content-Type": fixture.contentType])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension YunleAuthServiceTests {
    func testContactSettingsUseAuthOriginAndOneFragmentChannel() throws {
        XCTAssertEqual(AccountContact.phone.settingsURL(userID: "123")?.absoluteString,
                       "https://auth.yunle.fun/account/contacts#uid=123&channel=phone")
        let url = try XCTUnwrap(AccountContact.email.settingsURL(userID: "a+b&channel=phone#"))
        XCTAssertNil(url.query)
        XCTAssertEqual(url.absoluteString, "https://auth.yunle.fun/account/contacts#uid=a%2Bb%26channel%3Dphone%23&channel=email")
        XCTAssertNil(AccountContact.email.settingsURL(userID: ""))
        XCTAssertNil(AccountContact.phone.settingsURL(userID: String(repeating: "a", count: 257)))
    }
}
