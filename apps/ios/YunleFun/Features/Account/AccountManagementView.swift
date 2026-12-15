import SwiftUI

struct AccountManagementView: View {
    @EnvironmentObject private var accounts: AccountStore
    @State private var showLogin = false
    @State private var removal: AccountUser?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                ForEach(accounts.overview.users) { user in
                    Button {
                        guard user.id != accounts.user?.id else { return }
                        run { try await accounts.select(user.id) }
                    } label: {
                        HStack {
                            AccountIdentityLabel(user: user)
                            Spacer()
                            if user.id == accounts.user?.id {
                                Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("当前账号")
                            }
                        }
                    }
                    .tint(.primary)
                    .swipeActions {
                        Button("移除", role: .destructive) { removal = user }
                    }
                    .contextMenu {
                        Button("从此设备移除", role: .destructive) { removal = user }
                    }
                }
                Button { showLogin = true } label: { Label("添加账号", systemImage: "person.badge.plus") }
            } footer: { Text("切换账号会结束正在运行的云应用。每个账号的云居分别保存。") }
            .disabled(busy)
            if let user = accounts.user {
                Section {
                    Button("退出当前账号", role: .destructive) { removal = user }
                        .disabled(busy)
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            if let notice = accounts.notice { Section { Text(notice).foregroundStyle(.secondary) } }
            if busy { ProgressView().accessibilityLabel("正在更新账号") }
        }
        .navigationTitle("账号管理")
        .sheet(isPresented: $showLogin) { LoginView(prefillsLastIdentifier: false) }
        .confirmationDialog("从此设备移除账号？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { user in
            Button("退出并移除", role: .destructive) { run { try await accounts.remove(user.id) } }
        } message: { user in
            Text("将退出 \(user.displayName)，并结束正在运行的云应用。已保存的云居会保留。")
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch { self.error = AccountError.message(for: error) }
        }
    }
}

struct AccountIdentityLabel: View {
    let user: AccountUser
    var avatarSize: CGFloat = 56
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            ProfileAvatar(user: user, size: avatarSize)
            VStack(alignment: .leading, spacing: 4) {
                Text(user.displayName).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                Text(user.detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct AccountProfileView: View {
    @EnvironmentObject private var accounts: AccountStore

    @State private var contact: AccountContact?

    var body: some View {
        Form {
            if let user = accounts.user {
                Section { AccountIdentityLabel(user: user) }
                Section("个人资料") {
                    LabeledContent("昵称", value: user.displayName)
                    if let description = user.description, !description.isEmpty { Text(description) }
                    NavigationLink { ProfileEditView(user: user).id(user.id) } label: { Label("编辑资料", systemImage: "pencil") }
                }
                Section {
                    if user.canSetLogin {
                        NavigationLink { ProfileEditView(user: user).id(user.id) } label: {
                            Label("设置用户名", systemImage: "at")
                        }
                    } else if let username = user.username {
                        LabeledContent("用户名", value: "@\(username)")
                    }
                } footer: {
                    Text(user.canSetLogin ? "用户名仅可设置一次。" : "用户名已固定。想更改显示名称，请编辑昵称。")
                }
                Section {
                    contactRow(.phone, title: "手机号", icon: "phone", value: user.phoneNumber)
                    contactRow(.email, title: "邮箱", icon: "envelope", value: user.email)
                } header: { Text("登录与安全") } footer: {
                    Text("在云乐坊账号中心验证身份后绑定或换绑。换绑后可能需要重新登录。")
                }
                Section {
                    NavigationLink { AccountManagementView() } label: {
                        Label("账号管理", systemImage: "person.2")
                    }
                }
                if let notice = accounts.notice { Section { Text(notice).foregroundStyle(.secondary) } }
            }
        }
        .navigationTitle("个人资料")
        .refreshable { await accounts.restore() }
        .onChange(of: accounts.identityGeneration) { _ in contact = nil }
        .sheet(item: $contact, onDismiss: { Task { await accounts.restore() } }) { channel in
            if let id = accounts.user?.id, let url = channel.settingsURL(userID: id) {
                SafariView(url: url).ignoresSafeArea()
            }
        }
    }

    private func contactRow(_ channel: AccountContact, title: String, icon: String, value: String?) -> some View {
        Button { contact = channel } label: {
            LabeledContent {
                Text(value?.nilIfEmpty ?? "去绑定").multilineTextAlignment(.trailing)
                Image(systemName: "arrow.up.right.square").accessibilityHidden(true)
            } label: {
                Label(title, systemImage: icon).foregroundStyle(.primary)
            }
        }
        .accessibilityHint("在云乐坊账号中心管理" + title)
        .accessibilityIdentifier("profile." + channel.rawValue)
    }
}

private extension AccountUser {
    var canSetLogin: Bool {
        guard let current = username?.nilIfEmpty else { return true }
        return ProfileChanges.temporary(current)
    }
}

private struct ProfileEditView: View {
    let user: AccountUser
    @EnvironmentObject private var accounts: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String
    @State private var login = ""
    @State private var jpeg: Data?
    @State private var loading = false
    @State private var busy = false
    @State private var confirm = false
    @State private var error: String?

    init(user: AccountUser) {
        self.user = user
        _name = State(initialValue: user.name ?? "")
        _description = State(initialValue: user.description ?? "")
    }

    private var changes: ProfileChanges {
        ProfileChanges(nickname: name.trimmed == (user.name ?? "").trimmed ? nil : name.trimmed,
                       description: description.trimmed == (user.description ?? "").trimmed ? nil : description.trimmed,
                       login: user.canSetLogin ? login.trimmed.lowercased().nilIfEmpty : nil)
    }

    private var canSave: Bool {
        let patch = changes
        return !busy && !loading && (jpeg != nil || patch.nickname != nil || patch.description != nil || patch.login != nil)
            && patch.nickname?.isEmpty != true && name.trimmed.utf16.count <= 40 && description.trimmed.utf16.count <= 200
            && (patch.login.map(ProfileChanges.validLogin) ?? true)
    }

    var body: some View {
        Form {
            AvatarPicker(user: user, jpeg: $jpeg, loading: $loading)
            Section {
                TextField("昵称", text: $name).textContentType(.nickname).accessibilityIdentifier("profile.name")
            } header: { Text("昵称") } footer: { counter(name, limit: 40) }
            if user.canSetLogin {
                Section {
                    TextField("设置用户名（可选）", text: $login)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.asciiCapable).accessibilityIdentifier("profile.login")
                } header: { Text("用户名") } footer: {
                    Text("以小写字母开头，可用小写字母、数字、下划线和短横线，共 6–20 位。设置后无法修改。")
                    if let value = changes.login, !ProfileChanges.validLogin(value) {
                        Text("请检查用户名格式，不能使用临时用户名。").foregroundStyle(.red)
                    }
                }
            } else if let username = user.username {
                Section { LabeledContent("用户名", value: "@\(username)") }
            }
            Section {
                TextField("介绍一下自己", text: $description, axis: .vertical).lineLimit(3...8)
                    .accessibilityIdentifier("profile.description")
            } header: { Text("个人简介") } footer: { counter(description, limit: 200) }
        }
        .disabled(busy)
        .navigationTitle("编辑资料").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(busy)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView().accessibilityLabel("正在保存资料") }
                else {
                    Button("保存") {
                        if changes.login != nil { confirm = true } else { save() }
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("profile.save")
                }
            }
        }
        .alert("确定设置用户名 @\(changes.login ?? "")？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("确认并保存") { save() }
        } message: { Text("用户名设置后无法修改。") }
        .alert("保存失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func counter(_ value: String, limit: Int) -> some View {
        let count = value.trimmed.utf16.count
        return Text("\(count) / \(limit)").foregroundStyle(count > limit ? Color.red : Color.secondary)
    }

    private func save() {
        guard canSave else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await accounts.saveProfile(userID: user.id, changes: changes, jpeg: jpeg)
                dismiss()
            } catch { self.error = AccountError.message(for: error) }
        }
    }
}
