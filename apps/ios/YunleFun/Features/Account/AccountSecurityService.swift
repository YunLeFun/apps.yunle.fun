import Combine
import AuthenticationServices
import Foundation

struct SecurityIssue: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }

    init(status: Int, code: String?) {
        switch code {
        case "step_up_required": message = "本次身份验证已过期，请重新验证后再操作。"
        case "invalid_proof": message = "未能验证第三方授权，请重新授权。"
        case "already_linked": message = "此账号已关联，请先检查现有绑定。"
        case "same_contact": message = "请填写新的联系方式。"
        case "invalid_target": message = "请检查手机号或邮箱格式。"
        case "invalid_code", "invalid": message = "验证码有误或已过期。"
        case "unavailable": message = "该联系方式暂不可用，请检查是否已绑定。"
        case "weak_password", "invalid_password_length": message = "请使用 12 至 128 位、不含个人信息的更强密码。"
        case "password_change_failed", "invalid_password": message = "请检查原密码并重试。"
        case "lockout_prevented": message = "请先添加另一种可用的登录方式。"
        case "account_mismatch": message = "登录账号不一致，请使用当前账号重新验证。"
        default:
            switch status {
            case 401, 403: message = "授权已过期或当前账号无权操作，请重新验证。"
            case 429: message = "操作过于频繁，请稍后再试。"
            case 404: message = "该功能暂未开放。"
            default: message = "未能确认操作结果，请刷新后重试。"
            }
        }
    }
}

struct SecuritySnapshot: Decodable {
    let hasPassword: Bool
    let passwordEnabled: Bool
    let passkeyEnabled: Bool
    let canDeletePasskey: Bool
    let passkeys: [Key]
    struct Key: Decodable, Identifiable {
        let id: String
        let name: String
    }
}

struct ApplicationGrants: Decodable {
    let grants: [Entry]
    struct Entry: Decodable, Identifiable {
        let clientId: String
        let name: String
        let permissions: [String]
        var id: String { clientId }
    }
}

struct SecuritySessions: Decodable {
    let sessions: [Entry]
    struct Entry: Decodable {
        let userAgent: String?
        let createdAt: String
        let current: Bool

        var loginDate: Date? {
            (try? Date(createdAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
                ?? (try? Date(createdAt, strategy: .iso8601))
        }
    }
}

struct DeletionStatus: Decodable {
    let status: String
    let canCancel: Bool
    let scheduledAt: Double?

    enum Phase: Equatable {
        case available, pending(Date), processing, completed, attention, unknown
    }

    var phase: Phase {
        switch status {
        case "none" where !canCancel && scheduledAt == nil: return .available
        case "pending" where canCancel:
            guard let scheduledAt, scheduledAt > 0 else { return .unknown }
            return .pending(Date(timeIntervalSince1970: scheduledAt / 1000))
        case "pending", "finalizing": return .processing
        case "completed": return .completed
        case "attention_required": return .attention
        default: return .unknown
        }
    }
}

struct ContactChallenge: Decodable { let id: String }
struct SecurityReceipt: Decodable { let ok: Bool }

// Short-lived access to a single resource. No refresh token, cookies or disk cache.
struct AccountSecurityService {
    let grant: SettingsGrant
    private let token: String
    private let session: URLSession
    private let userID: String

    init(grant: SettingsGrant, token: String, userID: String, session: URLSession) {
        self.grant = grant
        self.token = token
        self.userID = userID
        self.session = session
    }

    @MainActor
    static func authorize(_ grant: SettingsGrant, for userID: String) async throws -> Self {
        let auth = grant.client
        let pkce = YunleAuthService.makePKCEChallenge()
        let callback = try await OidcBrowserSession.authenticate(url: grant.authorizeURL(pkce), prefersEphemeralSession: true)
        let request = try auth.signInRequest(from: callback, expectedState: pkce.state, codeVerifier: pkce.codeVerifier)
        let token = try await auth.settingsToken(request, grant: grant, userID: userID)
        return Self(grant: grant, token: token, userID: userID, session: auth.session)
    }

    enum Action: String {
        case begin, verify, status, sessions, identities, grants
        case revokeGrant = "grants/revoke"
        case nonce = "identities/nonce"
        case link = "identities/link"
        case unlink = "identities/unlink"
        case revoke = "sessions/revoke-others"
        case setPassword = "password/set"
        case changePassword = "password/change"
        case options = "passkey/register-options"
        case register = "passkey/register-verify"
        case rename = "passkey/rename"
        case remove = "passkey/delete"
        case deletionStatus, requestDeletion, cancelDeletion

        var grant: SettingsGrant {
            switch self {
            case .begin, .verify: return .contacts
            case .deletionStatus, .requestDeletion, .cancelDeletion: return .deletion
            default: return .security
            }
        }

        var method: String {
            switch self {
            case .status, .sessions, .grants, .options, .deletionStatus, .identities: return "GET"
            case .cancelDeletion: return "DELETE"
            default: return "POST"
            }
        }
    }

    func call<T: Decodable>(_ action: Action, _ fields: [String: Any] = [:]) async throws -> T {
        guard action.grant == grant else { throw AccountError.invalidResponse }
        let url = grant == .deletion
            ? YunleAuthService.platformAPIOrigin.appendingPathComponent("v1/account/deletion")
            : YunleAuthService.authOrigin.appendingPathComponent("account/" + grant.rawValue + "/" + action.rawValue)
        var request = URLRequest(url: url)
        request.httpMethod = action.method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if grant != .deletion {
            request.setValue(YunleAuthService.authOrigin.absoluteString, forHTTPHeaderField: "Origin")
        }
        if action.method == "POST" {
            var body = fields
            if grant == .contacts { body["uid"] = userID }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccountError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw SecurityIssue(status: http.statusCode, code: (body?["code"] ?? body?["error"]) as? String)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func submit(_ action: Action, _ fields: [String: Any]) async throws {
        let receipt: SecurityReceipt = try await call(action, fields)
        guard receipt.ok else { throw AccountError.invalidResponse }
    }
}

struct PasskeyOptions: Decodable {
    struct User: Decodable { let id: String; let name: String }
    struct RelyingParty: Decodable { let id: String }
    struct Exclusion: Decodable { let id: String }
    let rp: RelyingParty
    let challenge: String
    let user: User
    let excludeCredentials: [Exclusion]?
}

@MainActor
final class NativeCredentialRequest: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorization, Error>?
    private var controller: ASAuthorizationController?
    private let window: UIWindow

    init(window: UIWindow) { self.window = window }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window }

    func enroll(_ options: PasskeyOptions) async throws -> [String: Any] {
        guard options.rp.id == YunleAuthService.authOrigin.host,
              let challenge = Data(webAuthn: options.challenge), let user = Data(webAuthn: options.user.id)
        else { throw AccountError.invalidResponse }
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: options.rp.id)
        let request = provider.createCredentialRegistrationRequest(challenge: challenge, name: options.user.name, userID: user)
        request.userVerificationPreference = .required
        if #available(iOS 17.4, *) {
            request.excludedCredentials = options.excludeCredentials?.compactMap { entry in
                Data(webAuthn: entry.id).map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
            }
        }
        let result = try await authorize(request)
        guard let credential = result.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration else {
            throw AccountError.invalidResponse
        }
        guard let attestation = credential.rawAttestationObject else { throw AccountError.invalidResponse }
        let id = credential.credentialID.webAuthn
        return ["id": id, "rawId": id, "type": "public-key", "clientExtensionResults": [:] as [String: String],
                "response": ["attestationObject": attestation.webAuthn, "clientDataJSON": credential.rawClientDataJSON.webAuthn]]
    }

    func appleIdentity(nonce: String) async throws -> String {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.nonce = nonce
        let result = try await authorize(request)
        guard let credential = result.credential as? ASAuthorizationAppleIDCredential,
              let data = credential.identityToken, let proof = String(data: data, encoding: .utf8) else {
            throw AccountError.invalidResponse
        }
        return proof
    }

    private func authorize(_ request: ASAuthorizationRequest) async throws -> ASAuthorization {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let controller = ASAuthorizationController(authorizationRequests: [request])
            self.controller = controller
            controller.delegate = self
            controller.presentationContextProvider = self
            controller.performRequests()
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        finish(.success(authorization))
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        finish(.failure(error))
    }

    private func finish(_ result: Result<ASAuthorization, Error>) {
        continuation?.resume(with: result)
        continuation = nil
        controller = nil
    }
}

private extension Data {
    init?(webAuthn: String) {
        let raw = webAuthn.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: raw + String(repeating: "=", count: (4 - raw.count % 4) % 4))
    }

    var webAuthn: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

struct IdentityStatus: Decodable {
    let enabled: [String]
    let linked: [String]
}

struct AppleChallenge: Decodable { let nonce: String }

// The website and native OAuth clients can roll out independently. Probe without
// cookies or credentials and never reuse this PKCE challenge for real authorization.
extension SettingsGrant {
    func registered(session: URLSession) async throws -> Bool {
        let url = try authorizeURL(YunleAuthService.makePKCEChallenge())
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccountError.invalidResponse }
        if http.statusCode == 400 { return false }
        guard (300..<400).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              let target = URL(string: location, relativeTo: url)?.absoluteURL,
              target.scheme == "https", target.host == YunleAuthService.authOrigin.host,
              target.path == "/login" else { throw AccountError.unavailable }
        return true
    }

    static func contactCenter(userID: String, phone: Bool) -> URL? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard !userID.isEmpty, userID.utf16.count <= 256,
              let uid = userID.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var components = URLComponents(url: YunleAuthService.authOrigin, resolvingAgainstBaseURL: false)
        components?.path = "/account/contacts"
        components?.percentEncodedFragment = "uid=" + uid + "&channel=" + (phone ? "phone" : "email")
        return components?.url
    }
}

// Registration is app-wide. Never cache user data or authorization results here.
@MainActor
final class SettingsAvailability: ObservableObject {
    static let shared = SettingsAvailability()

    @Published private(set) var contactsReady: Bool?
    @Published private(set) var securityReady: Bool?
    @Published private(set) var failed = false
    private var expiresAt = Date.distantPast
    private var inFlight: Task<Void, Never>?
    private let session: URLSession

    init(session: URLSession = YunleAuthService().session) {
        self.session = session
    }

    func load(force: Bool = false, now: Date = Date()) async {
        if let inFlight { return await inFlight.value }
        guard force || now >= expiresAt else { return }

        // Keep the probe alive across navigation and share it with returning views.
        let task = Task { [session] in
            defer { inFlight = nil }
            failed = false
            async let contacts = try? SettingsGrant.contacts.registered(session: session)
            async let security = try? SettingsGrant.security.registered(session: session)
            let result = await (contacts, security)
            if let ready = result.0 { contactsReady = ready }
            if let ready = result.1 { securityReady = ready }
            failed = result.0 == nil || result.1 == nil
            expiresAt = failed ? .distantPast : now.addingTimeInterval(300)
        }
        inFlight = task
        await task.value
    }
}
