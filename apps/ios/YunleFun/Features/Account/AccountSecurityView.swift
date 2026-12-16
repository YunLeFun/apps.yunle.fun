import AuthenticationServices
import SwiftUI
import YunleSupportUI

private enum SecurityPage: String, CaseIterable, Identifiable {
    case phone = "手机号", email = "邮箱", password = "登录密码", keys = "通行密钥", identities = "第三方账号", devices = "登录设备", grants = "已授权应用", deletion = "注销账号"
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
        case .grants: return "square.grid.2x2"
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
    private struct Center: Identifiable {
        let id: URL
    }
    @State private var center: Center?
    @State private var centerError = false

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
            if securityReady == true {
                Section {
                    row(.devices)
                    row(.grants).accessibilityIdentifier("security.grants")
                }
            }
            Section {
                row(.deletion).accessibilityIdentifier("security.deletion")
            }
            if let notice = accounts.notice { Section { Text(notice).foregroundStyle(.secondary) } }
        }
        .navigationTitle("账号与安全")
        .task(id: user.id) { await loadAvailability() }
        .refreshable { await accounts.restore(); await loadAvailability() }
        .onChange(of: accounts.identityGeneration) { _ in center = nil }
        .sheet(item: $center, onDismiss: { Task { await accounts.restore() } }) { center in
            SafariView(url: center.id).ignoresSafeArea()
        }
        .alert("无法打开账号中心", isPresented: $centerError) {
            Button("好", role: .cancel) {}
        } message: { Text("请刷新账号信息后重试。") }
    }

    private func centerRow(_ page: SecurityPage, title: String) -> some View {
        Button {
            guard let url = page == .password
                ? YunleAuthService.authOrigin.appendingPathComponent("account/security")
                : SettingsGrant.contactCenter(userID: user.id, phone: page == .phone)
            else { centerError = true; return }
            center = Center(id: url)
        } label: {
            HStack {
                SettingsRowLabel(title, systemImage: page.icon, color: .teal).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.right.square").accessibilityHidden(true)
            }
        }
        .accessibilityHint("将在云乐坊账号中心打开")
    }

    private func row(_ page: SecurityPage, value: String? = nil) -> some View {
        NavigationLink {
            SecurityEditor(page: page, user: user, generation: accounts.identityGeneration)
                .id(accounts.identityGeneration)
        } label: {
            LabeledContent {
                if let value { Text(value).multilineTextAlignment(.trailing) }
            } label: {
                if page == .deletion {
                    Label(page.rawValue, systemImage: page.icon).foregroundStyle(.red).tint(.red)
                } else {
                    SettingsRowLabel(page.rawValue, systemImage: page.icon, color: page == .devices ? .indigo : .teal)
                }
            }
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
    @State private var grants: [ApplicationGrants.Entry] = []
    @State private var pendingGrant: ApplicationGrants.Entry?
    @State private var revokedName: String?
    @State private var sessions: SecuritySessions?
    @State private var deletion: DeletionStatus?
    @State private var target = ""
    @State private var challenge: String?
    @State private var code = ""
    @State private var retryAfter = Date.distantPast
    @State private var retrySeconds = 0
    @FocusState private var editing: Bool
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
                case .grants: grantForm(service)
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
            if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                    if service != nil { Button("重新验证") { authorize() } }
                }
            }
        }
        .disabled(busy)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if busy { ProgressView().accessibilityLabel("正在处理") }
            }
            ToolbarItemGroup(placement: .keyboard) {
                if editing {
                    Spacer()
                    Button("完成") { editing = false }
                }
            }
        }
        .onChange(of: error) { if let message = $0 { UIAccessibility.post(notification: .announcement, argument: message) } }
        .onChange(of: success) { if let message = $0 { UIAccessibility.post(notification: .announcement, argument: message) } }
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
        editing = false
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
            case .grants:
                pendingGrant = nil
                revokedName = nil
                try await loadGrants(api)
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
                .focused($editing)
                .disabled(challenge != nil)
            if challenge != nil {
                Button("修改" + page.rawValue) { challenge = nil; code = "" }
                TextField("6 位验证码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode).focused($editing)
            }
            Button(retrySeconds > 0 ? "\(retrySeconds) 秒后可重发" : (challenge == nil ? "发送验证码" : "重新发送")) {
                perform {
                    let result: ContactChallenge = try await api.call(.begin, ["channel": channel, "target": target.trimmed])
                    try checkIdentity()
                    challenge = result.id
                    code = ""
                    retrySeconds = 60
                    retryAfter = Date().addingTimeInterval(60)
                }
            }
            .disabled(retrySeconds > 0 || target.trimmed.isEmpty)
            .task(id: retryAfter) {
                while !Task.isCancelled {
                    retrySeconds = max(0, Int(ceil(retryAfter.timeIntervalSinceNow)))
                    guard retrySeconds > 0 else { return }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            if let challenge {
                Button("确认绑定") {
                    perform {
                        try await api.submit(.verify, ["channel": channel, "id": challenge, "code": code.trimmed])
                        try checkIdentity()
                        clearSecrets()
                        success = page.rawValue + "已更新。换绑后可能需要重新登录。"
                        await accounts.restore()
                    }
                }
                .disabled(code.trimmed.range(of: #"^[0-9]{6}\z"#, options: .regularExpression) == nil)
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
                }.disabled(keyName.trimmed.isEmpty || keyName.trimmed.utf16.count > 64)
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
                        LabeledContent {
                            if linked { Text("解除绑定").foregroundStyle(.red) }
                            else if available { Text("绑定").foregroundStyle(.tint) }
                        } label: {
                            Text(provider == "apple" ? "Apple" : "微信").foregroundStyle(.primary)
                            Text(linked ? "已绑定" : (available ? "未绑定" : "暂不可用"))
                        }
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

    private func loadGrants(_ api: AccountSecurityService) async throws {
        let response: ApplicationGrants = try await api.call(.grants)
        try checkIdentity()
        grants = response.grants
    }

    @ViewBuilder private func grantForm(_ api: AccountSecurityService) -> some View {
        Section {
            AccountIdentityLabel(user: user)
            if let revokedName {
                Label("已撤销“" + revokedName + "”的授权", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            }
            if grants.isEmpty { Text("暂无已授权的网页应用").foregroundStyle(.secondary) }
            Button("刷新列表") { perform { try await loadGrants(api) } }
        } footer: {
            Text("这里显示使用云乐坊账号登录的云乐网盘、云栈和云居。")
        }
        ForEach(grants) { item in
            Section {
                ForEach(item.permissions, id: \.self) { permission in
                    Label(permission, systemImage: "checkmark")
                }
                Button("撤销授权", role: .destructive) { pendingGrant = item }
                    .accessibilityLabel("撤销" + item.name + "的授权")
            } header: { Text(item.name) }
        }
        .alert(item: $pendingGrant) { item in
            Alert(title: Text("撤销“" + item.name + "”的授权？"),
                  message: Text("下次登录需重新授权。现有站点会话可能继续有效，若要立即退出，请在该应用中退出登录。"),
                  primaryButton: .destructive(Text("撤销授权")) {
                      perform {
                          try await api.submit(.revokeGrant, ["clientId": item.clientId])
                          try checkIdentity()
                          grants.removeAll { $0.id == item.id }
                          revokedName = item.name
                          UIAccessibility.post(notification: .announcement, argument: "已撤销" + item.name + "的授权")
                      }
                  }, secondaryButton: .cancel(Text("取消")))
        }
    }

    @ViewBuilder private func deviceForm(_ api: AccountSecurityService) -> some View {
        Section {
            Button("退出其他登录会话", role: .destructive) { confirm = true }
                .disabled(sessions?.sessions.contains(where: { !$0.current }) != true)
        } footer: {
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
        Section("最近 100 个有效会话") {
            ForEach(Array((sessions?.sessions ?? []).enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.current ? "本次安全验证" : (item.userAgent?.nilIfEmpty ?? "未知设备")).lineLimit(3)
                    if let date = item.loginDate {
                        Text(date.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private func deletionForm(_ api: AccountSecurityService) -> some View {
        if let deletion {
            Section { AccountIdentityLabel(user: user) }
            switch deletion.phase {
            case .available:
                Section {
                    Text("注销会影响使用此账号的所有云乐坊服务。请先备份数据，注销完成后无法恢复。")
                    TextField("输入“注销账号”以确认", text: $confirmation)
                        .autocorrectionDisabled()
                        .focused($editing)
                        .submitLabel(.done)
                } header: { Text("注销前请确认") }
                Section {
                    Button("申请注销", role: .destructive) { editing = false; confirm = true }
                        .disabled(confirmation.trimmed != "注销账号")
                }
                .confirmationDialog("确定申请注销此账号？", isPresented: $confirm, titleVisibility: .visible) {
                    Button("提交注销申请", role: .destructive) { changeDeletion(api, cancel: false) }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("注销完成后，无法恢复「\(user.displayName)」在云乐坊的账号和数据。")
                }
            case .pending(let date):
                Section {
                    Label("已提交注销申请", systemImage: "checkmark.circle")
                    LabeledContent("预计注销", value: date.formatted())
                    Button("撤销注销申请") { changeDeletion(api, cancel: true) }
                } footer: { Text("如需保留账号，请在预计注销时间前回到此页撤销申请。") }
            case .processing:
                Text("注销申请正在处理，已无法撤销。")
            case .completed:
                Text("账号已注销。")
            case .attention:
                Text("注销申请需要进一步处理，请前往「我的」中的「反馈与建议」联系支持。")
            case .unknown:
                Text("暂时无法确认注销状态。")
                Button("重新验证并查询") { authorize() }
            }
            if deletion.phase != .available { Button("完成") { dismiss() } }
        }
    }

    private func changeDeletion(_ api: AccountSecurityService, cancel: Bool) {
        perform {
            clearSecrets()
            do {
                let result: DeletionStatus = try await api.call(cancel ? .cancelDeletion : .requestDeletion)
                try checkIdentity()
                deletion = result
                if cancel && result.phase == .available {
                    success = "注销申请已撤销。"
                } else if !cancel && result.phase == .available {
                    error = "未能确认注销申请，请重新验证并查询状态。"
                } else if case .pending = result.phase {
                    if cancel { error = "注销申请仍在等待处理，请重新验证并查询状态。" }
                    else { UIAccessibility.post(notification: .announcement, argument: "已提交注销申请") }
                }
            } catch {
                // A lost response may hide a successful write. Read the status before offering another write.
                service = nil
                deletion = nil
                throw error
            }
        }
    }
}
