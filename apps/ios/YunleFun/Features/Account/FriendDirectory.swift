import SwiftUI
import CryptoKit

@MainActor
final class SocialBadges: ObservableObject {
    @Published private(set) var activity = false
    @Published private(set) var invites = false
    private var uid: String?
    private var request = UUID()
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    var hasUnread: Bool { activity || invites }

    func select(_ id: String?) {
        guard id != uid else { return }
        request = UUID()
        uid = id
        activity = false
        invites = false
    }

    private var key: String {
        "social.seen." + Data(SHA256.hash(data: Data((uid ?? "").utf8))).base64EncodedString()
    }

    func seen(_ items: [RoomInviteMessage], uid: String?, first: Bool) {
        guard let uid, uid == self.uid else { return }
        let ids = items.map(\.id)
        let existing = defaults.stringArray(forKey: key) ?? []
        let new = ids + existing.filter { !ids.contains($0) }
        defaults.set(Array(new.prefix(300)), forKey: key)
        if first { invites = false }
    }

    func refresh(_ accounts: AccountStore, service: RoomInviteService) async {
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let boundary = access.boundary
        guard uid == boundary.uid, uid != nil else { return }
        let token = UUID()
        request = token
        let unread = try? await access.perform(boundary: boundary) { try await service.unread($0) }
        guard request == token, access.isCurrent(boundary), !Task.isCancelled else { return }
        if let unread { activity = unread }
        let page = try? await access.perform(boundary: boundary) { try await service.messages(skip: 0, identity: $0) }
        guard request == token, access.isCurrent(boundary), let page, !Task.isCancelled else { return }
        let seen = Set(defaults.stringArray(forKey: key) ?? [])
        invites = page.items.contains { $0.read != true && !seen.contains($0.id) }
    }
}

struct FriendDirectory: View {
    @EnvironmentObject private var accounts: AccountStore
    @EnvironmentObject private var runtime: NativeWebRuntime
    @Environment(\.requestGameRoom) private var joinRoom
    @State private var group = FriendGroup.mutual
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker("好友分组", selection: $group) {
                ForEach(FriendGroup.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).padding()
            if let identifier = UserLink.identifier(search), !search.isEmpty {
                NavigationLink { SocialProfileView(identifier: identifier) } label: {
                    Label("查找用户「\(identifier)」", systemImage: "magnifyingglass")
                }.padding(.horizontal).frame(minHeight: 44)
            }
            if group == .recent {
                PlaymateList(search: search)
            } else {
                let cache = accounts.friendDirectory.pages(for: group)
                RoomInviteList(emptyTitle: "暂无\(group.title)", emptyIcon: "person.2", fetch: fetch,
                               cache: cache,
                               filter: { (friend: RoomInviteFriend) in
                    search.isEmpty || [friend.nickname, friend.login ?? "", friend.id].contains { $0.localizedStandardContains(search) }
                }) { (friend: RoomInviteFriend, _) in
                    HStack {
                        NavigationLink { SocialProfileView(identifier: friend.id) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(friend.nickname).font(.headline)
                                if let login = friend.login { Text("@\(login)").font(.subheadline).foregroundStyle(.secondary) }
                                if cache.isFresh(), let playing = friend.playing {
                                    Label(playing ? "游戏中" : "在线", systemImage: playing ? "gamecontroller" : "circle.fill")
                                        .font(.caption).foregroundStyle(.green)
                                }
                            }
                        }
                        if cache.isFresh(), let code = friend.inviteCode, NativeGameRoomIntent.validCode(code),
                           let room = try? NativeGameRoomIntent(input: code), let joinRoom {
                            Button("加入") { joinRoom(room) }.buttonStyle(.bordered)
                                .accessibilityLabel("加入\(friend.nickname)的公开房间")
                        }
                    }
                }.id(group)
            }
        }
        .navigationTitle("我的好友")
        .searchable(text: $search, prompt: "昵称、用户名或用户 ID")
        .toolbar {
            NavigationLink { AddFriendView() } label: { Label("添加好友", systemImage: "person.badge.plus") }
        }
    }

    private func fetch(_ skip: Int) async throws -> RoomInvitePage<RoomInviteFriend> {
        let access = AccountRequestAccess<RoomInviteError>(accounts: accounts)
        let selected = group
        return try await access.perform(boundary: access.boundary) { identity in
            try await runtime.roomInviteService.directory(selected, skip: skip, identity: identity)
        }
    }
}
