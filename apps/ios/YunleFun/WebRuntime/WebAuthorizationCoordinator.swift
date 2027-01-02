import CryptoKit
import SwiftUI
import WebKit

/// One request per visible document. Web PKCE clients receive only their
/// own one-use code and account binding. Native tokens never cross the bridge.
@MainActor
final class WebAuthorizationCoordinator {
    let site: WebAuthorizationSite
    private let store: WKWebsiteDataStore
    var isPending: Bool { completion != nil }

    func permits(origin: String?, document: URL?, dataStore: WKWebsiteDataStore?) -> Bool {
        origin == site.origin && store === dataStore && site.allows(document: document)
    }

    private weak var accounts: AccountStore?
    private weak var modal: UIViewController?
    private let profileID: String?
    private let reopen: () -> Void
    private var completion: ((Any) -> Void)?
    private var webRequest: WebsitePKCE?
    private var deadline: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var requestID = UUID()
    private var retryWithLogin = false

    init(site: WebAuthorizationSite, store: WKWebsiteDataStore, accounts: AccountStore, profileID: String?, reopen: @escaping () -> Void) {
        self.site = site
        self.store = store
        self.accounts = accounts
        self.profileID = profileID
        self.reopen = reopen
    }

    func cancel() {
        if let sheet = modal as? AuthorizationConsentViewController { sheet.expire() }
        else { modal?.dismiss(animated: false) }
        finish("cancelled")
    }

    private func finish(_ result: Any) {
        requestID = UUID()
        deadline?.cancel()
        deadline = nil
        operation?.cancel()
        operation = nil
        modal = nil
        let reply = completion
        completion = nil
        webRequest = nil
        reply?(result)
    }

    func begin(from browser: WebViewController, webRequest: WebsitePKCE? = nil, reply: @escaping (Any) -> Void) {
        guard completion == nil, let accounts, !accounts.isRestoring, !accounts.isInitialRestorePending,
              accounts.user?.id == profileID, browser.viewIfLoaded?.window != nil,
              browser.presentedViewController == nil, !browser.isBeingDismissed,
              site.allows(document: browser.currentDocumentURL) else { return reply("unavailable") }
        guard (webRequest != nil) == (site.webClient != nil) else { return reply("unavailable") }
        self.webRequest = webRequest
        completion = reply
        let id = requestID
        deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000_000)
            guard !Task.isCancelled, self?.requestID == id else { return }
            self?.cancel()
        }
        guard let user = accounts.user, user.isUsable else {
            showLogin(from: browser, accounts: accounts, id: id)
            return
        }
        let generation = accounts.identityGeneration
        let content = AuthorizationSheetContent(
            applicationName: site.name, applicationOrigin: site.origin,
            applicationIconURL: nil, accountName: user.displayName, accountAvatarURL: user.picture,
            permissionDescription: site.permissions,
            authorizationNotice: site.notice)
        let sheet = AuthorizationConsentViewController(content: content) { [weak self, weak browser] choice in
            guard let self, self.requestID == id else { return }
            self.modal = nil
            guard let browser, browser.viewIfLoaded?.window != nil, accounts.identityGeneration == generation,
                  accounts.user?.id == user.id else { return self.finish("cancelled") }
            switch choice {
            case .cancel: self.finish("cancelled")
            case .other: self.showLogin(from: browser, accounts: accounts, id: id)
            case .current: self.authorize(browser, store: self.store, user: user, generation: generation, id: id)
            }
        }
        modal = sheet
        browser.present(sheet, animated: true)
    }

    private func showLogin(from browser: WebViewController, accounts: AccountStore, id: UUID) {
        let reopen = self.reopen
        let origin = accounts.identityGeneration
        let login = LoginView(authorizationApplication: site.name, onIdentityPublished: { [weak self, weak accounts] in
            // Changing identity destroys the previous WebView. Re-enter through
            // normal launch checks in the new profile, never adopt guest cookies.
            guard let accounts, accounts.user?.isUsable == true else { return }
            let generation = accounts.identityGeneration
            if generation == origin {
                // Selecting the same account keeps this WebView. Ask the page
                // to retry once the login form has finished dismissing.
                guard let self, self.requestID == id else { return }
                self.retryWithLogin = true
                self.modal?.dismiss(animated: true) { [weak self] in
                    if self?.requestID == id { self?.finish("retry") }
                }
                return
            }
            // resetIdentity normally settles this before publication. Be
            // idempotent if the presenting host still owns the old request.
            if self?.requestID == id { self?.cancel() }
            Task { @MainActor in
                await Task.yield()
                if accounts.identityGeneration == generation { reopen() }
            }
        }, onCancelled: { [weak self] in
            if self?.requestID == id { self?.finish("cancelled") }
        })
        let controller = UIHostingController(rootView: login.environmentObject(accounts))
        controller.isModalInPresentation = true
        modal = controller
        browser.present(controller, animated: true)
    }

    private func authorize(_ browser: WebViewController, store: WKWebsiteDataStore,
                           user: AccountUser, generation: UUID, id: UUID) {
        let ephemeral = retryWithLogin
        let site = self.site
        operation = Task { [weak self, weak browser] in
            @MainActor func current() -> Bool {
                guard !Task.isCancelled, self?.requestID == id, let accounts = self?.accounts,
                      accounts.identityGeneration == generation, accounts.user?.id == user.id,
                      accounts.user?.isUsable == true, browser?.viewIfLoaded?.window != nil,
                      self?.site.allows(document: browser?.currentDocumentURL) == true else { return false }
                return true
            }
            var result: Any = "failed"
            defer { if self?.requestID == id { self?.finish(result) } }
            do {
                guard current() else { return }
                let cookie: HTTPCookie
                switch site {
                case .drive, .cms, .home, .resume:
                    guard let request = self?.webRequest else { return }
                    let callback = try await OidcBrowserSession.authenticate(
                        url: request.url, prefersEphemeralSession: ephemeral)
                    guard current() else { return }
                    let code = try request.code(from: callback)
                    let digest = SHA256.hash(data: Data((code + ":" + user.id).utf8))
                    let binding = digest.map { String(format: "%02x", $0) }.joined()
                    result = ["code": code, "state": request.state, "binding": binding]
                    return
                case .admin:
                    let pkce = YunleAuthService.makePKCEChallenge()
                    let callback = try await OidcBrowserSession.authenticate(
                        url: AdminWebAuthorization.startURL(pkce), prefersEphemeralSession: ephemeral)
                    guard current() else { return }
                    let code = try AdminWebAuthorization.code(from: callback, state: pkce.state)
                    cookie = try await AdminWebAuthorization.exchange(code: code, verifier: pkce.codeVerifier, account: user.id)
                case .support:
                    guard let accounts = self?.accounts else { return }
                    let access = AccountRequestAccess<SupportCenterError>(accounts: accounts)
                    let boundary = AccountRequestBoundary(uid: user.id, generation: generation)
                    let session = try await access.perform(boundary: boundary) { identity in
                        try await SupportCenterService().connect(identity: identity, consent: true)
                    }
                    guard session.userID == user.id else { throw AccountError.invalidResponse }
                    cookie = try site.sessionCookie(session.cookies)
                }
                guard current() else { return }
                await store.httpCookieStore.setCookie(cookie)
                guard current() else { return }
                self?.retryWithLogin = false
                result = "ok"
            } catch AccountError.cancelled { result = "cancelled" }
            catch let error as AdminWebAuthorization.Failure {
                if error == .mismatch && current() { self?.retryWithLogin = true }
                result = error.rawValue
            } catch { result = "failed" }
        }
    }
}
