import WebKit
import XCTest
@testable import YunleFun

final class AdminWebAuthorizationTests: XCTestCase {
    @MainActor
    func testBridgeRequiresBoundOriginDocumentAndStore() {
        let store = WKWebsiteDataStore.nonPersistent()
        let flow = WebAuthorizationCoordinator(site: .admin, store: store, accounts: AccountStore(), profileID: nil) {}
        let origin = WebAuthorizationSite.admin.origin
        let login = URL(string: origin + "/login?error=login_required")
        XCTAssertTrue(flow.permits(origin: origin, document: login, dataStore: store))
        XCTAssertFalse(flow.permits(origin: origin, document: login, dataStore: .nonPersistent()))
        XCTAssertFalse(flow.permits(origin: origin, document: login, dataStore: nil))
        XCTAssertFalse(flow.permits(origin: "https://support.yunle.fun", document: login, dataStore: store))
        XCTAssertFalse(flow.permits(origin: origin, document: URL(string: origin + "/settings"), dataStore: store))
        XCTAssertNil(WebAuthorizationSite(launchURL: URL(string: "https://play.yunle.fun")!))
    }

    func testSupportDoesNotInheritAdminOrGuestCredentials() throws {
        let site = WebAuthorizationSite.support
        for path in ["/tickets/42", "/feedback", "/contact?product=apps", "/manage", "/trust-safety/report"] {
            XCTAssertTrue(site.allows(document: URL(string: site.origin + path)))
        }
        for path in ["/auth/callback", "/api/v1/session", "/tickets-evil", "/login"] {
            XCTAssertFalse(site.allows(document: URL(string: site.origin + path)))
        }
        XCTAssertFalse(site.allows(document: URL(string: "https://admin.yunle.fun/tickets")))
        let cookies = [site.cookieName, SupportCenterService.guestCookieName, "nuxt-session"].flatMap {
            HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "\($0)=test; Secure; HttpOnly; Path=/"],
                               for: URL(string: site.origin)!)
        }
        XCTAssertEqual(try site.sessionCookie(cookies).name, site.cookieName)
        XCTAssertThrowsError(try WebAuthorizationSite.admin.sessionCookie(cookies))
        XCTAssertThrowsError(try site.sessionCookie(cookies.filter { $0.name != site.cookieName }))
    }

    @MainActor
    func testWebsiteSDKOnlyRetriesAnExplicitSameAccountResult() async throws {
        let web = WKWebView()
        for (supported, status, expected, calls) in [(false, "ok", "unsupported", 0),
            (true, "cancelled", "cancelled", 1), (true, "retry", "ok", 2), (true, "ok", "ok", 1)] {
            let result = try await web.callAsyncJavaScript("""
                const window = { webkit: { messageHandlers: { ylf: {
                    postMessage: async ({method, params}) => {
                        if (method === 'canIUse') return supported && params.method === 'authorizeWebsite'
                        if (method !== 'authorizeWebsite' || Object.keys(params).length) throw Error('unexpected request')
                        return ++calls === 1 ? status : 'ok'
                    }
                } } } };
                let calls = 0;
                \(YunleHostBridgeScript.source)
                return [await window.ylf.authorizeWebsite(), String(calls)];
                """, arguments: ["supported": supported, "status": status], in: nil, contentWorld: .page)
            XCTAssertEqual(result as? [String], [expected, String(calls)])
        }
    }

    func testWebPKCESitesBindIssuerHostAndState() throws {
        let state = String(repeating: "s", count: 43)
        let params = ["state": state, "challenge": String(repeating: "v", count: 43)]
        XCTAssertNil(WebsitePKCE(site: .admin, params: params))
        let cases: [(site: WebAuthorizationSite, client: String, resource: String, scope: String, callbackHost: String)] = [
            (.drive, "drive-web", "https://drive.yunle.fun", "openid profile", "drive"),
            (.cms, "cms-web", "https://cms.yunle.fun", "openid profile", "cms"),
            (.home, "home-web", "https://home.yunle.fun", "openid profile offline_access", "home"),
            (.resume, "web-resume-web", "https://api.yunle.fun", "openid profile email", "resume"),
        ]
        for expected in cases {
            let site = expected.site
            let request = try XCTUnwrap(WebsitePKCE(site: site, params: params))
            XCTAssertTrue(site.allows(document: URL(string: site.origin + "/")))
            XCTAssertFalse(site.allows(document: URL(string: site.origin + "/auth/callback")))
            XCTAssertNil(WebsitePKCE(site: site, params: ["state": state, "challenge": "bad"]))
            let query = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertTrue(query.contains(.init(name: "resource", value: expected.resource)))
            XCTAssertTrue(query.contains(.init(name: "scope", value: expected.scope)))
            XCTAssertTrue(query.contains(.init(name: "client_id", value: expected.client)))
            XCTAssertTrue(query.contains(.init(name: "redirect_uri", value: "https://\(expected.callbackHost).yunle.fun/auth/callback")))
            let callback = "yunlefun://\(expected.callbackHost)/oidc?code=abc&state=ylf_ios_\(state)&iss=https://auth.yunle.fun/api/auth"
            XCTAssertEqual(try request.code(from: URL(string: callback)!), "abc")
            for invalid in [callback + "&code=xyz", callback.replacingOccurrences(of: "auth.yunle.fun", with: "other.test"),
                            callback.replacingOccurrences(of: "ylf_ios_", with: "mismatch"),
                            callback.replacingOccurrences(of: "//\(expected.callbackHost)/", with: "//admin/")] {
                XCTAssertThrowsError(try request.code(from: URL(string: invalid)!))
            }
        }
        let resume = WebAuthorizationSite.resume
        for path in ["/user", "/editor", "/explore", "/settings"] {
            XCTAssertTrue(resume.allows(document: URL(string: resume.origin + path)))
        }
        for path in ["/auth/callback", "/api/session", "/unknown"] {
            XCTAssertFalse(resume.allows(document: URL(string: resume.origin + path)))
        }
        XCTAssertFalse(resume.allows(document: URL(string: "https://drive.yunle.fun/user")))
        XCTAssertTrue(WebAuthorizationSite.home.allows(document: URL(string: "https://home.yunle.fun/ha")))
        XCTAssertFalse(WebAuthorizationSite.home.allows(document: URL(string: "https://home.yunle.fun/other")))
    }

    func testOriginAndPKCE() throws {
        for url in ["http://admin.yunle.fun", "https://admin.yunle.fun.evil.test", "https://u@admin.yunle.fun",
                    "https://support.yunle.fun", "https://admin.yunle.fun:8443"] {
            XCTAssertNotEqual(WebAuthorizationSite(launchURL: URL(string: url)!), .admin)
        }
        let pkce = YunleAuthService.makePKCEChallenge()
        let url = AdminWebAuthorization.startURL(pkce)
        XCTAssertEqual(WebAuthorizationSite(launchURL: url), .admin)
        XCTAssertFalse(url.absoluteString.contains(pkce.codeVerifier))
        XCTAssertEqual(pkce.state.count, 32)
        XCTAssertEqual(pkce.codeChallenge.count, 43)
        XCTAssertTrue(url.absoluteString.contains(pkce.codeChallenge))
    }

    func testCallbackIsBoundToOneRequest() throws {
        let valid = "yunlefun://admin/oidc?state=one&code=ok"
        XCTAssertEqual(try AdminWebAuthorization.code(from: URL(string: valid)!, state: "one"), "ok")
        for url in [valid + "&code=two", valid + "&error=denied", valid + "#extra",
                    "yunlefun://admin/oidc?state=other&code=x", "yunlefun://auth/oidc?state=one&code=x",
                    "yunlefun://u@admin/oidc?state=one&code=x", "yunlefun://admin/oidc?state=one&code="] {
            XCTAssertThrowsError(try AdminWebAuthorization.code(from: URL(string: url)!, state: "one"))
        }
    }

    func testOnlySecureHostSessionCanEnterWebView() throws {
        func cookies(_ header: String) -> [HTTPCookie] {
            HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: AdminWebAuthorization.endpoint)
        }
        let header = "nuxt-session=opaque; Path=/; Secure; HttpOnly; SameSite=Lax"
        XCTAssertEqual(try WebAuthorizationSite.admin.sessionCookie(cookies(header)).value, "opaque")
        for bad in [header + "; Domain=yunle.fun", "nuxt-session=x; Path=/; HttpOnly",
                    "nuxt-session=x; Path=/; Secure", "other=x; Path=/; Secure; HttpOnly"] {
            XCTAssertThrowsError(try WebAuthorizationSite.admin.sessionCookie(cookies(bad)))
        }
    }

    @MainActor
    func testSessionIsInstalledOnlyInSelectedStore() async throws {
        let header = "nuxt-session=opaque; Path=/; Secure; HttpOnly; SameSite=Lax"
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: AdminWebAuthorization.endpoint)
        let cookie = try WebAuthorizationSite.admin.sessionCookie(cookies)
        let selected = WKWebsiteDataStore.nonPersistent()
        let other = WKWebsiteDataStore.nonPersistent()
        await selected.httpCookieStore.setCookie(cookie)
        let selectedCookies = await selected.httpCookieStore.allCookies()
        let otherCookies = await other.httpCookieStore.allCookies()
        XCTAssertEqual(try WebAuthorizationSite.admin.sessionCookie(selectedCookies).value, "opaque")
        XCTAssertTrue(otherCookies.isEmpty)
    }

    @MainActor
    func testSheetCompletesOnlyOnce() {
        var choices: [AuthorizationSheetChoice] = []
        let sheet = AuthorizationConsentViewController(content: .init(applicationName: "示例", applicationOrigin: "https://example.com",
            applicationIconURL: nil, accountName: "访客", accountAvatarURL: nil, permissionDescription: "资料", authorizationNotice: nil)) {
            choices.append($0)
        }
        sheet.loadViewIfNeeded()
        sheet.expire()
        sheet.expire()
        XCTAssertEqual(choices, [.cancel])
    }
}
