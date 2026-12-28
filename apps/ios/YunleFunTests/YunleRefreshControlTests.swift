import SwiftUI
import UIKit
import XCTest
@testable import YunleFun

@MainActor
private final class MockPullRefreshHaptics: PullRefreshHapticPlaying {
    var prepareCount = 0
    var prepareCompletionCount = 0
    var detentCount = 0
    var completionCount = 0

    func prepare() { prepareCount += 1 }
    func prepareCompletion() { prepareCompletionCount += 1 }
    func playThresholdDetent() { detentCount += 1 }
    func playCompletion() { completionCount += 1 }
}

@MainActor
private final class CustomTestIndicatorView: UIView, PullRefreshIndicatorView {
    var preferredSize: CGSize { CGSize(width: 24, height: 24) }
    var receivedPhases: [PullRefreshPhase] = []

    func apply(phase: PullRefreshPhase) {
        receivedPhases.append(phase)
    }
}

@MainActor
final class YunleRefreshControlTests: XCTestCase {
    private let fastTiming = PullRefreshTiming(
        minimumDuration: 0.03,
        completionSettleDuration: 0.02,
        enforceAnimationsEnabled: false
    )

    func testMetricsRevealProgressAndHysteresis() {
        XCTAssertEqual(PullRefreshMetrics.normalizedProgress(for: 0), 0)
        XCTAssertEqual(PullRefreshMetrics.normalizedProgress(for: PullRefreshMetrics.revealStart), 0)
        XCTAssertEqual(PullRefreshMetrics.normalizedProgress(for: 43), 0.5, accuracy: 0.001)
        XCTAssertEqual(PullRefreshMetrics.normalizedProgress(for: PullRefreshMetrics.armThreshold), 1.0, accuracy: 0.001)
        XCTAssertEqual(PullRefreshMetrics.normalizedProgress(for: 200), PullRefreshMetrics.maxOverpullProgress, accuracy: 0.001)

        // Armed transition and hysteresis deadband
        XCTAssertFalse(PullRefreshMetrics.nextArmedState(wasArmed: false, pullDistance: 75, isDragging: true))
        XCTAssertTrue(PullRefreshMetrics.nextArmedState(wasArmed: false, pullDistance: 76, isDragging: true))
        XCTAssertTrue(PullRefreshMetrics.nextArmedState(wasArmed: true, pullDistance: 61, isDragging: true))
        XCTAssertTrue(PullRefreshMetrics.nextArmedState(wasArmed: true, pullDistance: 60, isDragging: true))
        XCTAssertFalse(PullRefreshMetrics.nextArmedState(wasArmed: true, pullDistance: 59, isDragging: true))

        // Ballistic bounces without an active drag must never arm
        XCTAssertFalse(PullRefreshMetrics.nextArmedState(wasArmed: false, pullDistance: 120, isDragging: false))
        XCTAssertFalse(PullRefreshMetrics.nextArmedState(wasArmed: true, pullDistance: 120, isDragging: false))
    }

    func testCoordinatorDetentHapticsRespectHysteresisAndBallisticBounce() {
        let haptics = MockPullRefreshHaptics()
        let coordinator = PullRefreshCoordinator(
            indicator: YunleRefreshLogoView(),
            haptics: haptics,
            timing: fastTiming,
            isVisibleWindow: { true }
        )

        coordinator.updatePullDistance(100, isDragging: false)
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(haptics.detentCount, 0)
        XCTAssertEqual(haptics.prepareCount, 0)

        coordinator.updatePullDistance(40, isDragging: true)
        if case .pulling(let progress, let armed) = coordinator.phase {
            XCTAssertGreaterThan(progress, 0)
            XCTAssertFalse(armed)
        } else {
            XCTFail("Expected pulling phase, got \(coordinator.phase)")
        }
        XCTAssertEqual(haptics.prepareCount, 1)
        XCTAssertEqual(haptics.detentCount, 0)

        coordinator.updatePullDistance(76, isDragging: true)
        XCTAssertEqual(coordinator.phase, .pulling(progress: 1.0, armed: true))
        XCTAssertEqual(haptics.detentCount, 1)

        // Jitter inside [60, 75] must not disarm or double-fire
        coordinator.updatePullDistance(65, isDragging: true)
        if case .pulling(_, let armed) = coordinator.phase { XCTAssertTrue(armed) }
        else { XCTFail("Expected armed pulling phase") }
        XCTAssertEqual(haptics.detentCount, 1)

        coordinator.updatePullDistance(78, isDragging: true)
        XCTAssertEqual(haptics.detentCount, 1)

        // Dropping below disarmThreshold disarms, so re-crossing fires again
        coordinator.updatePullDistance(59, isDragging: true)
        if case .pulling(_, let armed) = coordinator.phase { XCTAssertFalse(armed) }
        else { XCTFail("Expected disarmed pulling phase") }

        coordinator.updatePullDistance(80, isDragging: true)
        XCTAssertEqual(haptics.detentCount, 2)
    }

    func testPerformRefreshLifecycleAndCompletionHaptic() async {
        let haptics = MockPullRefreshHaptics()
        let coordinator = PullRefreshCoordinator(
            indicator: YunleRefreshLogoView(),
            haptics: haptics,
            timing: fastTiming,
            isVisibleWindow: { true }
        )

        let started = Date()
        var phaseDuringAction: PullRefreshPhase?

        await coordinator.performRefresh {
            phaseDuringAction = coordinator.phase
        }

        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(phaseDuringAction, .refreshing)
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(haptics.prepareCompletionCount, 1)
        XCTAssertEqual(haptics.completionCount, 1)
        XCTAssertGreaterThanOrEqual(elapsed, 0.04)
    }

    func testStartUserRefreshSurvivesOuterSwiftUICancellationUntilCancelAndDetach() async {
        let haptics = MockPullRefreshHaptics()
        let coordinator = PullRefreshCoordinator(
            indicator: YunleRefreshLogoView(),
            haptics: haptics,
            timing: fastTiming,
            isVisibleWindow: { true }
        )
        let entered = expectation(description: "User refresh started")
        let gate = expectation(description: "Release user refresh")

        let outer = Task { @MainActor in
            await coordinator.startUserRefresh {
                entered.fulfill()
                try? await Task.sleep(nanoseconds: 80_000_000)
                gate.fulfill()
            }
        }
        await fulfillment(of: [entered], timeout: 2)
        outer.cancel()
        await fulfillment(of: [gate], timeout: 2)
        await outer.value

        XCTAssertEqual(haptics.prepareCompletionCount, 1)
        XCTAssertEqual(haptics.completionCount, 1, "Outer SwiftUI refresh task cancellation must not drop completion haptic")
        XCTAssertEqual(coordinator.phase, .idle)

        // Dismantling the view must cancel an in-flight user refresh without haptic.
        let enteredSecond = expectation(description: "Second refresh started")
        let second = Task { @MainActor in
            await coordinator.startUserRefresh {
                enteredSecond.fulfill()
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch {}
            }
        }
        await fulfillment(of: [enteredSecond], timeout: 2)
        coordinator.cancelAndDetach()
        await second.value
        XCTAssertEqual(haptics.completionCount, 1, "cancelAndDetach must suppress completion haptic")
    }

    func testCancelledRefreshSkipsCompletionHaptic() async {
        let haptics = MockPullRefreshHaptics()
        let coordinator = PullRefreshCoordinator(
            indicator: YunleRefreshLogoView(),
            haptics: haptics,
            timing: fastTiming,
            isVisibleWindow: { true }
        )
        let entered = expectation(description: "Refresh action started")

        let task = Task { @MainActor in
            await coordinator.performRefresh {
                entered.fulfill()
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch {}
            }
        }

        await fulfillment(of: [entered], timeout: 2)
        task.cancel()
        await task.value

        XCTAssertEqual(haptics.completionCount, 0)
        XCTAssertEqual(coordinator.phase, .idle)
    }

    func testDetachedOrOffWindowRefreshSkipsCompletionHaptic() async {
        let haptics = MockPullRefreshHaptics()
        let coordinator = PullRefreshCoordinator(
            indicator: YunleRefreshLogoView(),
            haptics: haptics,
            timing: fastTiming
        )

        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        let control = UIRefreshControl()
        scrollView.refreshControl = control

        coordinator.attach(to: scrollView, refreshControl: control)
        await coordinator.performRefresh {}
        XCTAssertEqual(haptics.completionCount, 0, "Off-window control must not trigger completion haptic")

        coordinator.detach()
        await coordinator.performRefresh {}
        XCTAssertEqual(haptics.completionCount, 0, "Detached coordinator must not trigger completion haptic")
    }

    func testReentrantRefreshIsIgnored() async {
        let haptics = MockPullRefreshHaptics()
        let coordinator = PullRefreshCoordinator(
            indicator: YunleRefreshLogoView(),
            haptics: haptics,
            timing: fastTiming,
            isVisibleWindow: { true }
        )
        let entered = expectation(description: "First refresh entered")
        var secondExecuted = false
        var continuation: CheckedContinuation<Void, Never>?

        let first = Task { @MainActor in
            await coordinator.performRefresh {
                entered.fulfill()
                await withCheckedContinuation { cont in
                    continuation = cont
                }
            }
        }

        await fulfillment(of: [entered], timeout: 2)
        await coordinator.performRefresh {
            secondExecuted = true
        }
        continuation?.resume()
        await first.value

        XCTAssertFalse(secondExecuted)
        XCTAssertEqual(haptics.completionCount, 1)
        XCTAssertEqual(coordinator.phase, .idle)
    }

    func testHostedSwiftUIListInstallsBrandLogoHidesSpinnerAndExecutesAction() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKey = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let refreshed = expectation(description: "Hosted SwiftUI .yunleRefreshable closure executed")

        let host = UIHostingController(rootView:
            NavigationStack {
                List(1...10, id: \.self) { index in
                    Text("Row \(index)")
                }
                .navigationTitle("Test")
                .yunleRefreshable {
                    refreshed.fulfill()
                }
            }
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKey?.makeKeyAndVisible()
        }

        let (control, logo) = try await waitForRefreshControl(in: host.view, as: YunleRefreshLogoView.self)
        XCTAssertEqual(control.tintColor, .clear)
        XCTAssertTrue(logo.isDescendant(of: control))
        for subview in control.subviews where subview !== logo {
            XCTAssertTrue(subview.isHidden, "Expected stock UIRefreshControl subview \(subview) to be hidden")
            XCTAssertEqual(subview.alpha, 0, accuracy: 0.001)
        }

        control.sendActions(for: .valueChanged)
        await fulfillment(of: [refreshed], timeout: 3)

        // Ensure UIKit doesn't reveal stock spinner after valueChanged fires
        for subview in control.subviews where subview !== logo {
            XCTAssertTrue(subview.isHidden, "Stock spinner remained hidden after refresh triggered")
            XCTAssertEqual(subview.alpha, 0, accuracy: 0.001)
        }
    }

    func testBrandLogoRemainsCenteredInVisiblePullGapInWindow() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKey = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)

        let host = UIHostingController(rootView:
            NavigationStack {
                List(1...10, id: \.self) { index in
                    Text("Row \(index)")
                }
                .navigationTitle("Gap Test")
                .yunleRefreshable {}
            }
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKey?.makeKeyAndVisible()
        }

        let (control, logo) = try await waitForRefreshControl(in: host.view, as: YunleRefreshLogoView.self)
        let scrollView = try XCTUnwrap(findScrollView(hosting: control, in: host.view))
        scrollView.layoutIfNeeded()

        let pullDistance: CGFloat = 44
        let topInset = scrollView.adjustedContentInset.top
        XCTAssertGreaterThan(topInset, 0, "NavigationStack List should have a non-zero top inset")

        scrollView.contentOffset = CGPoint(x: 0, y: -topInset - pullDistance)
        scrollView.layoutIfNeeded()
        // Allow one turn in case UIKit schedules layout inside the same runloop
        await Task.yield()
        scrollView.layoutIfNeeded()

        let gapTopInWindow = scrollView.convert(CGPoint(x: scrollView.bounds.midX, y: scrollView.contentOffset.y + topInset), to: window).y
        let gapBottomInWindow = scrollView.convert(CGPoint(x: scrollView.bounds.midX, y: 0), to: window).y
        let expectedMidY = (gapTopInWindow + gapBottomInWindow) * 0.5
        let logoFrameInWindow = logo.convert(logo.bounds, to: window)

        XCTAssertGreaterThan(gapBottomInWindow - gapTopInWindow, pullDistance - 1)
        XCTAssertGreaterThanOrEqual(logoFrameInWindow.midY, gapTopInWindow)
        XCTAssertLessThanOrEqual(logoFrameInWindow.midY, gapBottomInWindow)
        XCTAssertEqual(logoFrameInWindow.midY, expectedMidY, accuracy: 3.0)
    }

    func testGenericPullRefreshableWorksWithCustomIndicator() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKey = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let refreshed = expectation(description: "Custom indicator refresh executed")
        let indicator = CustomTestIndicatorView()

        let host = UIHostingController(rootView:
            NavigationStack {
                List(1...5, id: \.self) { index in
                    Text("Item \(index)")
                }
                .navigationTitle("Custom")
                .pullRefreshable(indicator: { indicator }, timing: fastTiming) {
                    refreshed.fulfill()
                }
            }
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKey?.makeKeyAndVisible()
        }

        let (control, installed) = try await waitForRefreshControl(in: host.view, as: CustomTestIndicatorView.self)
        XCTAssertTrue(installed === indicator)

        control.sendActions(for: .valueChanged)
        await fulfillment(of: [refreshed], timeout: 3)
        XCTAssertTrue(indicator.receivedPhases.contains(.refreshing))
    }

    func testHomeViewRefreshReachesCompletingPhaseWithAnimationsEnabled() async throws {
        struct DelayedCatalog: CatalogServing {
            func applications() async throws -> [CloudApplication] {
                try await Task.sleep(nanoseconds: 120_000_000)
                return [
                    CloudApplication(id: "app-1", name: "云空调", websiteUrl: "https://ac.yunyoujun.cn", emoji: "❄️"),
                    CloudApplication(id: "app-2", name: "万物生成", websiteUrl: "https://gen.yunle.fun", emoji: "✨"),
                ]
            }
        }
        struct NoopHomeSync: HomeSyncServing {
            func load(identity: AuthorizedAccount) async throws -> RemoteHomeScreen {
                try await Task.sleep(nanoseconds: 200_000_000)
                return RemoteHomeScreen(revision: String(repeating: "a", count: 64),
                                        configuration: HomeConfiguration(installedApps: [.init(appId: "app-1")]))
            }
            func save(_ write: HomeScreenWrite, identity: AuthorizedAccount) async throws -> RemoteHomeScreen {
                RemoteHomeScreen(revision: String(repeating: "b", count: 64), configuration: write.configuration)
            }
        }

        let wasAnimated = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(wasAnimated) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let authHost = UUID().uuidString.lowercased() + ".home-refresh-diag.test"
        let auth = AuthHTTPFixture(replies: [(200, #"{"sub":"diag-user","status":"ACTIVE"}"#)])
        AuthHTTPProtocol.register(authHost, fixture: auth)
        defer { AuthHTTPProtocol.unregister(authHost) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthHTTPProtocol.self]
        var state = AccountVaultState()
        state.activeID = "diag-user"
        state.accounts = [SavedAccount(
            user: AccountUser(id: "diag-user"),
            credential: AccountCredential(accessToken: "diag-only", refreshToken: "not-used", expiresAt: Date().addingTimeInterval(3600))
        )]
        let authURL = URL(string: "https://\(authHost)")!
        let accounts = AccountStore(session: AccountSession(
            api: YunleAuthService(session: URLSession(configuration: config), authOrigin: authURL, apiOrigin: authURL),
            vault: BillingMemoryVault(data: try JSONEncoder().encode(state))
        ))
        await accounts.restore()

        let catalog = CatalogStore(service: DelayedCatalog(), cacheURL: dir.appendingPathComponent("catalog.json"))
        let library = HomeLibrary(directory: dir.appendingPathComponent("home"), accountID: "diag-user")
        library.setAutoSyncEnabled(false)
        library.add(CloudApplication(id: "app-1", name: "云空调", websiteUrl: "https://ac.yunyoujun.cn", emoji: "❄️"))
        let runtime = NativeWebRuntime()
        let sync = HomeSyncCoordinator(accounts: accounts, library: library, service: NoopHomeSync(), monitorNetwork: false)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKey = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let host = UIHostingController(rootView:
            NavigationStack {
                HomeView {}
            }
            .environmentObject(catalog)
            .environmentObject(library)
            .environmentObject(runtime)
            .environmentObject(accounts)
            .environmentObject(sync)
            .environmentObject(WalletStore(accounts: accounts, service: AssistantWalletFixture(member: false)))
            .environmentObject(AssistantRolloutStore())
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            sync.identityChanged()
            window.isHidden = true
            window.rootViewController = nil
            previousKey?.makeKeyAndVisible()
        }

        let (control, logo) = try await waitForRefreshControl(in: host.view, as: YunleRefreshLogoView.self)
        var observed: [PullRefreshPhase] = [logo.currentPhase]
        var windowNilSeen = false
        control.sendActions(for: .valueChanged)
        let deadline = Date().addingTimeInterval(1.4)
        while Date() < deadline {
            if control.window == nil { windowNilSeen = true }
            let current = logo.currentPhase
            if observed.last != current { observed.append(current) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(windowNilSeen, "Refresh control detached from window during Home refresh")
        XCTAssertTrue(observed.contains(.refreshing), "Observed phases: \(observed)")
        XCTAssertTrue(observed.contains(.completing), "HomeView refresh skipped .completing! Observed phases: \(observed)")
    }

    func testLogoSnapshotsLightAndDark() throws {
        let stages: [(String, PullRefreshPhase)] = [
            ("pull 50%", .pulling(progress: 0.5, armed: false)),
            ("armed 100%", .pulling(progress: 1.0, armed: true)),
            ("refreshing", .refreshing),
            ("completing", .completing),
        ]

        let wasAnimated = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(wasAnimated) }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKey = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 120, height: 120)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKey?.makeKeyAndVisible()
        }

        let cellWidth: CGFloat = 110
        let cellHeight: CGFloat = 86
        let sheetSize = CGSize(width: cellWidth * CGFloat(stages.count), height: cellHeight * 2)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 3.0
        let renderer = UIGraphicsImageRenderer(size: sheetSize, format: format)

        let preview = renderer.image { context in
            let cg = context.cgContext
            for (row, style) in [(0, UIUserInterfaceStyle.light), (1, UIUserInterfaceStyle.dark)] {
                let isDark = style == .dark
                window.overrideUserInterfaceStyle = style
                root.overrideUserInterfaceStyle = style
                let bg: UIColor = isDark ? .black : .white
                let textColor: UIColor = isDark ? .lightGray : .darkGray
                let rowRect = CGRect(x: 0, y: CGFloat(row) * cellHeight, width: sheetSize.width, height: cellHeight)
                bg.setFill()
                cg.fill(rowRect)

                for (col, stage) in stages.enumerated() {
                    let originX = CGFloat(col) * cellWidth
                    let originY = CGFloat(row) * cellHeight

                    let logo = YunleRefreshLogoView(reduceMotionOverride: false)
                    logo.frame = CGRect(origin: CGPoint(x: 20, y: 20), size: YunleRefreshLogoView.defaultSize)
                    logo.tintColor = .systemBlue
                    root.view.addSubview(logo)
                    logo.layoutIfNeeded()
                    logo.apply(phase: stage.1)

                    let logoImage = UIGraphicsImageRenderer(size: logo.bounds.size, format: format).image { ctx in
                        logo.layer.render(in: ctx.cgContext)
                    }
                    logo.removeFromSuperview()
                    XCTAssertTrue(Self.hasVisiblePixels(logoImage), "Logo snapshot for \(stage.0) (\(isDark ? "dark" : "light")) was empty")

                    let drawSize = CGSize(width: logo.bounds.width * 1.6, height: logo.bounds.height * 1.6)
                    let drawRect = CGRect(
                        x: originX + (cellWidth - drawSize.width) / 2,
                        y: originY + 14 + (38 - drawSize.height) / 2,
                        width: drawSize.width,
                        height: drawSize.height
                    )
                    logoImage.draw(in: drawRect)

                    let label = "\(isDark ? "Dark" : "Light") · \(stage.0)" as NSString
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 10, weight: .medium),
                        .foregroundColor: textColor,
                    ]
                    let labelSize = label.size(withAttributes: attrs)
                    label.draw(
                        at: CGPoint(x: originX + (cellWidth - labelSize.width) / 2, y: originY + 60),
                        withAttributes: attrs
                    )
                }
            }
        }

        let attachment = XCTAttachment(image: preview)
        attachment.name = "yunle-refresh-preview"
        attachment.lifetime = .keepAlways
        add(attachment)

        if let data = preview.pngData() {
            let url = URL(fileURLWithPath: "/Users/yunyou/.gemini/antigravity/brain/2c7cd8d8-4b61-48d7-aa1d-b82f4206137c/scratch/yunle-refresh-preview.png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    }

    private func waitForRefreshControl<T: UIView>(in root: UIView, as type: T.Type) async throws -> (UIRefreshControl, T) {
        func findRefreshControl(in view: UIView) -> UIRefreshControl? {
            if let refresh = (view as? UIScrollView)?.refreshControl { return refresh }
            return view.subviews.lazy.compactMap { findRefreshControl(in: $0) }.first
        }

        let deadline = Date().addingTimeInterval(3)
        repeat {
            root.layoutIfNeeded()
            if let control = findRefreshControl(in: root),
               let indicator = control.subviews.compactMap({ $0 as? T }).first {
                return (control, indicator)
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        } while Date() < deadline

        throw NSError(domain: "YunleRefreshControlTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Timed out waiting for UIRefreshControl containing \(type)"
        ])
    }

    private func findScrollView(hosting control: UIRefreshControl, in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.refreshControl === control { return scroll }
        return view.subviews.lazy.compactMap { self.findScrollView(hosting: control, in: $0) }.first
    }

    private static func hasVisiblePixels(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0 else { return false }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var idx = 3
        while idx < pixels.count {
            if pixels[idx] > 16 { return true }
            idx += 4
        }
        return false
    }
}
