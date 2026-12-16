import CryptoKit
import SwiftUI

struct Playmate: Codable, Identifiable {
    let userId: String
    let nickname: String
    let gameId: String
    var id: String { userId }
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
    @State private var clearing = false
    let search: String

    var body: some View {
        let matches = recent.items.filter { search.isEmpty || $0.nickname.localizedStandardContains(search) || $0.id.localizedStandardContains(search) }
        List {
            Section {
                ForEach(matches) { peer in
                    NavigationLink { SocialProfileView(identifier: peer.id) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(peer.nickname).font(.headline)
                            Text(games.games.first { $0.gameId == peer.gameId }?.name ?? "联机游戏")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                if matches.isEmpty {
                    Label(search.isEmpty ? "暂无最近玩伴" : "没有匹配的玩伴", systemImage: "person.2")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("仅在本机保留最近一起对局的 30 位玩家。查看主页可关注对方，互关后可以邀请加入房间。")
            }
            if !recent.items.isEmpty {
                Button("清空最近玩伴", role: .destructive) { clearing = true }
                    .confirmationDialog("清空本机的玩伴记录？", isPresented: $clearing, titleVisibility: .visible) {
                        Button("清空记录", role: .destructive) { recent.clear() }
                    }
            }
        }
    }
}
