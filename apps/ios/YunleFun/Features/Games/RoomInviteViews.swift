import Photos
import SwiftUI

struct RoomInviteCard: View {
    let gameName: String
    let inviterName: String
    let hasReplied: Bool
    let replyLater: (() async throws -> Void)?
    let join: () -> Void

    @State private var isReplying = false
    @State private var replied = false
    @State private var replyError: String?

    init(gameName: String, inviterName: String, hasReplied: Bool = false,
         replyLater: (() async throws -> Void)? = nil, join: @escaping () -> Void) {
        self.gameName = gameName
        self.inviterName = inviterName
        self.hasReplied = hasReplied
        self.replyLater = replyLater
        self.join = join
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: gameName).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("\(inviterName) 邀请你一起玩").foregroundStyle(.secondary)
            Button(action: join) {
                Text("加入房间").frame(minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("games.invitation.join")
            if replyLater != nil {
                if hasReplied || replied {
                    Text("⏳ 已回复「稍后再玩」").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Button {
                        isReplying = true
                    } label: {
                        Text(isReplying ? "正在回复…" : "⏳ 稍后再玩")
                            .frame(minHeight: 32)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(isReplying ? "正在回复" : "稍后再玩")
                    .accessibilityIdentifier("games.invitation.reply-later")
                    .disabled(isReplying)
                }
            }
            if let replyError {
                Text(replyError).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: isReplying) {
            guard isReplying, let replyLater else { return }
            defer { isReplying = false }
            replyError = nil
            do {
                try await replyLater()
                if !Task.isCancelled { replied = true }
            } catch {
                if !Task.isCancelled { replyError = roomInviteErrorMessage(error) }
            }
        }
    }
}

@MainActor
struct RoomInviteInbox: View {
    @ObservedObject var accounts: AccountStore
    @EnvironmentObject private var games: NativeGameCatalogStore
    @Environment(\.requestGameRoom) private var joinRoom
    @EnvironmentObject private var badges: SocialBadges
    @State private var activity = false
    @State private var joinedProjectID: String?
    @State private var openWebBuild = false
    let service: RoomInviteService

    var body: some View {
        VStack(spacing: 0) {
            Picker("消息类型", selection: $activity) {
                Text(badges.invites ? "游戏邀请 •" : "游戏邀请").tag(false)
                Text(badges.activity ? "关注与奖励 •" : "关注与奖励").tag(true)
            }.pickerStyle(.segmented).padding()
            if activity {
                RoomInviteList(emptyTitle: "暂无新动态", emptyIcon: "bell", fetch: notifications) { (item: SocialNotice, _) in
                    if let actor = item.actor {
                        NavigationLink { SocialProfileView(identifier: actor.userId) } label: {
                            HStack(spacing: 12) {
                                FriendAvatar(friend: actor, size: 36, service: service)
                                Text("\(actor.displayName) 关注了你")
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 2)
                        }
                    } else {
                        Label(item.reward?.rewardName ?? "收到奖励", systemImage: "gift")
                    }
                }
            } else {
                invitations
            }
        }
        .navigationTitle("消息")
        .toolbar {
            NavigationLink { InviteAlertSettings() } label: { Label("邀请提醒", systemImage: "bell") }
        }
        .navigationDestination(isPresented: $openWebBuild) {
            if let joinedProjectID { WebBuildEditorView(projectID: joinedProjectID) }
        }
    }

    private var invitations: some View {
        RoomInviteList(emptyTitle: "还没有邀请", emptyIcon: "tray", fetch: fetch) { (message: RoomInviteMessage, repliesEnabled: Bool) in
            if message.isLaterReply {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: gameName(for: message.roomInviteGameId)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("⏳ \(message.actor.nickname) 回复了「稍后再玩」").foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else if let invite = message.roomInvite, let room = invite.intent {
                RoomInviteCard(gameName: gameName(for: invite.gameId), inviterName: message.actor.nickname,
                               hasReplied: message.hasRepliedLater,
                               replyLater: repliesEnabled ? { try await replyLater(to: message.id) } : nil) {
                    joinRoom?(room)
                }
                .padding(.vertical, 8)
            } else if let invite = message.webBuild {
                WebBuildFriendInviteCard(invite: invite, inviterName: message.actor.nickname) {
                    let access = AccountRequestAccess<PublishingError>(accounts: accounts)
                    let receipt = try await access.perform(boundary: access.boundary) { identity in
                        try await WebBuildService().room(.acceptInvite(message.id, projectID: invite.projectId),
                                                        projectID: nil, identity: identity)
                    }
                    guard let project = receipt.project else { throw PublishingError.invalidResponse }
                    joinedProjectID = project.id
                    openWebBuild = true
                }
                .padding(.vertical, 8)
            }
        }
    }

    private func notifications(skip: Int) async throws -> RoomInvitePage<SocialNotice> {
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let boundary = access.boundary
        let page = try await access.perform(boundary: boundary) { try await service.notices(skip, $0) }
        let ids = page.items.filter { !$0.read }.map(\.id)
        if !ids.isEmpty {
            try? await access.perform(boundary: boundary) { try await service.markRead(ids, $0) }
        }
        if access.isCurrent(boundary) {
            Task { await badges.refresh(accounts, service: service) }
        }
        return page
    }

    private func gameName(for id: String?) -> String {
        id.flatMap { id in games.catalog?.games.first { $0.gameId == id }?.name } ?? "联机房间"
    }

    private func fetch(skip: Int) async throws -> RoomInvitePage<RoomInviteMessage> {
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let page = try await access.perform(boundary: access.boundary) { identity in
            try await service.messages(skip: skip, identity: identity)
        }
        badges.seen(page.items, uid: accounts.user?.id, first: skip == 0)
        return page
    }

    private func replyLater(to id: String) async throws {
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        try await access.perform(boundary: access.boundary) { identity in
            try await service.replyLater(to: id, identity: identity)
        }
    }
}

@MainActor
struct RoomInvitationCard: View {
    let room: NativeGameRoomIntent
    let gameName: String?
    let qr: UIImage

    var body: some View {
        VStack(spacing: 12) {
            Label("云乐坊 · 寻乐", systemImage: "gamecontroller.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.blue)
            Text(gameName ?? "好友房间").font(.title2.bold()).multilineTextAlignment(.center)
            Image(uiImage: qr).resizable().interpolation(.none).scaledToFit()
                .frame(maxWidth: 224).clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel("房间二维码")
            Text(room.inviteCode).font(.system(.title, design: .monospaced).bold()).tracking(3)
            Text(room.role == .spectator ? "扫码观战" : "扫码加入房间")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(22).frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [Color.blue.opacity(0.12), Color.cyan.opacity(0.04)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    @MainActor func export() -> UIImage? {
        let renderer = ImageRenderer(content: self.frame(width: 340).environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .large))
        renderer.scale = 3
        return renderer.uiImage
    }
}

struct RoomShareView: View {
    let room: NativeGameRoomIntent
    let gameName: String?
    var inviteFriends: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var qr: UIImage?
    @State private var image: UIImage?
    @State private var saving = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let qr {
                        Button {
                            copy(room.inviteCode, message: "已复制房间号")
                        } label: {
                            RoomInvitationCard(room: room, gameName: gameName, qr: qr)
                                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("复制房间号")
                        .accessibilityIdentifier("games.invite.card")
                        .recognizeQR(qr)
                    }
                    if let image {
                        let picture = Image(uiImage: image)
                        ShareLink(item: picture, preview: SharePreview("云乐坊房间邀请", image: picture)) {
                            Label("分享二维码", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                        .accessibilityIdentifier("games.invite.share-qr")
                    }
                    if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                    VStack(spacing: 0) {
                        if let inviteFriends {
                            Button(action: inviteFriends) { action("邀请互关好友", "person.2") }
                            Divider()
                        }
                        Button { copy(room.inviteCode, message: "已复制房间号") } label: { action("复制房间号", "number") }
                        Divider()
                        Button { copy(room.url.absoluteString, message: "已复制邀请链接") } label: { action("复制链接", "link") }
                        Divider()
                        ShareLink(item: room.url) { action("分享邀请链接", "square.and.arrow.up") }
                        if let image {
                            Divider()
                            Button { Task { await save(image) } } label: {
                                action(saving ? "正在保存…" : "保存二维码到相册", "square.and.arrow.down")
                            }.disabled(saving)
                        }
                    }
                    .padding(.horizontal, 18)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
                }.frame(maxWidth: 400).padding(20).frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("邀请好友").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task(id: room) {
                qr = try? ApplicationShareQRCode.image(payload: room.url.absoluteString)
                if let qr { image = RoomInvitationCard(room: room, gameName: gameName, qr: qr).export() }
                if image == nil { notice = "二维码生成失败，请分享邀请链接。" }
            }
        }
    }

    private func action(_ title: String, _ icon: String) -> some View {
        Label(title, systemImage: icon).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .contentShape(Rectangle())
    }

    private func copy(_ value: String, message: String) {
        UIPasteboard.general.string = value
        notice = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    @MainActor private func save(_ image: UIImage) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            notice = "请在设置中允许添加照片，或使用「分享二维码」。"
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            notice = "已保存到相册"
        } catch { notice = "保存失败，请稍后重试。" }
    }
}

struct RoomInvitePicker: View {
    @ObservedObject var accounts: AccountStore
    let service: RoomInviteService
    let room: NativeGameRoomIntent
    let gameName: String?
    let currentRoom: () -> NativeGameRoomIntent?
    @State private var showFriends = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        RoomShareView(room: room, gameName: gameName) {
            if currentRoom() == room { showFriends = true } else { dismiss() }
        }
        .onChange(of: accounts.identityGeneration) { _ in dismiss() }
        .sheet(isPresented: $showFriends) {
            MutualFriendInvitePicker(accounts: accounts, service: service) { friend, identity in
                guard currentRoom() == room else { throw RoomInviteError.roomUnavailable }
                try await service.send(room: room, to: friend, identity: identity)
            }
        }
    }
}

@MainActor
struct MutualFriendInvitePicker: View {
    @ObservedObject var accounts: AccountStore
    let service: RoomInviteService
    var sendIdentifier = "games.invite.send"
    let send: (RoomInviteFriend, AuthorizedAccount) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var sending: RoomInviteFriend?
    @State private var sent: Set<String> = []
    @State private var sendError: String?

    var body: some View {
        NavigationStack {
            RoomInviteList(emptyTitle: "还没有互关好友", emptyIcon: "person.2", fetch: fetch,
                           actionError: sendError) { (friend: RoomInviteFriend, _: Bool) in
                HStack(spacing: 12) {
                    FriendAvatar(friend: friend, size: 40, service: service)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: friend.displayName)
                            .font(.body.weight(.medium))
                        if let login = friend.normalizedLogin {
                            Text("@\(login)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if sent.contains(friend.id) {
                        Text("已发送")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if sending?.id == friend.id {
                        ProgressView().accessibilityLabel("正在发送")
                    } else {
                        Button("发送") { sending = friend }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .buttonBorderShape(.capsule)
                            .disabled(sending != nil)
                            .accessibilityLabel("发送邀请给\(friend.displayName)")
                            .accessibilityIdentifier(sendIdentifier)
                    }
                }
                .padding(.vertical, 2)
            }
            .navigationTitle("邀请好友")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
        .task(id: sending?.id) {
            guard let friend = sending else { return }
            defer { sending = nil }
            sendError = nil
            let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
            do {
                try await access.perform(boundary: access.boundary) { identity in
                    try await send(friend, identity)
                }
                sent.insert(friend.id)
            } catch {
                if !Task.isCancelled {
                    sendError = (error as? PublishingError)?.message ?? roomInviteErrorMessage(error)
                }
            }
        }
    }

    private func fetch(skip: Int) async throws -> RoomInvitePage<RoomInviteFriend> {
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        return try await access.perform(boundary: access.boundary) { identity in
            try await service.friends(skip: skip, identity: identity)
        }
    }
}

@MainActor
struct RoomInviteList<Item: Identifiable & Decodable, Row: View>: View {
    let emptyTitle: String
    let emptyIcon: String
    let fetch: (Int) async throws -> RoomInvitePage<Item>
    var actionError: String? = nil
    var cache: InvitePageCache<Item>? = nil
    var filter: (Item) -> Bool = { _ in true }
    @ViewBuilder let row: (Item, Bool) -> Row

    @State private var loaded: RoomInvitePage<Item>?
    @State private var loadingSkip: Int?
    @State private var loadError: String?
    @State private var retrySkip = 0

    private var page: RoomInvitePage<Item>? { loaded ?? cache?.page }

    var body: some View {
        let items = page?.items ?? []
        let matches = items.filter(filter)
        List {
            if let actionError { Text(actionError).foregroundStyle(.red) }
            ForEach(matches) { item in row(item, page?.repliesEnabled == true) }
            if !items.isEmpty && matches.isEmpty {
                Text("当前列表没有匹配的用户").foregroundStyle(.secondary)
            }
            if items.isEmpty, page != nil, page?.nextSkip == nil {
                Label(emptyTitle, systemImage: emptyIcon).foregroundStyle(.secondary)
            }
            if let loadError {
                Text(loadError).foregroundStyle(.secondary)
                Button("重试") { Task { await load(skip: retrySkip) } }
            } else if let next = page?.nextSkip, next > 0 {
                Button("加载更多") { Task { await load(skip: next) } }
                    .opacity(loadingSkip == next ? 0 : 1)
                    .disabled(loadingSkip != nil)
                    .overlay { LoadingIndicator(isLoading: loadingSkip == next, label: "正在加载更多") }
            }
        }
        .task {
            if let cache {
                guard !cache.isFresh() else { return }
            } else if loaded != nil { return }
            await load(skip: 0, silent: page != nil)
        }
        .loadingOverlay(loadingSkip == 0, hasContent: page != nil) { await load(skip: 0) }
    }

    private func load(skip: Int, silent: Bool = false) async {
        guard loadingSkip == nil else { return }
        loadingSkip = skip
        loadError = nil
        defer { loadingSkip = nil }
        do {
            let result = try await fetch(skip)
            try Task.checkCancellation()
            if skip == 0 {
                cache?.store(result)
                loaded = result
            } else {
                let items = page?.items ?? []
                let existing = Set(items.map(\.id))
                loaded = RoomInvitePage(items: items + result.items.filter { !existing.contains($0.id) },
                                        nextSkip: result.nextSkip, repliesEnabled: result.repliesEnabled)
            }
        } catch {
            guard !Task.isCancelled, !silent else { return }
            retrySkip = skip
            loadError = roomInviteErrorMessage(error)
        }
    }
}

private func roomInviteErrorMessage(_ error: Error) -> String {
    (error as? RoomInviteError)?.errorDescription ?? AccountError.message(for: error)
}
