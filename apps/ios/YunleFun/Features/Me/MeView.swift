import SwiftUI
import YunleSupportUI

struct MeView: View {
    @EnvironmentObject private var library: HomeLibrary
    @EnvironmentObject private var accounts: AccountStore
    @EnvironmentObject private var diagnostics: DiagnosticLogStore
    @EnvironmentObject private var runtime: NativeWebRuntime
    let navigateTab: (AppTab) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var shortcutSize: CGFloat = 48
    @State private var showLogin = false
    @State private var selectedShortcut: Shortcut?
    @State private var returningEntry: Entry?
    @AccessibilityFocusState(for: .voiceOver) private var focusedEntry: Entry?

    @EnvironmentObject private var badges: SocialBadges
    private enum Shortcut: Hashable { case messages, wallet, applications, workshops }

    private enum Entry: Hashable {
        case friends, code, security, profile, login, membership, history, accounts, settings, about, reports, help, feedback
        case shortcut(Shortcut)
    }

    var body: some View {
        if #available(iOS 17, *) {
            content.listSectionSpacing(16)
        } else {
            content
        }
    }

    private var content: some View {
        let user = accounts.user
        return List {
            Section {
                if let user {
                    NavigationLink {
                        AccountProfileView().onAppear { returningEntry = .profile; focusedEntry = nil }
                    } label: {
                        AccountIdentityLabel(user: user, avatarSize: 64)
                    }
                    .accessibilityFocused($focusedEntry, equals: .profile)
                    .listRowSeparator(.hidden, edges: .bottom)
                    membershipRow
                } else if accounts.isRestoring {
                    LoadingPlaceholder(label: "正在检查登录状态")
                } else {
                    loginButton
                }
            }
            if let notice = accounts.notice {
                Section {
                    Text(notice).foregroundStyle(.secondary)
                    Button("重试") { Task { await accounts.restore() } }
                }
            }
            if user != nil {
                Section {
                    if dynamicTypeSize < .xxLarge {
                        HStack(alignment: .top, spacing: 0) { shortcuts }
                            .listRowInsets(EdgeInsets(top: 16, leading: 8, bottom: 16, trailing: 8))
                    } else {
                        shortcuts
                    }
                }
            }
            if let user, user.isUsable {
                Section {
                    navigationRow("我的好友", systemImage: "person.2.fill", color: .blue, entry: .friends) {
                        FriendDirectory().id(accounts.identityGeneration)
                    }.accessibilityIdentifier("me.friends")
                    if UserLink.valid(user.id) {
                        navigationRow("我的二维码", systemImage: "qrcode", color: .blue, entry: .code) {
                            PersonalCodeView(user: user)
                        }.accessibilityIdentifier("me.code")
                    }
                }
            }
            Section {
                HistoryEntry(history: library.browsingHistory) {
                    navigationRow("浏览历史", systemImage: "clock.arrow.circlepath", color: .indigo, entry: .history) {
                        BrowsingHistoryView(history: library.browsingHistory)
                    }
                    .accessibilityIdentifier("me.history")
                }
                // A user who removed their active account can still switch to another saved account.
                if !accounts.overview.users.isEmpty {
                    if let user {
                        navigationRow("账号与安全", systemImage: "lock.shield", color: .teal, entry: .security) {
                            AccountSecurityView(user: user).id(user.id)
                        }
                        .accessibilityIdentifier("me.security")
                    }
                    navigationRow("账号管理", systemImage: "person.crop.circle", color: .teal, entry: .accounts) { AccountManagementView() }
                        .accessibilityIdentifier("me.accounts")
                }
            }
            Section("支持") {
                navigationRow("使用帮助", systemImage: "questionmark.circle", color: .blue, entry: .help) {
                    HelpView(logs: diagnostics, accounts: accounts, navigateTab: navigateTab)
                }
                .accessibilityIdentifier("me.help")
                navigationRow("反馈与建议", systemImage: "bubble.left.and.bubble.right", color: .blue, entry: .feedback) {
                    FeedbackView(logs: diagnostics, accounts: accounts)
                }
                .accessibilityIdentifier("me.feedback")
                if user != nil {
                    navigationRow("我的举报", systemImage: "flag", color: .blue, entry: .reports) { MyReportsView() }
                }
                navigationRow("关于云乐坊", systemImage: "info.circle", color: .gray, entry: .about) { AboutView() }
                    .accessibilityIdentifier("me.about")
            }
        }
        .accessibilityIdentifier("me.root")
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink {
                    SettingsView().onAppear { returningEntry = .settings; focusedEntry = nil }
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
                .accessibilityFocused($focusedEntry, equals: .settings)
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { selectedShortcut != nil },
            set: { if !$0 { selectedShortcut = nil } }
        )) {
            if let selectedShortcut {
                shortcutDestination(selectedShortcut)
                    .onAppear { returningEntry = .shortcut(selectedShortcut); focusedEntry = nil }
            }
        }
        .onAppear {
            if let returningEntry { focusedEntry = returningEntry; self.returningEntry = nil }
        }
        .sheet(isPresented: $showLogin, onDismiss: { focusedEntry = accounts.user == nil ? .login : .profile }) {
            LoginView().onAppear { focusedEntry = nil }
        }
    }

    private var membershipRow: some View {
        NavigationLink {
            MembershipView().onAppear { returningEntry = .membership; focusedEntry = nil }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "crown.fill")
                    .foregroundStyle(Color.orange)
                    .accessibilityHidden(true)
                Text("云乐坊会员").font(.subheadline.weight(.medium))
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer()
                    Text("查看权益").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(Color.primary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .listRowBackground(Color.orange.opacity(colorScheme == .dark ? 0.15 : 0.09)
            .background(Color(uiColor: .secondarySystemGroupedBackground)))
        .accessibilityFocused($focusedEntry, equals: .membership)
    }

    @ViewBuilder private func shortcutDestination(_ shortcut: Shortcut) -> some View {
        switch shortcut {
        case .messages:
            RoomInviteInbox(accounts: accounts, service: runtime.roomInviteService)
                .id(accounts.identityGeneration)
        case .wallet: WalletView()
        case .applications: MyApplicationsView()
        case .workshops: MyWorkshopsView()
        }
    }

    @ViewBuilder private var shortcuts: some View {
        shortcut(.messages, "消息", systemImage: "tray.fill", color: .blue)
            .accessibilityIdentifier("me.messages")
            .accessibilityValue(badges.hasUnread ? "有未读消息" : "")
        shortcut(.wallet, "钱包", systemImage: "wallet.pass.fill", color: .teal)
        shortcut(.applications, "我的应用", systemImage: "square.and.pencil", color: .indigo)
        shortcut(.workshops, "个人工坊", systemImage: "hammer.fill", color: .blue)
    }

    @ViewBuilder private func shortcut(_ item: Shortcut, _ title: String, systemImage: String, color: Color) -> some View {
        if dynamicTypeSize >= .xxLarge {
            NavigationLink {
                shortcutDestination(item).onAppear { returningEntry = .shortcut(item); focusedEntry = nil }
            } label: {
                HStack {
                    SettingsLabel(title, systemImage: systemImage, color: color)
                    if item == .messages && badges.hasUnread {
                        Spacer()
                        Text("未读").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
            }
            .accessibilityFocused($focusedEntry, equals: .shortcut(item))
        } else {
            // Multiple NavigationLinks in one List row can activate the last destination.
            Button { selectedShortcut = item } label: {
                VStack(spacing: 7) {
                    Image(systemName: systemImage)
                        .font(.system(size: shortcutSize * 0.48, weight: .medium))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(color)
                        .frame(width: shortcutSize, height: shortcutSize)
                        .background(color.opacity(colorScheme == .dark ? 0.2 : 0.1),
                                    in: RoundedRectangle(cornerRadius: shortcutSize * 0.31, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            if item == .messages && badges.hasUnread {
                                Circle().fill(.red).frame(width: 10, height: 10)
                            }
                        }
                        .accessibilityHidden(true)
                    Text(title).font(.footnote).foregroundStyle(Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityFocused($focusedEntry, equals: .shortcut(item))
        }
    }

    private func navigationRow<Destination: View>(_ title: String, systemImage: String, color: Color, entry: Entry,
                                                  @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination().onAppear { returningEntry = entry; focusedEntry = nil } } label: {
            SettingsLabel(title, systemImage: systemImage, color: color)
        }
        .accessibilityFocused($focusedEntry, equals: entry)
    }

    private var loginButton: some View {
        let layout = dynamicTypeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return Button { showLogin = true } label: {
            layout {
                Image(systemName: "person.fill")
                    .font(.title)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 64, height: 64)
                    .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("云乐坊").font(.title3.weight(.semibold)).foregroundStyle(Color.primary)
                    Text("继续你的云乐生活").font(.subheadline).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("登录").font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .foregroundStyle(.white).background(Color.accentColor, in: Capsule())
                    .fixedSize()
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle(pressedScale: 0.98))
        .accessibilityLabel("登录云乐坊，继续你的云乐生活")
        .accessibilityIdentifier("me.login")
        .accessibilityFocused($focusedEntry, equals: .login)
    }
}

private struct HistoryEntry<Content: View>: View {
    @ObservedObject var history: BrowsingHistory
    @ViewBuilder let content: () -> Content

    var body: some View {
        if !history.visits.isEmpty || history.error != nil { content() }
    }
}

struct SettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var runtime: NativeWebRuntime
    @EnvironmentObject private var library: HomeLibrary
    @EnvironmentObject private var accounts: AccountStore
    @AppStorage("appearance") private var appearance = AppAppearance.system
    @AppStorage("home.showRecent") private var showRecent = true
    @AppStorage(ScreenshotFeedbackPromptState.preferenceKey) private var screenshotFeedbackEnabled = true
    @State private var confirmClear = false
    @State private var nightIcon = UIApplication.shared.alternateIconName == "NightIcon"
    @State private var iconError = false
    @State private var changingIcon = false

    var body: some View {
        Form {
            Section("外观") {
                if UIApplication.shared.supportsAlternateIcons {
                    Toggle(isOn: Binding(get: { nightIcon }, set: { enabled in
                        nightIcon = enabled
                        iconError = false
                        changingIcon = true
                        Task { @MainActor in
                            defer {
                                nightIcon = UIApplication.shared.alternateIconName == "NightIcon"
                                changingIcon = false
                            }
                            do {
                                try await UIApplication.shared.setAlternateIconName(enabled ? "NightIcon" : nil)
                            } catch { iconError = true }
                        }
                    })) { SettingsLabel("夜空图标", systemImage: "moon.stars.fill", color: .indigo) }
                    .disabled(changingIcon)
                    if iconError { Text("更换图标失败，请稍后重试。").foregroundStyle(.secondary) }
                }
                Picker(selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0) }
                } label: { SettingsLabel("显示模式", systemImage: "circle.lefthalf.filled", color: .blue) }
            }
            Section("云居") {
                Toggle(isOn: $showRecent) { SettingsLabel("显示最近使用", systemImage: "clock.fill", color: .indigo) }
                Toggle(isOn: Binding(get: { library.snapshot.dockVisible }, set: library.setDockVisible)) {
                    SettingsLabel("显示常用应用", systemImage: "dock.rectangle", color: .orange)
                }
                NavigationLink { HomeSyncSettingsView() } label: { SettingsLabel("云居同步", systemImage: "icloud.fill", color: .cyan) }
                NavigationLink { HomeBackupsView(library: library, accounts: accounts) } label: {
                    SettingsLabel("云居备份", systemImage: "clock.arrow.circlepath", color: .green)
                }
                Button(role: .destructive) { confirmClear = true } label: {
                    SettingsLabel("清空最近使用", systemImage: "trash.fill", color: .red)
                }
                .disabled(library.snapshot.recentIDs.isEmpty)
            }
            Section("寻乐") {
                NavigationLink { GameInteractionSettingsView() } label: {
                    SettingsLabel("游戏交互设置", systemImage: "gamecontroller.fill", color: .indigo)
                }
            }
            Section {
                NavigationLink { BrowsingHistoryView(history: library.browsingHistory) } label: {
                    SettingsLabel("浏览历史", systemImage: "clock.arrow.circlepath", color: .indigo)
                }
                NavigationLink { ApplicationCacheSettingsView(store: runtime.applicationCache) } label: {
                    SettingsLabel("应用下载缓存", systemImage: "internaldrive.fill", color: .gray)
                }
                NavigationLink { LegacyMigrationView(library: library, accounts: accounts) } label: {
                    SettingsLabel("旧版数据导入", systemImage: "square.and.arrow.down.fill", color: .purple)
                }
            }
            Section {
                Toggle(isOn: $screenshotFeedbackEnabled) {
                    SettingsLabel("截屏后显示反馈入口", systemImage: "camera.viewfinder", color: .blue)
                }
                .accessibilityIdentifier("settings.screenshot-feedback")
            } header: {
                Text("反馈")
            } footer: {
                Text("截屏后短暂显示反馈按钮，点按后进入反馈页。不会读取或上传截图。")
            }
        }
        .navigationTitle("设置")
        .onChange(of: scenePhase) { phase in
            if phase == .active && !changingIcon { nightIcon = UIApplication.shared.alternateIconName == "NightIcon" }
        }
        .onChange(of: iconError) { failed in
            if failed { UIAccessibility.post(notification: .announcement, argument: "更换图标失败，请稍后重试。") }
        }
        .confirmationDialog("清空最近使用记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空记录", role: .destructive) { library.clearRecent() }
        } message: { Text("云居里的应用会继续保留。") }
    }
}

struct AboutView: View {
    @Environment(\.openURL) private var openURL

    @State private var website: Website?
    @State private var copyNotice: String?

    private struct Website: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        Form {
            Section {
                Text("云乐坊").font(.title.bold())
                Text("在工坊发现云应用，把喜欢的带回云居。").foregroundStyle(.secondary)
                LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            }
            Section("本版更新") {
                Text("下拉云居搜索应用和开发者，编辑后可撤销上一步。在正在运行列表中可一次结束所有会话。")
            }
            SupportSocialSection { url in
                website = Website(url: url)
            } copyOfficialAccount: { name in
                UIPasteboard.general.string = name
                let notice = "公众号名称已复制，请在微信中搜索“\(name)”。"
                copyNotice = notice
                UIAccessibility.post(notification: .announcement, argument: notice)
            }
            if let copyNotice {
                Section { Text(copyNotice).accessibilityIdentifier("support.notice") }
            }
            SupportAppsSection(currentProductID: "yunlefun") { url in
                openURL(url)
            }
            Section {
                Link("隐私政策", destination: SupportContactLinks.privacy)
                Link("服务条款", destination: SupportContactLinks.terms)
            }
        }
        .navigationTitle("关于")
        .sheet(item: $website) { SafariView(url: $0.url) }
    }
}
