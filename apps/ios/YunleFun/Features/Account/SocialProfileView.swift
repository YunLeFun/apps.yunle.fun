import SwiftUI

struct AddFriendView: View {
    @EnvironmentObject private var accounts: AccountStore
    @State private var input = ""
    @State private var scanning = false

    var body: some View {
        Form {
            Section {
                Button { scanning = true } label: {
                    Label("扫码添加好友", systemImage: "qrcode.viewfinder")
                }.accessibilityIdentifier("friends.scan")
                if let user = accounts.user, user.isUsable, UserLink.valid(user.id) {
                    NavigationLink { PersonalCodeView(user: user) } label: {
                        Label("我的二维码", systemImage: "qrcode")
                    }
                }
            }
            Section {
                TextField("用户名、用户 ID 或主页链接", text: $input)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("friends.input")
                if let key = UserLink.identifier(input) {
                    NavigationLink { SocialProfileView(identifier: key) } label: {
                        Label("查看个人主页", systemImage: "person.crop.circle")
                    }.accessibilityIdentifier("friends.lookup")
                } else if !input.isEmpty {
                    Text("请检查用户名、用户 ID 或云乐坊个人主页链接。").foregroundStyle(.secondary)
                }
            } header: { Text("查找用户") }
              footer: { Text("互相关注后成为好友，可以互相发送房间邀请。") }
        }
        .navigationTitle("添加好友").navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $scanning) { QRScannerView(purpose: .friend) }
    }
}

struct PersonalCodeView: View {
    let user: AccountUser
    @State private var code: UIImage?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ProfileAvatar(user: user, size: 68)
                Text(user.displayName).font(.title2.bold())
                if let code {
                    let image = Image(uiImage: code)
                    image.resizable().interpolation(.none).scaledToFit().frame(maxWidth: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 18)).accessibilityLabel("个人二维码")
                        .recognizeQR(code)
                    Text("用云乐坊扫一扫，查看我的公开主页").font(.subheadline).foregroundStyle(.secondary)
                    ShareLink(item: image, preview: SharePreview("云乐坊个人二维码", image: image)) {
                        Label("分享二维码", systemImage: "square.and.arrow.up")
                    }.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                }
                ShareLink(item: UserLink.url(user.id)) { Label("分享主页链接", systemImage: "link") }
            }.multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity)
        }
        .navigationTitle("我的二维码").navigationBarTitleDisplayMode(.inline)
        .task(id: user.id) { code = try? ApplicationShareQRCode.image(payload: UserLink.url(user.id).absoluteString) }
    }
}

struct SocialProfileView: View {
    let identifier: String
    @EnvironmentObject private var accounts: AccountStore
    @State private var profile: PublicAccountProfile?
    @State private var relation: FriendRelation?
    @State private var message: String?
    @State private var busy = false
    @State private var login = false
    @State private var unfollow = false
    @State private var retry = 0
    private let service = RoomInviteService()

    var body: some View {
        List {
            if let profile {
                Section {
                    VStack(spacing: 10) {
                        ProfileAvatar(user: AccountUser(id: profile.userId, name: profile.nickname, picture: profile.avatar), size: 76)
                        Text(profile.nickname ?? "云乐坊用户").font(.title2.bold())
                        Text(profile.login.map { "@" + $0 } ?? profile.userId)
                            .foregroundStyle(.secondary).textSelection(.enabled)
                        if let bio = profile.description, !bio.isEmpty { Text(bio) }
                    }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 16)
                }
                Section {
                    if accounts.user?.isUsable != true {
                        Button("登录后关注") { login = true }
                    } else if profile.userId != accounts.user?.id {
                        if let relation {
                            Button {
                                if relation.isFollowing { unfollow = true }
                                else { Task { await update(profile, following: true) } }
                            } label: {
                                Label(relation.isFriend ? "互为好友" : relation.isFollowing ? "已关注" : relation.isFollowedBy ? "回关" : "关注",
                                      systemImage: relation.isFollowing ? "person.crop.circle.badge.checkmark" : "person.badge.plus")
                            }
                            .disabled(busy)
                            .accessibilityHint(relation.isFollowing ? "轻点可取消关注" : "互相关注后成为好友")
                            .confirmationDialog("取消关注这位用户？", isPresented: $unfollow, titleVisibility: .visible) {
                                Button("取消关注", role: .destructive) { Task { await update(profile, following: false) } }
                            }
                        }
                        if busy { ProgressView("正在更新关注状态") }
                    }
                    ShareLink(item: UserLink.url(profile.userId)) { Label("分享主页", systemImage: "square.and.arrow.up") }
                } footer: {
                    if profile.userId != accounts.user?.id { Text("互相关注后即可互相邀请加入房间。") }
                }
            }
            if let message {
                Section {
                    Text(message).foregroundStyle(.secondary)
                    Button("重试") { retry += 1 }
                }
            }
        }
        .loadingOverlay(profile == nil && message == nil, label: "正在读取公开资料")
        .navigationTitle("个人主页").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $login) { LoginView() }
        .task(id: "\(accounts.identityGeneration)-\(identifier)-\(retry)") {
            relation = nil; profile = nil; message = nil; busy = false; unfollow = false
            do {
                let result = try await service.publicUser(identifier)
                try Task.checkCancellation()
                guard let result else { message = "未找到用户，请检查用户名或用户 ID。"; return }
                profile = result
                if let user = accounts.user, user.isUsable, result.userId != user.id {
                    await update(result, following: nil)
                }
            } catch { if !Task.isCancelled { message = "暂时无法读取公开资料，请稍后重试。" } }
        }
    }

    @MainActor private func update(_ user: PublicAccountProfile, following: Bool?) async {
        guard !busy, profile?.userId == user.userId else { return }
        busy = true
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let boundary = access.boundary
        defer { if access.isCurrent(boundary) { busy = false } }
        do {
            if let following {
                try await access.perform(boundary: boundary) { identity in
                    try await service.setFollowing(following, id: user.userId, identity: identity)
                }
                accounts.friendDirectory.invalidate()
            }
            relation = try await access.perform(boundary: boundary) { identity in
                try await service.relation(to: user.userId, identity: identity)
            }
            message = nil
        } catch {
            if access.isCurrent(boundary), !Task.isCancelled {
                relation = nil
                message = "暂时无法确认关注状态，请重试。"
            }
        }
    }
}
