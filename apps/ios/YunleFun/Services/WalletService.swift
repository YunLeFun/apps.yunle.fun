import Foundation

enum WalletEnvironment: Sendable {
    case production, sandbox
    static func forLaunch(arguments: [String] = ProcessInfo.processInfo.arguments,
                          receiptURL: URL? = Bundle.main.appStoreReceiptURL) -> Self {
        // TestFlight is a Release build, but its Apple transactions are Sandbox.
        // Keep the entire wallet in the isolated lane, including restore/retry.
        if receiptURL?.lastPathComponent == "sandboxReceipt" { return .sandbox }
        #if DEBUG
        if arguments.contains("--iap-sandbox") { return .sandbox }
        #endif
        return .production
    }
    func ownershipService(bundleID: String) -> String {
        bundleID + (self == .sandbox ? ".iap-sandbox-owners" : ".iap-owners")
    }
}

protocol WalletServing: Sendable {
    var environment: WalletEnvironment { get }
    func account(identity: AuthorizedAccount) async throws -> WalletSnapshot
    func transactions(skip: Int, limit: Int, identity: AuthorizedAccount) async throws -> CoinLedgerPage
    func verify(transactionID: String, identity: AuthorizedAccount) async throws -> IapVerificationReceipt
    func reconcile(identity: AuthorizedAccount) async throws -> WalletReconciliation
    func purchaseReadiness(identity: AuthorizedAccount) async throws
}
extension WalletServing { var environment: WalletEnvironment { .production } }
struct WalletService: WalletServing {
    let session: URLSession
    let apiOrigin: URL
    let environment: WalletEnvironment
    init(session: URLSession? = nil, apiOrigin: URL = YunleAuthService.platformAPIOrigin, environment: WalletEnvironment = .production) {
        self.apiOrigin = apiOrigin; self.environment = environment
        if let session { self.session = session }
        else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false; config.httpCookieAcceptPolicy = .never
            config.httpCookieStorage = nil; config.urlCredentialStorage = nil; config.urlCache = nil
            config.timeoutIntervalForRequest = 25; config.timeoutIntervalForResource = 45
            self.session = URLSession(configuration: config, delegate: WalletRedirectPolicy(), delegateQueue: nil)
        }
    }
    func account(identity: AuthorizedAccount) async throws -> WalletSnapshot {
        let value: WalletSnapshot = try await request("v1/account/me", method: "GET", identity: identity)
        try value.validate(); return value
    }
    func transactions(skip: Int, limit: Int, identity: AuthorizedAccount) async throws -> CoinLedgerPage {
        guard skip >= 0, skip <= 1_000_000, (1...100).contains(limit) else { throw WalletError.invalidInput }
        let page: CoinLedgerPage = try await request(
            "v1/billing/transactions",
            method: "GET",
            query: [URLQueryItem(name: "skip", value: String(skip)), URLQueryItem(name: "limit", value: String(limit))],
            identity: identity
        )
        guard page.items.count <= limit, Set(page.items.map(\.id)).count == page.items.count,
              page.nextSkip == nil || (page.items.count == limit && page.nextSkip == skip + limit) else { throw WalletError.invalidResponse }
        for item in page.items { try item.validate(owner: identity.userID) }
        return page
    }
    func verify(transactionID: String, identity: AuthorizedAccount) async throws -> IapVerificationReceipt {
        guard transactionID.range(of: #"^[0-9]{1,32}$"#, options: .regularExpression) != nil else { throw WalletError.invalidInput }
        let receipt: IapVerificationReceipt = try await request("v1/payments/apple/purchases/verify", method: "POST", fields: ["transactionId": transactionID], identity: identity)
        try receipt.validate(transactionID: transactionID); return receipt
    }
    func reconcile(identity: AuthorizedAccount) async throws -> WalletReconciliation {
        // Sandbox has only IAP transactions; StoreKit unfinished/restore owns
        // their verification. Never reconcile real WeChat orders in this lane.
        if environment == .sandbox { return WalletReconciliation(reconciled: 0, paid: 0, regranted: 0) }
        let result: WalletReconciliation = try await request("v1/payments/wechat/orders/reconcile", method: "POST", fields: [:], identity: identity)
        guard (0...20).contains(result.reconciled), result.paid >= 0, result.paid <= result.reconciled,
              result.regranted.map({ (0...20).contains($0) }) ?? true else { throw WalletError.invalidResponse }
        return result
    }
    func purchaseReadiness(identity: AuthorizedAccount) async throws {
        let capabilities: CapabilitiesReceipt = try await request("v1/payments/apple/capabilities", method: "GET", identity: identity)
        if environment == .sandbox {
            guard capabilities.ledgerEnvironment == "Sandbox" else { throw WalletError.invalidResponse }
        } else if let env = capabilities.ledgerEnvironment {
            guard env == "Production" else { throw WalletError.invalidResponse }
        }
    }
    private struct CapabilitiesReceipt: Decodable {
        let ledgerEnvironment: String?
    }
    private func request<Value: Decodable>(
        _ path: String,
        method: String,
        query: [URLQueryItem] = [],
        fields: [String: Any]? = nil,
        identity: AuthorizedAccount
    ) async throws -> Value {
        var components = URLComponents(url: apiOrigin.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw WalletError.invalidInput }
        var request = URLRequest(url: url)
        request.httpMethod = method; request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(identity.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let fields {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw WalletError.invalidResponse }
        if http.statusCode == 401 { throw WalletError.unauthorized }
        if http.statusCode == 403 { throw WalletError.forbidden }
        guard (200..<300).contains(http.statusCode) else { throw WalletError.unavailable }
        guard data.count <= 2 * 1024 * 1024, let value = try? JSONDecoder().decode(Value.self, from: data) else { throw WalletError.invalidResponse }
        return value
    }
}
private final class WalletRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
