import SwiftUI

struct NativePublicRoomsView: View {
    let games: [NativeGame]
    let onJoin: (NativeGameRoomIntent) -> Void
    let onCreate: (() -> Void)?
    @StateObject private var store = NativePublicRoomStore()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(games: [NativeGame], onCreate: (() -> Void)? = nil, onJoin: @escaping (NativeGameRoomIntent) -> Void) {
        self.games = games; self.onCreate = onCreate; self.onJoin = onJoin
    }

    var body: some View {
        NavigationStack {
            List {
                if store.isLoading {
                    EmptyView()
                } else if let error = store.error {
                    ContentStateView(title: "公开房间暂不可用", systemImage: "wifi.exclamationmark", message: error,
                                     actionTitle: "重试", action: refresh)
                        .accessibilityIdentifier("games.public-rooms.error")
                } else if store.rooms.isEmpty {
                    ContentStateView(title: "暂时没有公开房间", systemImage: "person.2", message: "创建房间时开启「公开房间」，邀请大家一起玩。",
                                     actionTitle: onCreate == nil ? "刷新" : "创建房间", action: createOrRefresh)
                        .accessibilityIdentifier("games.public-rooms.empty")
                } else {
                    Section {
                        ForEach(store.rooms) { room in
                            let matchedGame = room.gameId.flatMap { id in games.first { $0.gameId == id } }
                            Button {
                                guard let intent = try? room.intent() else { return }
                                onJoin(intent)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    if let matchedGame {
                                        GameArtworkIcon(game: matchedGame, size: 46)
                                    } else {
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(Color(uiColor: .tertiarySystemFill))
                                            .frame(width: 46, height: 46)
                                            .overlay {
                                                Image(systemName: "person.2.fill")
                                                    .font(.system(size: 18, weight: .semibold))
                                                    .foregroundStyle(.secondary)
                                            }
                                            .accessibilityHidden(true)
                                    }

                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 6) {
                                            Text(room.gameName(in: games))
                                                .font(.headline)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            RoomStatusBadge(status: room.status)
                                        }
                                        HStack(spacing: 8) {
                                            SeatOccupancyDots(
                                                occupied: room.memberCount,
                                                capacity: room.capacity,
                                                tint: room.isSpectating ? .green : .accentColor,
                                                dotSize: 6.5
                                            )
                                            Text("\(room.memberCount)/\(room.capacity) 人")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                            Text("#\(room.inviteCode)")
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.tertiary)
                                        }
                                    }

                                    Spacer(minLength: 4)

                                    Label(room.actionTitle, systemImage: room.isSpectating ? "eye.fill" : "arrow.right.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(room.isSpectating ? Color.green : Color.accentColor)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background((room.isSpectating ? Color.green : Color.accentColor).opacity(0.12), in: Capsule())
                                        .fixedSize()
                                }
                                .padding(.vertical, 6)
                            }
                            .accessibilityIdentifier("games.public-room.\(room.inviteCode)")
                        }
                    } footer: {
                        Text("进入时确认登录和房间状态；正在对局的房间以观众身份进入。")
                    }
                }
            }
            .navigationTitle("公开房间").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if onCreate != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: createOrRefresh) { Label("创建房间", systemImage: "plus") }
                            .accessibilityIdentifier("games.public-rooms.create")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(action: refresh) { Label("刷新", systemImage: "arrow.clockwise") }
                        .disabled(store.isLoading)
                        .accessibilityIdentifier("games.public-rooms.refresh")
                }
            }
            .task { await store.load() }
            .loadingOverlay(store.isLoading, label: "正在查找公开房间") { await store.load() }
            .onChange(of: scenePhase) { phase in if phase == .active { refresh() } }
        }
    }

    private func refresh() { Task { await store.load() } }
    private func createOrRefresh() {
        if let onCreate { onCreate(); dismiss() }
        else { refresh() }
    }
}
