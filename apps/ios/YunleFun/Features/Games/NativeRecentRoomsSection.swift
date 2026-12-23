import SwiftUI

struct SeatOccupancyDots: View {
    let occupied: Int
    let capacity: Int
    var tint: Color = .accentColor
    var dotSize: CGFloat = 7

    var body: some View {
        let total = max(1, min(capacity, 8))
        let filled = max(0, min(occupied, total))
        HStack(spacing: 4) {
            ForEach(0..<total, id: \.self) { index in
                Circle()
                    .fill(index < filled ? tint : Color.clear)
                    .frame(width: dotSize, height: dotSize)
                    .overlay(
                        Circle()
                            .strokeBorder(index < filled ? tint : Color.secondary.opacity(0.35), lineWidth: 1)
                    )
            }
        }
        .accessibilityHidden(true)
    }
}

struct RoomStatusBadge: View {
    enum Tone {
        case waiting, playing, completed, expired

        var label: String {
            switch self {
            case .waiting: return "等待中"
            case .playing: return "对局中"
            case .completed: return "等下一局"
            case .expired: return "已结束"
            }
        }

        var color: Color {
            switch self {
            case .waiting: return .accentColor
            case .playing: return .green
            case .completed: return .orange
            case .expired: return .secondary
            }
        }
    }

    let tone: Tone

    init(status: NativeRecentRoom.Status) {
        switch status {
        case .waiting: tone = .waiting
        case .playing: tone = .playing
        case .completed: tone = .completed
        case .expired: tone = .expired
        }
    }

    init(status: NativePublicRoom.Status) {
        switch status {
        case .waiting: tone = .waiting
        case .playing: tone = .playing
        case .completed: tone = .completed
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if tone == .playing {
                Circle()
                    .fill(tone.color)
                    .frame(width: 6, height: 6)
            }
            Text(tone.label)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(tone.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tone.color.opacity(0.12), in: Capsule())
        .fixedSize()
    }
}

struct NativeRecentRoomsSection: View {
    @ObservedObject var store: NativeRecentRoomStore
    let games: [NativeGame]
    let isDisabled: Bool
    let onEnter: (NativeGameRoomIntent) -> Void
    let onShare: (NativeGameRoomIntent, String) -> Void
    let onRefresh: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if !store.rooms.isEmpty || store.isLoading {
            Section {
                if store.rooms.isEmpty && store.isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在同步最近房间与战绩…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 12) {
                        ForEach(store.rooms) { room in
                            NativeRecentRoomCard(
                                room: room,
                                game: room.gameId.flatMap { id in games.first { $0.gameId == id } },
                                games: games,
                                isDisabled: isDisabled,
                                onEnter: onEnter,
                                onShare: onShare
                            )
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(store.rooms) { room in
                                NativeRecentRoomCard(
                                    room: room,
                                    game: room.gameId.flatMap { id in games.first { $0.gameId == id } },
                                    games: games,
                                    isDisabled: isDisabled,
                                    onEnter: onEnter,
                                    onShare: onShare
                                )
                                .frame(width: 296)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 2)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } header: {
                HStack {
                    Text("最近一起玩")
                        .font(.headline)
                        .foregroundStyle(Color.primary)
                    Spacer()
                    Button(action: onRefresh) {
                        if store.isLoading {
                            ProgressView().scaleEffect(0.75)
                        } else {
                            Label("刷新", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.medium))
                                .labelStyle(.titleAndIcon)
                        }
                    }
                    .disabled(store.isLoading)
                    .accessibilityIdentifier("games.recent-rooms.refresh")
                }
            }
        }
    }
}

private struct NativeRecentRoomCard: View {
    let room: NativeRecentRoom
    let game: NativeGame?
    let games: [NativeGame]
    let isDisabled: Bool
    let onEnter: (NativeGameRoomIntent) -> Void
    let onShare: (NativeGameRoomIntent, String) -> Void

    private var metaText: String {
        var parts: [String] = []
        let rel = room.relativeTimeText()
        if !rel.isEmpty { parts.append(rel) }
        if room.totalGames > 0 { parts.append("已玩 \(room.totalGames) 局") }
        if let code = room.inviteCode { parts.append(code) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let intent = room.rejoinIntent()
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 10) {
                if let game {
                    GameArtworkIcon(game: game, size: 40)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemFill))
                        .frame(width: 40, height: 40)
                        .overlay {
                            Image(systemName: "dice.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(room.gameName(in: games))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        RoomStatusBadge(status: room.status)
                    }
                    Text(metaText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if !room.players.isEmpty {
                playersRow
            }

            if let result = room.latestResultSummary {
                HStack(spacing: 6) {
                    Image(systemName: "trophy.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(result)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .tertiarySystemFill).opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 8) {
                SeatOccupancyDots(
                    occupied: room.memberCount,
                    capacity: room.capacity,
                    tint: room.status == .playing ? .green : .accentColor
                )
                Text("\(room.memberCount)/\(room.capacity) 人")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)

                if let intent {
                    Button {
                        onShare(intent, room.gameName(in: games))
                    } label: {
                        Image(systemName: "qrcode")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                    .accessibilityLabel("分享房间二维码")

                    Button {
                        onEnter(intent)
                    } label: {
                        Label(room.actionTitle, systemImage: room.isSpectatingRejoin ? "eye.fill" : "arrow.right.circle.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(room.isSpectatingRejoin ? .green : .accentColor)
                    .disabled(isDisabled)
                    .accessibilityIdentifier("games.recent-room.\(intent.inviteCode)")
                } else {
                    Text("已结束")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
        )
    }

    private var playersRow: some View {
        let visible = Array(room.players.prefix(4))
        let overflow = max(0, room.players.count - visible.count)
        return HStack(spacing: 6) {
            HStack(spacing: -8) {
                ForEach(visible) { player in
                    FriendAvatar(
                        userID: player.userId,
                        displayName: player.displayName,
                        avatar: player.safeAvatarURLString,
                        hasAvatarField: true,
                        size: 26,
                        presence: player.online ? .online : nil
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 26 * 0.27, style: .continuous)
                            .strokeBorder(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 1.5)
                    )
                }
            }
            Text(visible.map(\.displayName).joined(separator: "、") + (overflow > 0 ? " 等 \(room.players.count) 人" : ""))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}
