import SwiftUI
import UIKit

/// Core Animation rendering of the `100×70` 云乐坊 logo decomposed into six
/// independent layers so pull assembly, armed pop, and active marquee stay
/// crisp at 120 Hz with zero SwiftUI scroll-frame overhead.
final class YunleRefreshLogoView: UIView, PullRefreshIndicatorView {
    static let defaultSize = CGSize(width: 36, height: 25.2)

    private static let frameSpread: CGFloat = 6.5
    private static let idleFadeKey = "yunle.refresh.idleFade"
    private static let armedPopKey = "yunle.refresh.armedPop"
    private static let completionPopKey = "yunle.refresh.completionPop"
    private static let refreshCycleDuration: CFTimeInterval = 1.15

    /// Drives pull scale, overpull stretch, idle fade-out, and active hover float.
    private let stageLayer = CALayer()
    /// Dedicated child layer for armed lock-in and completion scale pops so they
    /// never collide with live pull transforms on `stageLayer`.
    private let popLayer = CALayer()
    private let topBar = CAShapeLayer()
    private let rightBar = CAShapeLayer()
    private let bottomBar = CAShapeLayer()
    private let leftBar = CAShapeLayer()
    private let playTriangle = CAShapeLayer()
    private let actionCircle = CAShapeLayer()

    private(set) var currentPhase: PullRefreshPhase = .idle
    private var lastBoundsSize: CGSize = .zero
    private var isLooping = false
    private var reduceMotionOverride: Bool?

    private var frameBars: [CAShapeLayer] { [topBar, rightBar, bottomBar, leftBar] }
    private var allPieces: [CAShapeLayer] { [topBar, rightBar, bottomBar, leftBar, playTriangle, actionCircle] }
    private var reduceMotion: Bool { reduceMotionOverride ?? UIAccessibility.isReduceMotionEnabled }

    var preferredSize: CGSize { Self.defaultSize }
    override var intrinsicContentSize: CGSize { Self.defaultSize }

    override init(frame: CGRect) {
        let initialFrame = frame.isEmpty ? CGRect(origin: .zero, size: Self.defaultSize) : frame
        super.init(frame: initialFrame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    convenience init(reduceMotionOverride: Bool? = nil) {
        self.init(frame: CGRect(origin: .zero, size: Self.defaultSize))
        self.reduceMotionOverride = reduceMotionOverride
    }

    private func commonInit() {
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        layer.addSublayer(stageLayer)
        stageLayer.addSublayer(popLayer)
        allPieces.forEach { popLayer.addSublayer($0) }
        stageLayer.opacity = 0
        layoutGeometryIfNeeded()
        updateColors(active: false)
        if #available(iOS 17, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: YunleRefreshLogoView, _) in
                view.updateColors(active: view.isPhaseActive(view.currentPhase))
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateColors(active: isPhaseActive(currentPhase))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutGeometryIfNeeded()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors(active: isPhaseActive(currentPhase))
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateColors(active: isPhaseActive(currentPhase))
    }

    func apply(phase: PullRefreshPhase) {
        layoutGeometryIfNeeded()
        let previous = currentPhase
        currentPhase = phase

        switch phase {
        case .idle:
            applyIdle(from: previous)
        case .pulling(let progress, let armed):
            applyPulling(progress: progress, armed: armed, from: previous)
        case .refreshing:
            applyRefreshing(from: previous)
        case .completing:
            applyCompleting()
        }
    }

    private func isPhaseActive(_ phase: PullRefreshPhase) -> Bool {
        switch phase {
        case .pulling(_, let armed): return armed
        case .refreshing, .completing: return true
        case .idle: return false
        }
    }

    private func layoutGeometryIfNeeded() {
        guard bounds.size != lastBoundsSize, bounds.width > 0, bounds.height > 0 else { return }
        lastBoundsSize = bounds.size

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let scale = min(bounds.width / 100.0, bounds.height / 70.0)
        let stageWidth = 100.0 * scale
        let stageHeight = 70.0 * scale
        let stageBounds = CGRect(x: 0, y: 0, width: stageWidth, height: stageHeight)
        stageLayer.bounds = stageBounds
        stageLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        popLayer.bounds = stageBounds
        popLayer.position = CGPoint(x: stageWidth / 2.0, y: stageHeight / 2.0)

        configureRectLayer(topBar, width: 70 * scale, height: 15 * scale, center: CGPoint(x: 50 * scale, y: 7.5 * scale))
        configureRectLayer(bottomBar, width: 70 * scale, height: 15 * scale, center: CGPoint(x: 50 * scale, y: 62.5 * scale))
        configureRectLayer(leftBar, width: 15 * scale, height: 40 * scale, center: CGPoint(x: 7.5 * scale, y: 35 * scale))
        configureRectLayer(rightBar, width: 15 * scale, height: 40 * scale, center: CGPoint(x: 92.5 * scale, y: 35 * scale))

        let triangleWidth = 16.5 * scale
        let triangleHeight = 19.0526 * scale
        let trianglePath = UIBezierPath()
        trianglePath.move(to: CGPoint(x: triangleWidth, y: 9.5263 * scale))
        trianglePath.addLine(to: CGPoint(x: 0, y: triangleHeight))
        trianglePath.addLine(to: CGPoint(x: 0, y: 0))
        trianglePath.close()
        playTriangle.bounds = CGRect(x: 0, y: 0, width: triangleWidth, height: triangleHeight)
        playTriangle.position = CGPoint(x: 35.75 * scale, y: 35 * scale)
        playTriangle.path = trianglePath.cgPath

        let circleSize = 18 * scale
        let circleRect = CGRect(x: 0, y: 0, width: circleSize, height: circleSize)
        actionCircle.bounds = circleRect
        actionCircle.position = CGPoint(x: 65 * scale, y: 35 * scale)
        actionCircle.path = UIBezierPath(ovalIn: circleRect).cgPath

        CATransaction.commit()
    }

    private func configureRectLayer(_ layer: CAShapeLayer, width: CGFloat, height: CGFloat, center: CGPoint) {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        layer.bounds = rect
        layer.position = center
        layer.path = UIBezierPath(rect: rect).cgPath
    }

    private func updateColors(active: Bool) {
        let frameColor: UIColor = active ? .label : .secondaryLabel
        let accentColor: UIColor = active ? (tintColor ?? .systemBlue) : .secondaryLabel
        let resolvedFrame = frameColor.resolvedColor(with: traitCollection).cgColor
        let resolvedAccent = accentColor.resolvedColor(with: traitCollection).cgColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameBars.forEach { $0.fillColor = resolvedFrame }
        playTriangle.fillColor = resolvedAccent
        actionCircle.fillColor = resolvedAccent
        CATransaction.commit()
    }

    private func removeLoopAnimations() {
        isLooping = false
        stageLayer.removeAnimation(forKey: "yunle.refresh.hover")
        stageLayer.removeAnimation(forKey: "yunle.refresh.breathe")
        frameBars.enumerated().forEach { index, bar in
            bar.removeAnimation(forKey: "yunle.refresh.marquee.\(index)")
        }
        playTriangle.removeAnimation(forKey: "yunle.refresh.playNudge")
        playTriangle.removeAnimation(forKey: "yunle.refresh.playScale")
        actionCircle.removeAnimation(forKey: "yunle.refresh.circleHop")
        actionCircle.removeAnimation(forKey: "yunle.refresh.circleScale")
    }

    private func resetPiecesToAssembled() {
        allPieces.forEach { piece in
            piece.transform = CATransform3DIdentity
            piece.opacity = 1
        }
        popLayer.transform = CATransform3DIdentity
        stageLayer.transform = CATransform3DIdentity
    }

    private func applyIdle(from previous: PullRefreshPhase) {
        removeLoopAnimations()
        popLayer.removeAnimation(forKey: Self.armedPopKey)
        popLayer.removeAnimation(forKey: Self.completionPopKey)

        guard previous == .completing, UIView.areAnimationsEnabled else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            stageLayer.removeAnimation(forKey: Self.idleFadeKey)
            stageLayer.opacity = 0
            resetPiecesToAssembled()
            updateColors(active: false)
            CATransaction.commit()
            return
        }

        let startOpacity = stageLayer.presentation()?.opacity ?? stageLayer.opacity
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = startOpacity
        fade.toValue = 0

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1
        scale.toValue = reduceMotion ? 1 : 0.86

        let group = CAAnimationGroup()
        group.animations = [fade, scale]
        group.duration = 0.18
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stageLayer.opacity = 0
        if !reduceMotion {
            stageLayer.transform = CATransform3DMakeScale(0.86, 0.86, 1)
        }
        stageLayer.add(group, forKey: Self.idleFadeKey)
        CATransaction.commit()
    }

    private func applyPulling(progress: CGFloat, armed: Bool, from previous: PullRefreshPhase) {
        if isLooping { removeLoopAnimations() }
        stageLayer.removeAnimation(forKey: Self.idleFadeKey)
        popLayer.removeAnimation(forKey: Self.completionPopKey)

        let wasArmed: Bool
        if case .pulling(_, let oldArmed) = previous { wasArmed = oldArmed } else { wasArmed = false }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        updateColors(active: armed)

        let clamped = max(progress, 0)
        if reduceMotion {
            resetPiecesToAssembled()
            stageLayer.opacity = Float(min(clamped / 0.65, 1.0))
        } else {
            let barT = easeOutCubic(segment(clamped, from: 0.05, to: 0.90))
            let barOffset = (1 - barT) * Self.frameSpread
            let barScale = 0.45 + 0.55 * barT
            let barOpacity = Float(segment(clamped, from: 0.02, to: 0.35))

            applyTransform(to: topBar, tx: 0, ty: -barOffset, scale: barScale, opacity: barOpacity)
            applyTransform(to: bottomBar, tx: 0, ty: barOffset, scale: barScale, opacity: barOpacity)
            applyTransform(to: leftBar, tx: -barOffset, ty: 0, scale: barScale, opacity: barOpacity)
            applyTransform(to: rightBar, tx: barOffset, ty: 0, scale: barScale, opacity: barOpacity)

            let playT = easeOutCubic(segment(clamped, from: 0.28, to: 0.88))
            applyTransform(
                to: playTriangle,
                tx: (1 - playT) * -3.2,
                ty: (1 - playT) * 1.8,
                scale: 0.35 + 0.65 * playT,
                opacity: Float(playT)
            )

            let circleT = easeOutCubic(segment(clamped, from: 0.40, to: 0.96))
            applyTransform(
                to: actionCircle,
                tx: (1 - circleT) * 3.2,
                ty: (1 - circleT) * 1.8,
                scale: 0.35 + 0.65 * circleT,
                opacity: Float(circleT)
            )

            let unit = min(clamped, 1)
            let overpull = max(clamped - 1, 0)
            let stageScale = 0.78 + 0.22 * easeOutCubic(unit) + 0.14 * overpull
            stageLayer.transform = CATransform3DMakeScale(stageScale, stageScale, 1)
            stageLayer.opacity = Float(min(clamped / 0.22, 1.0))
        }

        CATransaction.commit()

        if armed && !wasArmed && !reduceMotion && UIView.areAnimationsEnabled {
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [1.0, 1.15, 0.97, 1.0]
            pop.keyTimes = [0, 0.36, 0.72, 1.0]
            pop.duration = 0.26
            pop.timingFunctions = [
                CAMediaTimingFunction(name: .easeOut),
                CAMediaTimingFunction(name: .easeInEaseOut),
                CAMediaTimingFunction(name: .easeInEaseOut),
            ]
            popLayer.removeAnimation(forKey: Self.armedPopKey)
            popLayer.add(pop, forKey: Self.armedPopKey)
        }
    }

    private func applyRefreshing(from previous: PullRefreshPhase) {
        if previous == .refreshing && isLooping { return }
        stageLayer.removeAnimation(forKey: Self.idleFadeKey)
        popLayer.removeAnimation(forKey: Self.armedPopKey)
        popLayer.removeAnimation(forKey: Self.completionPopKey)
        removeLoopAnimations()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateColors(active: true)
        resetPiecesToAssembled()
        stageLayer.opacity = 1
        CATransaction.commit()

        isLooping = true
        guard UIView.areAnimationsEnabled else { return }

        if reduceMotion {
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1.0
            breathe.toValue = 0.45
            breathe.duration = 1.4
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            stageLayer.add(breathe, forKey: "yunle.refresh.breathe")
            return
        }

        let period = Self.refreshCycleDuration

        let hover = CAKeyframeAnimation(keyPath: "transform.translation.y")
        hover.values = [0, -2.2, 0, 1.2, 0]
        hover.keyTimes = [0, 0.25, 0.5, 0.75, 1]
        hover.duration = period
        hover.repeatCount = .infinity
        hover.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        stageLayer.add(hover, forKey: "yunle.refresh.hover")

        for (index, bar) in frameBars.enumerated() {
            let wave = CAKeyframeAnimation(keyPath: "opacity")
            wave.values = [0.38, 1.0, 0.38, 0.38]
            wave.keyTimes = [0, 0.25, 0.55, 1]
            wave.duration = period
            wave.repeatCount = .infinity
            wave.beginTime = 0
            wave.timeOffset = period - (Double(index) * period / 4.0)
            wave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            bar.add(wave, forKey: "yunle.refresh.marquee.\(index)")
        }

        let playNudge = CAKeyframeAnimation(keyPath: "transform.translation.x")
        playNudge.values = [0, 1.4, 0, 0]
        playNudge.keyTimes = [0, 0.22, 0.48, 1]
        playNudge.duration = period
        playNudge.repeatCount = .infinity
        playNudge.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        playTriangle.add(playNudge, forKey: "yunle.refresh.playNudge")

        let playScale = CAKeyframeAnimation(keyPath: "transform.scale")
        playScale.values = [1.0, 1.16, 1.0, 1.0]
        playScale.keyTimes = [0, 0.22, 0.48, 1]
        playScale.duration = period
        playScale.repeatCount = .infinity
        playScale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        playTriangle.add(playScale, forKey: "yunle.refresh.playScale")

        let circleHop = CAKeyframeAnimation(keyPath: "transform.translation.y")
        circleHop.values = [0, 0, -1.8, 0]
        circleHop.keyTimes = [0, 0.45, 0.72, 1]
        circleHop.duration = period
        circleHop.repeatCount = .infinity
        circleHop.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        actionCircle.add(circleHop, forKey: "yunle.refresh.circleHop")

        let circleScale = CAKeyframeAnimation(keyPath: "transform.scale")
        circleScale.values = [1.0, 1.0, 1.18, 1.0]
        circleScale.keyTimes = [0, 0.45, 0.72, 1]
        circleScale.duration = period
        circleScale.repeatCount = .infinity
        circleScale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        actionCircle.add(circleScale, forKey: "yunle.refresh.circleScale")
    }

    private func applyCompleting() {
        removeLoopAnimations()
        stageLayer.removeAnimation(forKey: Self.idleFadeKey)
        popLayer.removeAnimation(forKey: Self.armedPopKey)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateColors(active: true)
        resetPiecesToAssembled()
        stageLayer.opacity = 1
        CATransaction.commit()

        guard !reduceMotion, UIView.areAnimationsEnabled else { return }

        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [1.0, 1.12, 1.0]
        pop.keyTimes = [0, 0.45, 1.0]
        pop.duration = 0.17
        pop.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeInEaseOut),
        ]
        popLayer.add(pop, forKey: Self.completionPopKey)
    }

    private func applyTransform(to layer: CAShapeLayer, tx: CGFloat, ty: CGFloat, scale: CGFloat, opacity: Float) {
        var transform = CATransform3DMakeTranslation(tx, ty, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        layer.transform = transform
        layer.opacity = opacity
    }

    private func segment(_ value: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
        guard end > start else { return value >= end ? 1 : 0 }
        return min(max((value - start) / (end - start), 0), 1)
    }

    private func easeOutCubic(_ t: CGFloat) -> CGFloat {
        let inverse = 1 - t
        return 1 - inverse * inverse * inverse
    }
}

extension View {
    /// Unified pull-to-refresh displaying the animated 云乐坊 brand logo,
    /// threshold detent, and completion micro-vibration.
    @MainActor
    func yunleRefreshable(action: @escaping @MainActor () async -> Void) -> some View {
        pullRefreshable(indicator: { YunleRefreshLogoView() }, action: action)
    }
}

#if DEBUG
private struct LogoPreviewCell: UIViewRepresentable {
    let phase: PullRefreshPhase

    func makeUIView(context: Context) -> YunleRefreshLogoView {
        let view = YunleRefreshLogoView()
        view.apply(phase: phase)
        return view
    }

    func updateUIView(_ uiView: YunleRefreshLogoView, context: Context) {
        uiView.apply(phase: phase)
    }
}

#Preview("下拉刷新交互") {
    NavigationStack {
        List(1...15, id: \.self) { index in
            Label("云应用 \(index)", systemImage: "app.dashed")
        }
        .navigationTitle("云乐坊")
        .yunleRefreshable {
            try? await Task.sleep(nanoseconds: 900_000_000)
        }
    }
}

#Preview("Logo 动画阶段") {
    HStack(spacing: 28) {
        VStack(spacing: 8) {
            LogoPreviewCell(phase: .pulling(progress: 0.5, armed: false))
                .frame(width: 36, height: 25.2)
            Text("50%").font(.caption2).foregroundStyle(.secondary)
        }
        VStack(spacing: 8) {
            LogoPreviewCell(phase: .pulling(progress: 1.0, armed: true))
                .frame(width: 36, height: 25.2)
            Text("松手").font(.caption2).foregroundStyle(.secondary)
        }
        VStack(spacing: 8) {
            LogoPreviewCell(phase: .refreshing)
                .frame(width: 36, height: 25.2)
            Text("刷新中").font(.caption2).foregroundStyle(.secondary)
        }
        VStack(spacing: 8) {
            LogoPreviewCell(phase: .completing)
                .frame(width: 36, height: 25.2)
            Text("完成").font(.caption2).foregroundStyle(.secondary)
        }
    }
    .padding(32)
}
#endif
