import CryptoKit
import SwiftUI

struct Playmate: Codable, Identifiable {
    let userId: String
    let nickname: String
    let gameId: String
    var avatar: String? = nil
    var id: String { userId }

    init(userId: String, nickname: String, gameId: String, avatar: String? = nil) {
        self.userId = userId
        self.nickname = nickname
        self.gameId = gameId
        self.avatar = avatar
    }

    var displayName: String {
        nickname.trimmed.nilIfEmpty ?? "云乐坊用户"
    }
}

@MainActor
final class RecentPlaymates: ObservableObject {
    @Published private(set) var items: [Playmate] = []
    private var owner: String?
    private let defaults: UserDefaults
    private var lastRequest: (String, Date)?
    private var key: String {
        "games.playmates." + Data(SHA256.hash(data: Data((owner ?? "").utf8))).base64EncodedString()
    }

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func select(_ uid: String?) {
        guard uid != owner else { return }
        owner = uid
        lastRequest = nil
        items = []
        if uid != nil, let data = defaults.data(forKey: key) {
            items = (try? JSONDecoder().decode([Playmate].self, from: data)) ?? []
        }
    }

    func removeAccount(_ uid: String) {
        let name = "games.playmates." + Data(SHA256.hash(data: Data(uid.utf8))).base64EncodedString()
        defaults.removeObject(forKey: name)
        if owner == uid { select(nil) }
    }

    func clear() {
        items = []
        defaults.removeObject(forKey: key)
    }

    func add(_ list: [Playmate], for uid: String) {
        guard uid == owner, !list.isEmpty else { return }
        var seen: Set<String> = [uid]
        items = Array((list + items).filter {
            UserLink.valid($0.id) && !$0.nickname.isEmpty && $0.nickname.count <= 128 &&
            NativeGame.validIdentifier($0.gameId) && seen.insert($0.id).inserted
        }.prefix(30))
        defaults.set(try? JSONEncoder().encode(items), forKey: key)
    }

    func entered(_ room: NativeGameLifecycleEvent.Room, uid: String?, accounts: AccountStore) {
        guard let uid, owner == uid, uid == accounts.user?.id, room.role == "player", room.state == "playing",
              NativeGameHostEnvironment.previewOrigin == nil else { return }
        if let lastRequest, lastRequest.0 == room.inviteCode, Date().timeIntervalSince(lastRequest.1) < 10 { return }
        lastRequest = (room.inviteCode, Date())
        let access = AccountRequestAccess<NativeRoomCreationError>(accounts: accounts)
        let boundary = access.boundary
        Task {
            let list = try? await access.perform(boundary: boundary) { identity in
                try await NativeRoomCreationService().playmates(room.inviteCode, identity: identity)
            }
            if let list { add(list, for: uid) }
        }
    }
}

struct PlaymateList: View {
    @EnvironmentObject private var recent: RecentPlaymates
    @EnvironmentObject private var games: NativeGameCatalogStore
    @EnvironmentObject private var runtime: NativeWebRuntime
    @State private var clearing = false
    let search: String

    var body: some View {
        List {
            PlaymateListContent(search: search,
                                service: runtime.roomInviteService,
                                clearing: $clearing)
        }
    }
}

struct PlaymateListContent: View {
    @EnvironmentObject private var recent: RecentPlaymates
    @EnvironmentObject private var games: NativeGameCatalogStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let search: String
    let service: RoomInviteService
    var resolver: PublicAvatarResolver? = nil
    @Binding var clearing: Bool

    var body: some View {
        let trimmed = search.trimmed
        let matches = recent.items.filter { peer in
            guard !trimmed.isEmpty else { return true }
            let gameName = resolvedGameName(for: peer.gameId)
            return [peer.displayName, peer.id, gameName].contains { $0.localizedStandardContains(trimmed) }
        }
        if matches.isEmpty {
            Section {
                ContentStateView(
                    title: trimmed.isEmpty ? "暂无最近玩伴" : "没有匹配的玩伴",
                    systemImage: trimmed.isEmpty ? "gamecontroller" : "magnifyingglass",
                    message: trimmed.isEmpty
                        ? "和好友或玩家联机对局后，最近一起游玩的伙伴会显示在这里。"
                        : "试试更换关键词，或在上方直接输入用户 ID / 用户名查找。"
                )
            }
            .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(matches) { peer in
                    NavigationLink { SocialProfileView(identifier: peer.id) } label: {
                        PlaymateRow(peer: peer, gameName: resolvedGameName(for: peer.gameId),
                                    service: service, resolver: resolver ?? .shared)
                    }
                    .contextMenu {
                        if UserLink.valid(peer.id) {
                            ShareLink(item: UserLink.url(peer.id)) {
                                Label("分享主页链接", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }
            } header: {
                Text("最近玩伴 · \(matches.count)")
            } footer: {
                Text("仅在本机保留最近一起对局的 30 位玩家。查看主页可关注对方，互关后可以邀请加入房间。")
            }
            if !recent.items.isEmpty && trimmed.isEmpty {
                Section {
                    Button("清空最近玩伴", role: .destructive) { clearing = true }
                        .confirmationDialog("清空本机的玩伴记录？", isPresented: $clearing, titleVisibility: .visible) {
                            Button("清空记录", role: .destructive) { recent.clear() }
                        }
                }
            }
        }
    }

    private func resolvedGameName(for gameID: String) -> String {
        games.games.first { $0.gameId == gameID }?.name ?? "联机游戏"
    }
}

private struct PlaymateRow: View {
    let peer: Playmate
    let gameName: String
    let service: RoomInviteService
    let resolver: PublicAvatarResolver
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            FriendAvatar(playmate: peer, size: 48, service: service, resolver: resolver)
            VStack(alignment: .leading, spacing: 3) {
                Text(peer.displayName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(gameName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
