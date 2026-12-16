import SwiftUI
import UIKit
import YunleSupportUI

struct HelpGuideDetailView: View {
    let navigateTab: (AppTab) -> Void
    @State private var currentGuide: HelpVisualGuide
    @State private var activeStep = 0
    @State private var isPlaying = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(initialGuide: HelpVisualGuide, navigateTab: @escaping (AppTab) -> Void) {
        self.navigateTab = navigateTab
        _currentGuide = State(initialValue: initialGuide)
    }

    private var guides: [HelpVisualGuide] { HelpCatalog.visualGuides }
    private var currentIndex: Int {
        guides.firstIndex { $0.id == currentGuide.id } ?? 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                HelpDemoStageView(guide: currentGuide, activeStep: $activeStep, isPlaying: $isPlaying)
                stepsSection
                if let action = currentGuide.action {
                    actionButton(action)
                }
                guideSwitcher
            }
            .padding()
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(currentGuide.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onChange(of: currentGuide.id) { _ in
            activeStep = 0
            isPlaying = !reduceMotion
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            if !dynamicTypeSize.isAccessibilitySize {
                SettingsIconBadge(systemImage: currentGuide.systemImage, color: currentGuide.tint.color)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(currentGuide.title)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(currentGuide.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("操作步骤")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(currentGuide.steps) { step in
                let selected = activeStep == step.index
                Button {
                    isPlaying = false
                    withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
                        activeStep = step.index
                    }
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(step.index + 1)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(selected ? Color.white : Color.secondary)
                            .frame(width: 24, height: 24)
                            .background(selected ? currentGuide.tint.color : Color(uiColor: .tertiarySystemFill), in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(step.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(step.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(selected ? currentGuide.tint.color : Color.clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("第 \(step.index + 1) 步，\(step.title)。\(step.detail)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("help.detail.step.\(step.index)")
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ action: HelpAction) -> some View {
        switch action {
        case .tab(let tab, let title, let id):
            Button { navigateTab(tab) } label: {
                Text(title)
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(currentGuide.tint.color)
            .controlSize(.large)
            .accessibilityIdentifier(id)
        case .settings(let title, let id):
            NavigationLink {
                SettingsView()
            } label: {
                Text(title)
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(currentGuide.tint.color)
            .controlSize(.large)
            .accessibilityIdentifier(id)
        case .feedback:
            EmptyView()
        }
    }

    private var guideSwitcher: some View {
        HStack(spacing: 12) {
            if currentIndex > 0 {
                let previous = guides[currentIndex - 1]
                Button {
                    withAnimation(Motion.fade) { currentGuide = previous }
                } label: {
                    Label("上一个", systemImage: "chevron.left")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("上一个指南：\(previous.title)")
                .accessibilityIdentifier("help.detail.prev")
            }
            if currentIndex + 1 < guides.count {
                let next = guides[currentIndex + 1]
                Button {
                    withAnimation(Motion.fade) { currentGuide = next }
                } label: {
                    HStack(spacing: 6) {
                        Text("下一个")
                        Image(systemName: "chevron.right")
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("下一个指南：\(next.title)")
                .accessibilityIdentifier("help.detail.next")
            }
        }
    }
}

struct HelpDemoStageView: View {
    let guide: HelpVisualGuide
    @Binding var activeStep: Int
    @Binding var isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private struct PlaybackKey: Equatable {
        let isPlaying: Bool
        let reduceMotion: Bool
        let scenePhase: ScenePhase
        let demo: HelpDemoKind
    }

    private var playbackKey: PlaybackKey {
        PlaybackKey(isPlaying: isPlaying, reduceMotion: reduceMotion, scenePhase: scenePhase, demo: guide.demo)
    }

    private var currentStep: HelpDemoStep {
        guide.steps.indices.contains(activeStep) ? guide.steps[activeStep] : guide.steps[0]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            stageCanvas
                .frame(height: dynamicTypeSize.isAccessibilitySize ? 180 : 210)
                .frame(maxWidth: .infinity)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 1)
                )
                .clipped()
                .accessibilityHidden(true)

            controlsBar

            if reduceMotion {
                Text("已按减弱动态效果静态展示")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: playbackKey) {
            guard isPlaying, !reduceMotion, scenePhase == .active, UIView.areAnimationsEnabled, guide.steps.count > 1 else {
                return
            }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 2_200_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                withAnimation(Motion.spring) {
                    activeStep = (activeStep + 1) % guide.steps.count
                }
            }
        }
    }

    @ViewBuilder
    private var stageCanvas: some View {
        switch guide.demo {
        case .homeOrganize:
            HomeOrganizeDemoCanvas(step: activeStep, reduceMotion: reduceMotion)
        case .runtimeLifecycle:
            RuntimeLifecycleDemoCanvas(step: activeStep, reduceMotion: reduceMotion)
        case .workspaceSwitch:
            WorkspaceSwitchDemoCanvas(step: activeStep, reduceMotion: reduceMotion)
        case .gamesAndRooms:
            GamesRoomsDemoCanvas(step: activeStep, reduceMotion: reduceMotion)
        }
    }

    private var controlsBar: some View {
        HStack(spacing: 8) {
            ForEach(guide.steps) { step in
                let selected = activeStep == step.index
                Button {
                    isPlaying = false
                    withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
                        activeStep = step.index
                    }
                } label: {
                    Text("\(step.index + 1)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(
                            selected ? guide.tint.color : Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("第 \(step.index + 1) 步：\(step.title)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("help.demo.step.\(step.index)")
            }

            Spacer(minLength: 8)

            if !reduceMotion {
                Button {
                    isPlaying.toggle()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(guide.tint.color)
                        .frame(width: 44, height: 44)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "暂停演示" : "播放演示")
                .accessibilityIdentifier("help.demo.toggle-play")
            }
        }
    }
}

private struct HomeOrganizeDemoCanvas: View {
    let step: Int
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                if step >= 2 {
                    Label("撤销", systemImage: "arrow.uturn.backward")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.blue.opacity(0.14), in: Capsule())
                        .foregroundStyle(.blue)
                        .transition(.opacity)
                } else {
                    Text("我的云居")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(step == 0 ? "长按进入编辑" : (step == 1 ? "叠放建文件夹" : "完成"))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.15), in: Capsule())
                    .foregroundStyle(.blue)
            }
            .padding(.horizontal, 18)

            ZStack {
                HStack(spacing: 16) {
                    demoTile(color: .orange, symbol: "book.fill", jiggle: step == 0, showMinus: true)

                    ZStack {
                        if step >= 1 {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemFill))
                                .frame(width: step == 1 ? 56 : 50, height: step == 1 ? 56 : 50)
                        }
                        if step >= 2 {
                            VStack(spacing: 3) {
                                HStack(spacing: 3) {
                                    miniDot(.blue)
                                    miniDot(.teal)
                                }
                                HStack(spacing: 3) {
                                    miniDot(.indigo.opacity(0.35))
                                    Color.clear.frame(width: 15, height: 15)
                                }
                            }
                            .padding(6)
                        } else {
                            demoTile(color: .blue, symbol: "wrench.and.screwdriver.fill", jiggle: step == 0, showMinus: step == 0)
                        }
                    }

                    demoTile(color: .teal, symbol: "wand.and.stars", jiggle: step == 0, showMinus: step == 0)
                        .scaleEffect(step == 1 && !reduceMotion ? 1.08 : 1)
                        .offset(x: step == 1 ? -62 : 0, y: step == 1 ? -4 : 0)
                        .opacity(step >= 2 ? 0 : 1)
                        .shadow(color: Color.black.opacity(step == 1 ? 0.16 : 0), radius: 8, y: 4)

                    demoTile(color: .purple, symbol: "gamecontroller.fill", jiggle: step == 0, showMinus: true)
                        .offset(y: step >= 2 ? 32 : 0)
                        .opacity(step >= 2 ? 0 : 1)
                }
            }
            .frame(height: 68)

            HStack(spacing: 14) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 28, height: 28)
                    .overlay(Image(systemName: "doc.text.fill").font(.caption2).foregroundStyle(.secondary))
                if step >= 2 {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.purple)
                        .frame(width: 28, height: 28)
                        .overlay(Image(systemName: "gamecontroller.fill").font(.caption2).foregroundStyle(.white))
                        .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3]))
                        .foregroundStyle(.secondary.opacity(0.6))
                        .frame(width: 28, height: 28)
                }
                Text("常用应用")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Capsule())
        }
        .padding(.vertical, 14)
    }

    private func miniDot(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(color)
            .frame(width: 15, height: 15)
    }

    private func demoTile(color: Color, symbol: String, jiggle: Bool, showMinus: Bool) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(color)
            .frame(width: 44, height: 44)
            .overlay(Image(systemName: symbol).font(.callout).foregroundStyle(.white))
            .overlay(alignment: .topLeading) {
                if showMinus {
                    Circle()
                        .fill(Color(uiColor: .systemGray3))
                        .frame(width: 15, height: 15)
                        .overlay(Image(systemName: "minus").font(.system(size: 8, weight: .bold)).foregroundStyle(.primary))
                        .offset(x: -4, y: -4)
                }
            }
            .rotationEffect(.degrees(jiggle && !reduceMotion ? -2.2 : 0))
    }
}

private struct RuntimeLifecycleDemoCanvas: View {
    let step: Int
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("云居")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "square.stack")
                    Text("正在运行")
                }
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(step >= 1 ? Color.indigo.opacity(0.18) : Color(uiColor: .tertiarySystemFill), in: Capsule())
                .foregroundStyle(step >= 1 ? Color.indigo : Color.secondary)
            }
            .padding(.horizontal, 18)

            ZStack {
                if step == 0 {
                    VStack(spacing: 8) {
                        HStack {
                            Label("收起应用", systemImage: "chevron.down.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.indigo, in: Capsule())
                                .foregroundStyle(.white)
                            Spacer()
                            Image(systemName: "ellipsis.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.indigo.opacity(0.12))
                            .frame(height: 62)
                            .overlay(
                                Label("云应用运行中", systemImage: "globe")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.indigo)
                            )
                    }
                    .padding(10)
                    .frame(width: 220)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                } else if step == 1 {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.indigo)
                            .frame(width: 34, height: 34)
                            .overlay(Image(systemName: "globe").font(.callout).foregroundStyle(.white))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("会话已保留")
                                .font(.caption.weight(.semibold))
                            Text("轻点即可回到刚才的进度")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("恢复")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.indigo.opacity(0.14), in: Capsule())
                            .foregroundStyle(.indigo)
                    }
                    .padding(10)
                    .frame(width: 236)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                } else {
                    HStack(spacing: 0) {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.indigo)
                                .frame(width: 32, height: 32)
                                .overlay(Image(systemName: "globe").font(.caption).foregroundStyle(.white))
                            Text("左滑可结束")
                                .font(.caption.weight(.medium))
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .frame(width: 174, height: 50)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))

                        Text("结束")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 58, height: 50)
                            .background(Color.red)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .transition(.opacity)
                }
            }
            .frame(height: 112)
        }
        .padding(.vertical, 12)
    }
}

private struct WorkspaceSwitchDemoCanvas: View {
    let step: Int
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                Text(step >= 2 ? "创意工坊" : "我的云居")
                    .font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                step == 0 ? Color.teal.opacity(0.18) : Color(uiColor: .tertiarySystemFill),
                in: Capsule()
            )
            .foregroundStyle(step == 0 ? Color.teal : Color.primary)

            ZStack {
                HStack(spacing: 12) {
                    ForEach(0..<4, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(step >= 2 ? Color.teal.opacity(0.2 + Double(index) * 0.16) : Color.blue.opacity(0.18 + Double(index) * 0.14))
                            .frame(width: 40, height: 40)
                            .overlay(
                                Image(systemName: step >= 2 ? "hammer.fill" : "app.fill")
                                    .font(.caption)
                                    .foregroundStyle(step >= 2 ? Color.teal : Color.blue)
                            )
                    }
                }
                .opacity(step == 1 ? 0.25 : 1)

                if step == 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        sheetRow(icon: "house", title: "我的云居", selected: false)
                        sheetRow(icon: "person.2.crop.square.stack", title: "创意工坊", selected: true)
                    }
                    .padding(10)
                    .frame(width: 210)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(height: 82)

            if step >= 2 {
                Text("个人云居布局不受影响")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.teal)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 12)
    }

    private func sheetRow(icon: String, title: String, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(selected ? .teal : .secondary)
            Text(title)
                .font(.caption.weight(selected ? .semibold : .regular))
            Spacer()
            if selected {
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.teal)
            }
        }
    }
}

private struct GamesRoomsDemoCanvas: View {
    let step: Int
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                modeChip("单人", selected: false)
                modeChip("同屏", selected: false)
                modeChip("联机", selected: step == 0)
            }

            if step == 0 {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.orange)
                        .frame(width: 40, height: 40)
                        .overlay(Image(systemName: "gamecontroller.fill").foregroundStyle(.white))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("选择可用玩法")
                            .font(.caption.weight(.semibold))
                        Text("按当前游戏支持的模式开局")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(10)
                .frame(width: 230)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .transition(.opacity)
            } else if step == 1 {
                HStack(spacing: 12) {
                    Image(systemName: "qrcode")
                        .font(.title2)
                        .foregroundStyle(.orange)
                        .frame(width: 44, height: 44)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("扫码或输入房号")
                            .font(.caption.weight(.semibold))
                        Text("发给好友一起加入同一房间")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(10)
                .frame(width: 236)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .transition(reduceMotion ? .opacity : .scale(scale: 0.94).combined(with: .opacity))
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("进行中的对局")
                            .font(.caption.weight(.semibold))
                        Text("随时从寻乐恢复")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("继续")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.orange, in: Capsule())
                        .foregroundStyle(.white)
                }
                .padding(10)
                .frame(width: 236)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.vertical, 14)
    }

    private func modeChip(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(selected ? Color.orange : Color(uiColor: .tertiarySystemFill), in: Capsule())
            .foregroundStyle(selected ? Color.white : Color.secondary)
    }
}
