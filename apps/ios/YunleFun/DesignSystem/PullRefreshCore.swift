import SwiftUI
import UIKit

enum PullRefreshPhase: Equatable {
    case idle
    case pulling(progress: CGFloat, armed: Bool)
    case refreshing
    case completing
}

struct PullRefreshTiming: Equatable {
    var minimumDuration: TimeInterval
    var completionSettleDuration: TimeInterval
    var enforceAnimationsEnabled: Bool

    static let production = PullRefreshTiming(
        minimumDuration: 0.46,
        completionSettleDuration: 0.17,
        enforceAnimationsEnabled: true
    )
}

enum PullRefreshMetrics {
    static let revealStart: CGFloat = 10
    static let armThreshold: CGFloat = 76
    static let disarmThreshold: CGFloat = 60
    static let maxOverpullProgress: CGFloat = 1.35

    static func normalizedProgress(for pullDistance: CGFloat) -> CGFloat {
        guard pullDistance > revealStart else { return 0 }
        let span = max(armThreshold - revealStart, 1)
        return min(max((pullDistance - revealStart) / span, 0), maxOverpullProgress)
    }

    static func nextArmedState(wasArmed: Bool, pullDistance: CGFloat, isDragging: Bool) -> Bool {
        guard isDragging else { return false }
        return wasArmed ? pullDistance >= disarmThreshold : pullDistance >= armThreshold
    }
}

/// Brand-agnostic contract for custom views rendered inside a native
/// `UIRefreshControl` managed by `PullRefreshCoordinator`.
@MainActor
protocol PullRefreshIndicatorView: UIView {
    var preferredSize: CGSize { get }
    func apply(phase: PullRefreshPhase)
}

/// Drives any `PullRefreshIndicatorView` on top of SwiftUI's native
/// `UIRefreshControl` without replacing `UIScrollView.delegate`.
/// Designed with no app-specific brand dependencies so it can be lifted
/// directly into `YunleSupportUI`.
@MainActor
final class PullRefreshCoordinator: NSObject, ObservableObject {
    private static let claimedControls = NSHashTable<UIRefreshControl>.weakObjects()

    private let haptics: PullRefreshHapticPlaying
    private let timing: PullRefreshTiming
    private let isVisibleWindowOverride: (() -> Bool)?

    let indicatorView: PullRefreshIndicatorView

    private(set) var phase: PullRefreshPhase = .idle
    private(set) weak var attachedScrollView: UIScrollView?
    private(set) weak var attachedRefreshControl: UIRefreshControl?

    private var contentOffsetObservation: NSKeyValueObservation?
    private var refreshBoundsObservation: NSKeyValueObservation?
    private var isExecutingRefresh = false
    private var userRefreshTask: Task<Void, Never>?
    private var isArmed = false
    private var didPullInCurrentGesture = false
    private var pendingRetryWorkItem: DispatchWorkItem?
    private var retryAttempts = 0

    init(
        indicator: PullRefreshIndicatorView,
        haptics: PullRefreshHapticPlaying? = nil,
        timing: PullRefreshTiming = .production,
        isVisibleWindow: (() -> Bool)? = nil
    ) {
        self.indicatorView = indicator
        self.haptics = haptics ?? PullRefreshHaptics()
        self.timing = timing
        self.isVisibleWindowOverride = isVisibleWindow
        super.init()
    }

    deinit {
        userRefreshTask?.cancel()
        pendingRetryWorkItem?.cancel()
        contentOffsetObservation?.invalidate()
        refreshBoundsObservation?.invalidate()
    }

    private var isAttachedToVisibleWindow: Bool {
        if let isVisibleWindowOverride { return isVisibleWindowOverride() }
        guard let control = attachedRefreshControl, let scrollView = attachedScrollView else { return false }
        return control.window != nil && scrollView.window != nil
    }

    func attachIfNeeded(from anchorView: UIView) {
        if let scrollView = attachedScrollView,
           let control = attachedRefreshControl,
           scrollView.window != nil,
           scrollView.refreshControl === control {
            hideSystemSpinner(in: control)
            positionIndicatorView()
            return
        }

        if attachedScrollView != nil || attachedRefreshControl != nil {
            detach()
        }

        guard let target = findRefreshableScrollView(from: anchorView),
              let refreshControl = target.refreshControl else {
            scheduleAttachRetry(from: anchorView)
            return
        }

        retryAttempts = 0
        pendingRetryWorkItem?.cancel()
        pendingRetryWorkItem = nil
        attach(to: target, refreshControl: refreshControl)
    }

    func attach(to scrollView: UIScrollView, refreshControl: UIRefreshControl) {
        detach()
        attachedScrollView = scrollView
        attachedRefreshControl = refreshControl
        Self.claimedControls.add(refreshControl)

        refreshControl.tintColor = .clear
        refreshControl.attributedTitle = nil
        if indicatorView.superview !== refreshControl {
            indicatorView.removeFromSuperview()
            indicatorView.frame = CGRect(origin: .zero, size: indicatorView.preferredSize)
            refreshControl.addSubview(indicatorView)
        }
        refreshControl.bringSubviewToFront(indicatorView)
        hideSystemSpinner(in: refreshControl)

        refreshControl.addTarget(self, action: #selector(handleRefreshControlValueChanged), for: .valueChanged)
        scrollView.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))

        contentOffsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleScrollOffsetChanged()
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.handleScrollOffsetChanged()
                }
            }
        }
        refreshBoundsObservation = refreshControl.observe(\.bounds, options: [.new]) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleRefreshBoundsChanged()
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.handleRefreshBoundsChanged()
                }
            }
        }

        positionIndicatorView()
        if refreshControl.isRefreshing {
            setPhase(.refreshing)
        } else {
            setPhase(.idle)
        }
    }

    func cancelAndDetach() {
        userRefreshTask?.cancel()
        userRefreshTask = nil
        detach()
    }

    func detach() {
        pendingRetryWorkItem?.cancel()
        pendingRetryWorkItem = nil
        contentOffsetObservation?.invalidate()
        contentOffsetObservation = nil
        refreshBoundsObservation?.invalidate()
        refreshBoundsObservation = nil

        if let scrollView = attachedScrollView {
            scrollView.panGestureRecognizer.removeTarget(self, action: #selector(handlePan(_:)))
        }
        if let control = attachedRefreshControl {
            control.removeTarget(self, action: #selector(handleRefreshControlValueChanged), for: .valueChanged)
            Self.claimedControls.remove(control)
        }
        indicatorView.removeFromSuperview()
        attachedScrollView = nil
        attachedRefreshControl = nil
        isArmed = false
        didPullInCurrentGesture = false
        if !isExecutingRefresh {
            setPhase(.idle)
        }
    }

    /// Processes a pull distance sample. Exposed internally so unit tests can
    /// verify hysteresis, detent haptics, and ballistic bounce rejection.
    func updatePullDistance(_ pullDistance: CGFloat, isDragging: Bool) {
        guard !isExecutingRefresh, phase != .completing else { return }

        if isDragging && pullDistance > 0 {
            if !didPullInCurrentGesture {
                didPullInCurrentGesture = true
                haptics.prepare()
            }
        }

        guard isDragging || didPullInCurrentGesture else {
            if phase != .idle {
                isArmed = false
                setPhase(.idle)
            }
            return
        }

        let progress = PullRefreshMetrics.normalizedProgress(for: pullDistance)
        if progress <= 0 {
            isArmed = false
            setPhase(.idle)
            if !isDragging { didPullInCurrentGesture = false }
            return
        }

        let nextArmed = isDragging
            ? PullRefreshMetrics.nextArmedState(wasArmed: isArmed, pullDistance: pullDistance, isDragging: true)
            : isArmed

        let crossedToArmed = nextArmed && !isArmed
        isArmed = nextArmed
        setPhase(.pulling(progress: progress, armed: nextArmed))

        if crossedToArmed {
            haptics.playThresholdDetent()
        }
    }

    /// Entry point for SwiftUI's `.refreshable`. Runs inside a coordinator-owned
    /// task so state updates that make SwiftUI replace/cancel its refresh task
    /// mid-flight cannot drop the completion animation or micro-vibration.
    /// Leaving the view calls `cancelAndDetach()`.
    func startUserRefresh(_ action: @escaping @MainActor () async -> Void) async {
        if let existing = userRefreshTask {
            await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performRefresh(action)
            self.userRefreshTask = nil
        }
        userRefreshTask = task
        await task.value
    }

    func performRefresh(_ action: @MainActor () async -> Void) async {
        guard !isExecutingRefresh else { return }
        isExecutingRefresh = true
        isArmed = false
        didPullInCurrentGesture = false
        haptics.prepare()
        setPhase(.refreshing)
        if let control = attachedRefreshControl {
            hideSystemSpinner(in: control)
            positionIndicatorView()
        }

        let start = Date()
        defer {
            isExecutingRefresh = false
            isArmed = false
            didPullInCurrentGesture = false
            setPhase(.idle)
        }

        await action()
        guard !Task.isCancelled else { return }

        let shouldAnimate = !timing.enforceAnimationsEnabled || UIView.areAnimationsEnabled
        guard shouldAnimate else { return }

        // Re-warm Taptic Engine right as the request finishes so slow network
        // calls still deliver a crisp completion micro-vibration.
        haptics.prepareCompletion()

        let elapsed = Date().timeIntervalSince(start)
        let remaining = timing.minimumDuration - elapsed
        if remaining > 0 {
            do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
            catch { return }
            guard !Task.isCancelled else { return }
        } else {
            await Task.yield()
            guard !Task.isCancelled else { return }
        }

        setPhase(.completing)
        if isAttachedToVisibleWindow {
            haptics.playCompletion()
        }

        if timing.completionSettleDuration > 0 {
            do { try await Task.sleep(nanoseconds: UInt64(timing.completionSettleDuration * 1_000_000_000)) }
            catch { return }
        }
    }

    @objc private func handleRefreshControlValueChanged() {
        guard let control = attachedRefreshControl else { return }
        isArmed = false
        didPullInCurrentGesture = false
        hideSystemSpinner(in: control)
        positionIndicatorView()
        haptics.prepare()
        if phase != .completing {
            setPhase(.refreshing)
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let control = attachedRefreshControl else { return }
        switch gesture.state {
        case .began:
            if !isExecutingRefresh && !control.isRefreshing {
                didPullInCurrentGesture = false
                isArmed = false
                haptics.prepare()
            }
        case .ended:
            let shouldTrigger = isArmed && !isExecutingRefresh && !control.isRefreshing && phase != .completing
            isArmed = false
            if shouldTrigger {
                didPullInCurrentGesture = false
                setPhase(.refreshing)
                hideSystemSpinner(in: control)
                positionIndicatorView()
                control.beginRefreshing()
                control.sendActions(for: .valueChanged)
            }
        case .cancelled, .failed:
            isArmed = false
            didPullInCurrentGesture = false
            if !isExecutingRefresh && !control.isRefreshing {
                setPhase(.idle)
            }
        default:
            break
        }
    }

    private func handleScrollOffsetChanged() {
        guard let scrollView = attachedScrollView, let control = attachedRefreshControl else { return }
        hideSystemSpinner(in: control)
        positionIndicatorView()

        if isExecutingRefresh || control.isRefreshing {
            if phase != .refreshing && phase != .completing {
                setPhase(.refreshing)
            }
            return
        }

        let pullDistance = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
        updatePullDistance(pullDistance, isDragging: scrollView.isDragging)
        positionIndicatorView()
    }

    private func handleRefreshBoundsChanged() {
        guard let control = attachedRefreshControl else { return }
        hideSystemSpinner(in: control)
        positionIndicatorView()
    }

    private func setPhase(_ newPhase: PullRefreshPhase) {
        phase = newPhase
        indicatorView.apply(phase: newPhase)
    }

    private func hideSystemSpinner(in refreshControl: UIRefreshControl) {
        if refreshControl.tintColor != .clear {
            refreshControl.tintColor = .clear
        }
        if refreshControl.attributedTitle != nil {
            refreshControl.attributedTitle = nil
        }
        for subview in refreshControl.subviews where subview !== indicatorView {
            if subview.alpha != 0 { subview.alpha = 0 }
            if !subview.isHidden { subview.isHidden = true }
        }
        refreshControl.bringSubviewToFront(indicatorView)
    }

    private func positionIndicatorView() {
        guard let control = attachedRefreshControl, let scrollView = attachedScrollView else { return }
        let size = indicatorView.preferredSize
        indicatorView.bounds = CGRect(origin: .zero, size: size)

        let centerX = control.bounds.width > 0 ? control.bounds.midX : scrollView.bounds.midX
        switch phase {
        case .refreshing, .completing:
            indicatorView.center = CGPoint(x: centerX, y: control.bounds.midY)
        case .idle, .pulling:
            let visibleTopInScroll = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            let gapMidYInScroll = min(visibleTopInScroll, 0) * 0.5
            let converted = control.convert(CGPoint(x: scrollView.bounds.midX, y: gapMidYInScroll), from: scrollView)
            let resolvedX = control.bounds.width > 0 ? control.bounds.midX : converted.x
            indicatorView.center = CGPoint(x: resolvedX, y: converted.y)
        }
    }

    private func scheduleAttachRetry(from anchorView: UIView) {
        guard retryAttempts < 6, anchorView.window != nil else { return }
        retryAttempts += 1
        pendingRetryWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self, weak anchorView] in
            guard let self, let anchorView else { return }
            self.attachIfNeeded(from: anchorView)
        }
        pendingRetryWorkItem = item
        DispatchQueue.main.async(execute: item)
    }

    private func findRefreshableScrollView(from anchorView: UIView) -> UIScrollView? {
        var root: UIView = anchorView
        var current: UIView? = anchorView
        while let view = current {
            root = view
            if let responder = view.next as? UIViewController, responder.view === view {
                break
            }
            current = view.superview
        }

        // Prefer a refreshable scroll view in the closest enclosing subtree
        // without crossing outside the owning view controller.
        var searchNode: UIView? = anchorView
        while let node = searchNode {
            if let scroll = firstUnclaimedRefreshableScrollView(in: node) {
                return scroll
            }
            if node === root { break }
            searchNode = node.superview
        }
        return nil
    }

    private func firstUnclaimedRefreshableScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView,
           let control = scroll.refreshControl,
           !Self.claimedControls.contains(control) || control === attachedRefreshControl {
            return scroll
        }
        for subview in view.subviews {
            if let match = firstUnclaimedRefreshableScrollView(in: subview) {
                return match
            }
        }
        return nil
    }
}

private struct PullRefreshAnchor: UIViewRepresentable {
    let coordinator: PullRefreshCoordinator

    func makeUIView(context: Context) -> PullRefreshAnchorView {
        let view = PullRefreshAnchorView()
        view.coordinator = coordinator
        return view
    }

    func updateUIView(_ uiView: PullRefreshAnchorView, context: Context) {
        uiView.coordinator = coordinator
        uiView.attachIfNeeded()
    }

    static func dismantleUIView(_ uiView: PullRefreshAnchorView, coordinator: ()) {
        uiView.coordinator?.cancelAndDetach()
    }
}

private final class PullRefreshAnchorView: UIView {
    weak var coordinator: PullRefreshCoordinator?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        attachIfNeeded()
    }

    func attachIfNeeded() {
        guard window != nil else { return }
        coordinator?.attachIfNeeded(from: self)
    }
}

@MainActor
private struct PullRefreshableModifier: ViewModifier {
    let action: @MainActor () async -> Void
    @StateObject private var coordinator: PullRefreshCoordinator

    init(
        indicator: @escaping @MainActor () -> PullRefreshIndicatorView,
        timing: PullRefreshTiming,
        action: @escaping @MainActor () async -> Void
    ) {
        self.action = action
        _coordinator = StateObject(wrappedValue: PullRefreshCoordinator(indicator: indicator(), timing: timing))
    }

    func body(content: Content) -> some View {
        content
            .refreshable {
                await coordinator.startUserRefresh(action)
            }
            .background(
                PullRefreshAnchor(coordinator: coordinator)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
    }
}

extension View {
    /// Unified pull-to-refresh built on native `UIRefreshControl` accepting
    /// any brand-specific `PullRefreshIndicatorView`.
    @MainActor
    func pullRefreshable(
        indicator: @escaping @MainActor () -> PullRefreshIndicatorView,
        timing: PullRefreshTiming = .production,
        action: @escaping @MainActor () async -> Void
    ) -> some View {
        modifier(PullRefreshableModifier(indicator: indicator, timing: timing, action: action))
    }
}
