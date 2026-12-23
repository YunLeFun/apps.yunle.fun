import SwiftUI
import XCTest
@testable import YunleFun

@MainActor
final class WalletVisualFixtureTests: XCTestCase {
    private enum Screen: String { case wallet, membership, ledger, recharge }
    func testLedgerLoadsOnlyTransactions() async throws { try await render(.ledger) }
    func testRechargeLoadsOnlyProducts() async throws { try await render(.recharge) }
    func testWalletUsesNativeRowsInLightMode() async throws { try await render(.wallet) }
    func testMembershipAtAccessibilitySizeInDarkMode() async throws { try await render(.membership) }
    private func render(_ screen: Screen) async throws {
        let membership = screen == .membership
        let host = UUID().uuidString.lowercased() + ".wallet.test"
        let auth = AuthHTTPFixture(replies: [(200, #"{"sub":"alice","name":"样例账号","status":"ACTIVE"}"#)])
        AuthHTTPProtocol.register(host, fixture: auth); defer { AuthHTTPProtocol.unregister(host) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [AuthHTTPProtocol.self]
        var state = AccountVaultState()
        state.activeID = "alice"
        state.accounts = [SavedAccount(user: AccountUser(id: "alice"), credential: AccountCredential(accessToken: "visual-only", refreshToken: "not-used", expiresAt: Date().addingTimeInterval(3600)))]
        let authURL = URL(string: "https://\(host)")!
        let accounts = AccountStore(session: AccountSession(api: YunleAuthService(session: URLSession(configuration: config),
            authOrigin: authURL, apiOrigin: authURL), vault: BillingMemoryVault(data: try JSONEncoder().encode(state))))
        await accounts.restore()
        let log = BillingLog(), service = BillingServiceFixture(log: log, verifyFailure: false, accountGate: nil, verifyGate: nil)
        let wallet = WalletStore(accounts: accounts, service: service)
        let commerce = BillingCommerceFixture(log: log, gate: nil, outcome: .cancelled, unfinished: [])
        let purchases = PurchaseCoordinator(accounts: accounts, wallet: wallet, service: service, commerce: commerce,
            journal: PurchaseOwnershipJournal(vault: BillingMemoryVault()))
        if screen == .recharge { await wallet.refreshAccount() }
        let content = NavigationStack {
            switch screen {
            case .membership: MembershipView()
            case .wallet: WalletView()
            case .ledger: WalletLedgerView()
            case .recharge: WalletRechargeView()
            }
        }
        .environmentObject(accounts).environmentObject(wallet).environmentObject(purchases)
        .environment(\.dynamicTypeSize, membership ? .accessibility3 : .large)
        .preferredColorScheme(membership ? .dark : .light)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene); window.frame = scene.coordinateSpace.bounds
        let controller = UIHostingController(rootView: content)
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let operations = await log.values
            let ready: Bool
            switch screen {
            case .wallet: ready = wallet.snapshot != nil
            case .membership: ready = wallet.snapshot != nil && operations.contains("products")
            case .ledger: ready = operations.contains("transactions")
            case .recharge: ready = operations.contains("products")
            }
            if ready { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        controller.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image)
        attachment.name = membership ? "membership-fixture-dark-accessibility" : "\(screen.rawValue)-fixture-light"
        attachment.lifetime = .keepAlways; add(attachment)
        let operations = await log.values
        XCTAssertEqual(operations.contains("transactions"), screen == .ledger)
        XCTAssertEqual(operations.contains("products"), screen == .recharge || membership)
        if screen == .wallet { XCTAssertEqual(wallet.snapshot?.coin, 125) }
        XCTAssertFalse(operations.contains("purchase")); XCTAssertFalse(operations.contains("verify.begin"))
    }
}
