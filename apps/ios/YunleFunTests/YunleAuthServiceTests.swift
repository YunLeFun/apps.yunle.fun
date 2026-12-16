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
        var headers = ["Content-Type": fixture.contentType]
        if status == 302 { headers["Location"] = body }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                                            headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension YunleAuthServiceTests {
    func testSettingsGrantsHaveDedicatedClientsAndDoNotRequestRefresh() throws {
        for grant in [SettingsGrant.contacts, .security, .deletion] {
            let url = try grant.authorizeURL(YunleAuthService.makePKCEChallenge())
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let params = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(params["code_challenge_method"], "S256")
            XCTAssertFalse(try XCTUnwrap(params["scope"]).contains("offline_access"))
            if grant == .deletion {
                XCTAssertEqual(params["client_id"], "apps-native")
                XCTAssertEqual(params["resource"], "https://api.yunle.fun")
                XCTAssertEqual(params["prompt"], "login")
            } else {
                XCTAssertEqual(params["client_id"], "apps-ios-" + grant.rawValue)
                XCTAssertEqual(params["resource"], "https://auth.yunle.fun")
                XCTAssertEqual(params["scope"], "openid account:" + grant.rawValue)
                XCTAssertEqual(params["redirect_uri"], "yunlefun://auth/" + grant.rawValue)
                XCTAssertEqual(params["prompt"], "login consent select_account")
            }
        }
    }

    func testTemporarySettingsAccessCannotSwitchIdentityOrRequireRefreshToken() async throws {
        let jwt = Self.makeJWT(payload: ["sub": "a"])
        let (auth, fixture) = service(Array(repeating: (200, #"{"access_token":"\#(jwt)","expires_in":300}"#), count: 2))
        let request = OidcSignInRequest(code: "code", codeVerifier: "verifier", redirectURI: auth.redirectURI)
        let token = try await auth.settingsToken(request, grant: .deletion, userID: "a")
        XCTAssertEqual(token, jwt)
        XCTAssertEqual(try formBody(fixture.requests[0])["resource"], "https://api.yunle.fun")
        do {
            _ = try await auth.settingsToken(request, grant: .deletion, userID: "b")
            XCTFail("A different login must not authorize the action")
        } catch { XCTAssertEqual(error as? AccountError, .sessionChanged) }
    }

    #if os(iOS)
    func testDeletionPhaseOnlyOffersValidActions() {
        func phase(_ status: String, cancel: Bool = false, at: Double? = nil) -> DeletionStatus.Phase {
            DeletionStatus(status: status, canCancel: cancel, scheduledAt: at).phase
        }
        XCTAssertEqual(phase("none"), .available)
        XCTAssertEqual(phase("none", cancel: true), .unknown)
        XCTAssertEqual(phase("pending", cancel: true, at: 1900000000000), .pending(Date(timeIntervalSince1970: 1900000000)))
        XCTAssertEqual(phase("pending", cancel: true), .unknown)
        XCTAssertEqual(phase("pending"), .processing)
        XCTAssertEqual(phase("finalizing"), .processing)
        XCTAssertEqual(phase("completed"), .completed)
        XCTAssertEqual(phase("attention_required"), .attention)
        XCTAssertEqual(phase("future", cancel: true), .unknown)
    }

    func testSessionDatesWithAndWithoutFractionalSeconds() throws {
        let seconds = SecuritySessions.Entry(userAgent: nil, createdAt: "2026-01-01T00:00:00Z", current: true)
        let precise = SecuritySessions.Entry(userAgent: nil, createdAt: "2026-01-01T00:00:00.500Z", current: true)
        let start = try XCTUnwrap(seconds.loginDate)
        XCTAssertEqual(try XCTUnwrap(precise.loginDate).timeIntervalSince(start), 0.5, accuracy: 0.001)
    }

    func testApplicationGrantManagementUsesOnlySecurityToken() async throws {
        let host = "auth.yunle.fun"
        let fixture = AuthHTTPFixture(replies: [
            (200, #"{"grants":[{"clientId":"home-web","name":"云居","permissions":["读取账号基本资料"]}]}"#),
            (200, #"{"ok":true}"#)
        ])
        AuthHTTPProtocol.register(host, fixture: fixture)
        defer { AuthHTTPProtocol.unregister(host) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthHTTPProtocol.self]
        let session = URLSession(configuration: config)
        let api = AccountSecurityService(grant: .security, token: "security", userID: "uid", session: session)
        let contacts = AccountSecurityService(grant: .contacts, token: "contacts", userID: "uid", session: session)
        do {
            try await contacts.submit(.revokeGrant, ["clientId": "home-web"])
            XCTFail("Wrong grant")
        } catch { XCTAssertEqual(error as? AccountError, .invalidResponse) }
        let list: ApplicationGrants = try await api.call(.grants)
        let entry = try XCTUnwrap(list.grants.first)
        XCTAssertEqual(entry.name, "云居")
        try await api.submit(.revokeGrant, ["clientId": entry.id])
        XCTAssertEqual(fixture.requests.map { $0.url?.path }, ["/account/security/grants", "/account/security/grants/revoke"])
        XCTAssertEqual(fixture.requests.map { $0.httpMethod }, ["GET", "POST"])
        XCTAssertTrue(fixture.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer security" })
        XCTAssertEqual(try jsonBody(fixture.requests[1])["clientId"], "home-web")
    }

    func testContactCodeAndDeletionRequestsNeverShareTokens() async throws {
        let auth = "auth.yunle.fun", platform = "api.yunle.fun"
        let fixture = AuthHTTPFixture(replies: [
            (200, #"{"id":"challenge"}"#), (200, #"{"ok":true}"#),
            (200, #"{"status":"none","canCancel":false}"#),
            (200, #"{"status":"pending","canCancel":true,"scheduledAt":1900000000000}"#),
            (200, #"{"status":"none","canCancel":false}"#)
        ])
        for host in [auth, platform] { AuthHTTPProtocol.register(host, fixture: fixture) }
        defer { for host in [auth, platform] { AuthHTTPProtocol.unregister(host) } }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthHTTPProtocol.self]
        let session = URLSession(configuration: config)
        let phone = AccountSecurityService(grant: .contacts, token: "phone", userID: "uid", session: session)
        let deletion = AccountSecurityService(grant: .deletion, token: "delete", userID: "uid", session: session)
        do {
            let _: DeletionStatus = try await phone.call(.requestDeletion)
            XCTFail("Reject resource confusion before transmission")
        } catch { XCTAssertEqual(error as? AccountError, .invalidResponse) }
        let challenge: ContactChallenge = try await phone.call(.begin, ["channel": "phone", "target": "13800001234"])
        try await phone.submit(.verify, ["channel": "phone", "code": "000001", "id": challenge.id])
        let initial: DeletionStatus = try await deletion.call(.deletionStatus)
        XCTAssertEqual(initial.status, "none")
        let pending: DeletionStatus = try await deletion.call(.requestDeletion)
        XCTAssertTrue(pending.canCancel)
        XCTAssertEqual(pending.scheduledAt, 1900000000000)
        let cancelled: DeletionStatus = try await deletion.call(.cancelDeletion)
        XCTAssertFalse(cancelled.canCancel)
        XCTAssertEqual(fixture.requests.map { $0.url?.host }, [auth, auth, platform, platform, platform])
        XCTAssertEqual(fixture.requests.map { $0.httpMethod }, ["POST", "POST", "GET", "POST", "DELETE"])
        XCTAssertEqual(fixture.requests[0].url?.path, "/account/contacts/begin")
        XCTAssertEqual(try jsonBody(fixture.requests[1])["uid"], "uid")
        for request in fixture.requests.dropFirst(2) {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer delete")
            XCTAssertEqual(request.url?.path, "/v1/account/deletion")
        }
    }
    #endif
}

#if os(iOS)
extension YunleAuthServiceTests {
    @MainActor
    func testSettingsAvailabilityReusesProbesAndRetainsResultsOnFailure() async throws {
        let enabled = (302, "https://auth.yunle.fun/login")
        let disabled = (400, "")
        let failure = (503, "")
        let (auth, fixture) = service([enabled, enabled, disabled, disabled, failure, failure, enabled, enabled])
        let host = try XCTUnwrap(YunleAuthService.authOrigin.host)
        AuthHTTPProtocol.register(host, fixture: fixture)
        defer { AuthHTTPProtocol.unregister(host) }
        let cache = SettingsAvailability(session: auth.session)
        let start = Date()
        await cache.load(now: start)
        await cache.load(now: start.addingTimeInterval(299))
        XCTAssertEqual(fixture.requests.count, 2)
        XCTAssertEqual(cache.contactsReady, true)
        XCTAssertEqual(cache.securityReady, true)

        let expiry = start.addingTimeInterval(300)
        await cache.load(now: expiry)
        XCTAssertEqual(cache.contactsReady, false)
        XCTAssertEqual(cache.securityReady, false)
        await cache.load(force: true, now: expiry)
        XCTAssertTrue(cache.failed)
        XCTAssertEqual(cache.contactsReady, false)
        XCTAssertEqual(cache.securityReady, false)
        await cache.load(now: expiry)
        XCTAssertFalse(cache.failed)
        XCTAssertEqual(cache.contactsReady, true)
        XCTAssertEqual(cache.securityReady, true)
        XCTAssertEqual(fixture.requests.count, 8)
    }

    func testSettingsRolloutUsesIndependentClientsAndEscapesContactFragment() async throws {
        let (auth, fixture) = service([(400, #"{"error":"invalid_request"}"#), (302, "https://auth.yunle.fun/login?state=example")])
        let host = try XCTUnwrap(YunleAuthService.authOrigin.host)
        AuthHTTPProtocol.register(host, fixture: fixture)
        defer { AuthHTTPProtocol.unregister(host) }
        let ready = try await SettingsGrant.contacts.registered(session: auth.session)
        XCTAssertFalse(ready)
        let enabled = try await SettingsGrant.security.registered(session: auth.session)
        XCTAssertTrue(enabled)
        XCTAssertEqual(fixture.requests.first?.value(forHTTPHeaderField: "Accept"), "text/html")
        XCTAssertNil(fixture.requests.first?.value(forHTTPHeaderField: "Authorization"))
        let url = try XCTUnwrap(SettingsGrant.contactCenter(userID: "id&channel=phone", phone: false))
        XCTAssertEqual(url.absoluteString, "https://auth.yunle.fun/account/contacts#uid=id%26channel%3Dphone&channel=email")
        XCTAssertNil(SettingsGrant.contactCenter(userID: "", phone: true))
    }
}
#endif
