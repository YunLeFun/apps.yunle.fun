import AuthenticationServices
import SwiftUI

private enum SecurityPage: String, CaseIterable, Identifiable {
    case phone = "手机号", email = "邮箱", password = "登录密码", keys = "通行密钥", identities = "第三方账号", devices = "登录设备", deletion = "注销账号"
    var id: Self { self }
    var grant: SettingsGrant {
        switch self {
        case .phone, .email: return .contacts
        case .deletion: return .deletion
        default: return .security
        }
    }
    var icon: String {
        switch self {
        case .phone: return "phone"
        case .email: return "envelope"
        case .password: return "lock"
        case .keys: return "person.badge.key"
        case .identities: return "link"
        case .devices: return "desktopcomputer"
        case .deletion: return "person.crop.circle.badge.minus"
        }
    }
}

struct AccountSecurityView: View {
    let user: AccountUser
    @EnvironmentObject private var accounts: AccountStore

    @State private var contactsReady: Bool?
    @State private var securityReady: Bool?
    @State private var failed = false
    @State private var center: SecurityPage?

    private func loadAvailability() async {
        failed = false
        let session = YunleAuthService().session
        async let contacts = try? SettingsGrant.contacts.registered(session: session)
        async let security = try? SettingsGrant.security.registered(session: session)
        let result = await (contacts, security)
        guard !Task.isCancelled else { return }
        contactsReady = result.0
        securityReady = result.1
        failed = contactsReady == nil || securityReady == nil
    }

    var body: some View {
        Form {
            Section { AccountIdentityLabel(user: user) }
            Section {
                if let contactsReady {
                    if contactsReady {
                        row(.phone, value: user.phoneNumber?.nilIfEmpty ?? "去绑定")
                        row(.email, value: user.email?.nilIfEmpty ?? "去绑定")
                    } else {
                        centerRow(.phone, title: "管理手机号")
                        centerRow(.email, title: "管理邮箱")
                    }
                }
                if let securityReady {
                    if securityReady {
                        row(.password)
                        row(.keys)
                        row(.identities)
                    } else {
                        centerRow(.password, title: "密码与通行密钥")
                    }
                }
                if failed {
                    Button("重新检查登录方式") { Task { await loadAvailability() } }
                } else if contactsReady == nil || securityReady == nil {
                    LoadingPlaceholder(label: "正在检查登录方式")
                }
            } header: { Text("登录方式") } footer: {
                if contactsReady == false || securityReady == false {
                    Text("标有外链图标的操作将在云乐坊账号中心完成。请核对登录账号。")
                } else {
                    Text("敏感操作需通过系统授权窗口确认当前账号。")
                }
            }
            if securityReady == true { Section { row(.devices) } }
            Section { row(.deletion) }
            if let notice = accounts.notice { Section { Text(notice).foregroundStyle(.secondary) } }
        }
        .navigationTitle("账号与安全")
        .task(id: user.id) { await loadAvailability() }
        .refreshable { await accounts.restore(); await loadAvailability() }
        .onChange(of: accounts.identityGeneration) { _ in center = nil }
        .sheet(item: $center, onDismiss: { Task { await accounts.restore() } }) { page in
            if let url = page == .password
                ? YunleAuthService.authOrigin.appendingPathComponent("account/security")
                : SettingsGrant.contactCenter(userID: user.id, phone: page == .phone) {
                SafariView(url: url).ignoresSafeArea()
            }
        }
    }

    private func centerRow(_ page: SecurityPage, title: String) -> some View {
        Button { center = page } label: {
            HStack {
                Label(title, systemImage: page.icon).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.right.square").accessibilityLabel("云乐坊账号中心")
            }
        }
    }

    private func row(_ page: SecurityPage, value: String? = nil) -> some View {
        NavigationLink {
            SecurityEditor(page: page, user: user, generation: accounts.identityGeneration)
                .id(accounts.identityGeneration)
        } label: {
            LabeledContent {
                if let value { Text(value).multilineTextAlignment(.trailing) }
            } label: { Label(page.rawValue, systemImage: page.icon) }
        }
    }
}

private struct SecurityEditor: View {
    let page: SecurityPage
    let user: AccountUser
    let generation: UUID
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var service: AccountSecurityService?
    @State private var snapshot: SecuritySnapshot?
    @State private var identities: IdentityStatus?
    @State private var unlinkProvider = ""
    @State private var sessions: SecuritySessions?
    @State private var deletion: DeletionStatus?
    @State private var target = ""
    @State private var challenge: String?
    @State private var code = ""
    @State private var retryAfter = Date.distantPast
    @State private var oldPassword = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var revoke = false
    @State private var removeKey: SecuritySnapshot.Key?
    @State private var renameKey: SecuritySnapshot.Key?
    @State private var keyName = ""
    @State private var confirm = false
    @State private var busy = false
    @State private var error: String?
    @State private var success: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        Form {
            if let success {
                Section { Label(success, systemImage: "checkmark.circle").foregroundStyle(.green) }
                Button("完成") { dismiss() }
            } else if let service {
                switch page {
                case .phone, .email: contactForm(service)
                case .password: passwordForm(service)
                case .keys: passkeyForm(service)
                case .identities: identityForm(service)
                case .devices: deviceForm(service)
                case .deletion: deletionForm(service)
                }
            } else {
                Section {
                    AccountIdentityLabel(user: user)
                    Button { authorize() } label: { Label("验证身份并继续", systemImage: "lock.shield") }
                } footer: {
                    Text("请在系统授权窗口登录上方账号。验证完成后，将返回这里管理" + (page == .deletion ? "注销申请。" : page.rawValue + "。"))
                }
            }
            if busy { ProgressView("正在处理…") }
            if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                    if service != nil { Button("重新验证") { authorize() } }
                }
            }
        }
        .disabled(busy)
        .navigationTitle(page.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { operation?.cancel(); service = nil; clearSecrets() }
    }

    private func clearSecrets() {
        password = ""; confirmation = ""; oldPassword = ""; code = ""; challenge = nil
    }

    private func checkIdentity() throws {
        try Task.checkCancellation()
        guard accounts.user?.id == user.id, accounts.identityGeneration == generation else { throw AccountError.sessionChanged }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        operation = Task { @MainActor in
            defer { busy = false }
            do {
                try checkIdentity()
                try await action()
            } catch is CancellationError { return }
            catch let issue as SecurityIssue { error = issue.message }
            catch let issue as ASAuthorizationError {
                error = issue.code == .canceled ? "已取消授权。" : "系统授权失败，请检查 Apple 账号和钥匙串设置。"
            } catch { self.error = AccountError.message(for: error) }
        }
    }

    private func authorize() {
        perform {
            clearSecrets()
            service = nil
            let api = try await AccountSecurityService.authorize(page.grant, for: user.id)
            try checkIdentity()
            switch page {
            case .password, .keys: snapshot = try await api.call(.status)
            case .identities: identities = try await api.call(.identities)
            case .devices: sessions = try await api.call(.sessions)
            case .deletion: deletion = try await api.call(.deletionStatus)
            default: break
            }
            try checkIdentity()
            service = api
        }
    }

    private var channel: String { page == .phone ? "phone" : "email" }

    private func contactForm(_ api: AccountSecurityService) -> some View {
        Section {
            TextField(page == .phone ? "中国大陆手机号" : "邮箱地址", text: $target)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .keyboardType(page == .phone ? .phonePad : .emailAddress)
                .textContentType(page == .phone ? .telephoneNumber : .emailAddress)
                .disabled(challenge != nil)
            if challenge != nil {
                Button("修改" + page.rawValue) { challenge = nil; code = "" }
                TextField("6 位验证码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = max(0, Int(ceil(retryAfter.timeIntervalSince(context.date))))
                Button(seconds > 0 ? "\(seconds) 秒后可重发" : (challenge == nil ? "发送验证码" : "重新发送")) {
                    perform {
                        let result: ContactChallenge = try await api.call(.begin, ["channel": channel, "target": target.trimmed])
                        challenge = result.id
                        code = ""
                        retryAfter = Date().addingTimeInterval(60)
                    }
                }
                .disabled(seconds > 0 || target.trimmed.isEmpty)
            }
            if let challenge {
                Button("确认绑定") {
                    perform {
                        try await api.submit(.verify, ["channel": channel, "id": challenge, "code": code])
                        try checkIdentity()
                        clearSecrets()
                        success = page.rawValue + "已更新。换绑后可能需要重新登录。"
                        await accounts.restore()
                    }
                }
                .disabled(code.range(of: #"^[0-9]{6}\z"#, options: .regularExpression) == nil)
            }
        } header: { Text("新" + page.rawValue) } footer: { Text("更换已绑定的联系方式后，其他登录会话将退出。") }
    }

    @ViewBuilder private func passwordForm(_ api: AccountSecurityService) -> some View {
        if let snapshot, snapshot.passwordEnabled {
            Section {
                if snapshot.hasPassword {
                    SecureField("原密码", text: $oldPassword).textContentType(.password)
                }
                SecureField("新密码", text: $password).textContentType(.newPassword)
                SecureField("再次输入新密码", text: $confirmation).textContentType(.newPassword)
                if snapshot.hasPassword { Toggle("同时退出其他登录会话", isOn: $revoke) }
            } footer: {
                Text(!confirmation.isEmpty && password != confirmation ? "两次输入的密码不一致。" : "使用 12–128 位密码，避免包含手机号或邮箱。")
            }
            Button(snapshot.hasPassword ? "修改密码" : "设置密码") {
                perform {
                    if snapshot.hasPassword {
                        try await api.submit(.changePassword, ["currentPassword": oldPassword, "newPassword": password, "revokeOtherSessions": revoke])
                    } else {
                        try await api.submit(.setPassword, ["newPassword": password])
                    }
                    clearSecrets()
                    success = revoke ? "密码已更新，请重新登录。" : "密码已更新。"
                    if revoke { await accounts.restore() }
                }
            }
            .disabled(!(12...128).contains(password.utf16.count) || password != confirmation || (snapshot.hasPassword && oldPassword.isEmpty))
        } else { Text("此账号暂未开放密码登录。") }
    }

    @ViewBuilder private func passkeyForm(_ api: AccountSecurityService) -> some View {
        if let snapshot, snapshot.passkeyEnabled {
            Section {
                ForEach(snapshot.passkeys) { key in
                    HStack {
                        Label(key.name, systemImage: "key")
                        Spacer()
                        Menu {
                            Button("重命名") { renameKey = key; keyName = key.name }
                            Button("删除", role: .destructive) { removeKey = key }.disabled(!snapshot.canDeletePasskey)
                        } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("管理" + key.name) }
                    }
                }
                Button("添加通行密钥") {
                    perform {
                        let options: PasskeyOptions = try await api.call(.options)
                        try checkIdentity()
                        let response = try await credentialRequest().enroll(options)
                        try checkIdentity()
                        try await api.submit(.register, ["response": response, "name": "iCloud 钥匙串"])
                        self.snapshot = try await api.call(.status)
                    }
                }
            } footer: { if !snapshot.canDeletePasskey { Text("请保留至少一种可用的登录方式。") } }
            .alert("重命名通行密钥", isPresented: Binding(get: { renameKey != nil }, set: { if !$0 { renameKey = nil } }), presenting: renameKey) { key in
                TextField("名称", text: $keyName)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    perform {
                        try await api.submit(.rename, ["id": key.id, "name": keyName.trimmed])
                        self.snapshot = try await api.call(.status)
                    }
                }.disabled(keyName.trimmed.isEmpty || keyName.utf16.count > 64)
            }
            .confirmationDialog("删除通行密钥？", isPresented: Binding(get: { removeKey != nil }, set: { if !$0 { removeKey = nil } }), titleVisibility: .visible, presenting: removeKey) { key in
                Button("删除" + key.name, role: .destructive) {
                    perform {
                        try await api.submit(.remove, ["id": key.id])
                        self.snapshot = try await api.call(.status)
                    }
                }
            }
        } else { Text("此账号暂未开放通行密钥。") }
    }

    private func credentialRequest() throws -> NativeCredentialRequest {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else { throw AccountError.unavailable }
        return NativeCredentialRequest(window: window)
    }

    @ViewBuilder private func identityForm(_ api: AccountSecurityService) -> some View {
        if let identities {
            Section {
                ForEach(["apple", "wechat"], id: \.self) { provider in
                    let linked = identities.linked.contains(provider)
                    let supported = provider == "wechat" ? WeChatAuthorization.shared.isAvailable
                        : Bundle.main.bundleIdentifier == "fun.yunle.apps" && Bundle.main.object(forInfoDictionaryKey: "YunleAppleLink") as? String == "YES"
                    let available = identities.enabled.contains(provider) && supported
                    Button {
                        if linked {
                            unlinkProvider = provider
                            confirm = true
                        } else {
                            perform {
                                let proof: String
                                if provider == "apple" {
                                    let challenge: AppleChallenge = try await api.call(.nonce)
                                    try checkIdentity()
                                    proof = try await credentialRequest().appleIdentity(nonce: challenge.nonce)
                                } else {
                                    proof = try await WeChatAuthorization.shared.authorize()
                                }
                                try checkIdentity()
                                try await api.submit(.link, ["provider": provider, "proof": proof])
                                self.identities = try await api.call(.identities)
                            }
                        }
                    } label: {
                        LabeledContent(provider == "apple" ? "Apple" : "微信", value: linked ? "解除绑定" : (available ? "绑定" : "暂不可用"))
                    }.disabled(!linked && !available)
                }
            } footer: { Text("关联第三方身份不会合并账号。请保留手机号、邮箱或通行密钥等登录方式。") }
            .confirmationDialog("确认解除与" + (unlinkProvider == "apple" ? " Apple " : "微信") + "的绑定？", isPresented: $confirm, titleVisibility: .visible) {
                Button("解除绑定", role: .destructive) {
                    perform {
                        try await api.submit(.unlink, ["provider": unlinkProvider])
                        self.identities = try await api.call(.identities)
                    }
                }
            }
        }
    }

    private func deviceForm(_ api: AccountSecurityService) -> some View {
        Section {
            ForEach(Array((sessions?.sessions ?? []).enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.current ? "本次安全验证" : (item.userAgent?.nilIfEmpty ?? "未知设备")).lineLimit(3)
                    if let date = try? Date(item.createdAt, strategy: .iso8601.time(includingFractionalSeconds: true)) {
                        Text(date.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Button("退出其他登录会话", role: .destructive) { confirm = true }
                .disabled(sessions?.sessions.contains(where: { !$0.current }) != true)
        } header: { Text("最近 100 个有效会话") } footer: {
            Text("同一设备可能有多个会话。退出后仅保留本次安全验证，当前 App 也可能需要重新登录。")
        }
        .confirmationDialog("退出其他所有登录会话？", isPresented: $confirm, titleVisibility: .visible) {
            Button("确认退出", role: .destructive) {
                perform {
                    try await api.submit(.revoke, ["revokeOthers": true])
                    success = "其他登录会话已退出。"
                    await accounts.restore()
                }
            }
        }
    }

    @ViewBuilder private func deletionForm(_ api: AccountSecurityService) -> some View {
        if let deletion {
            Section {
                Text(user.displayName)
                if let scheduled = deletion.scheduledAt {
                    LabeledContent("预计注销", value: Date(timeIntervalSince1970: scheduled / 1000).formatted())
                }
                if deletion.canCancel {
                    Button("撤销注销申请") {
                        perform {
                            self.deletion = try await api.call(.cancelDeletion)
                            success = "注销申请已撤销。"
                        }
                    }
                } else if deletion.status == "none" {
                    Text("注销将影响所有使用此账号的云乐坊服务。请先备份数据，注销完成后无法恢复。")
                    TextField("输入“注销账号”以确认", text: $confirmation)
                    Button("申请注销", role: .destructive) { confirm = true }.disabled(confirmation != "注销账号")
                } else { Text(deletion.status == "attention_required" ? "注销申请需要进一步处理，请联系支持。" : "账号已进入注销流程。") }
            }
            .confirmationDialog("确定申请注销此账号？", isPresented: $confirm, titleVisibility: .visible) {
                Button("提交注销申请", role: .destructive) {
                    perform { self.deletion = try await api.call(.requestDeletion) }
                }
            }
        }
    }
}
