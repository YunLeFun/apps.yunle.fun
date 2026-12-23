import Foundation

struct NativeRecentRoom: Decodable, Identifiable, Equatable, Sendable {
    enum Status: String, Decodable, Sendable {
        case waiting, playing, completed, expired
    }

    struct Player: Decodable, Identifiable, Equatable, Sendable {
        let userId: String
        let displayName: String
        let avatarUrl: String?
        let online: Bool
        let isCurrentMember: Bool
        let isOwner: Bool
        let isGuest: Bool

        var id: String { userId }

        var safeAvatarURLString: String? {
            guard let avatarUrl else { return nil }
            let trimmed = avatarUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 2048,
                  let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http"
            else { return nil }
            return trimmed
        }
    }

    struct Standing: Decodable, Equatable, Sendable {
        let rank: Int
        let userId: String?
        let displayName: String
        let score: Double?
        let goldMedals: Int?
        let silverMedals: Int?
        let bonusCoins: Int?
        let isBot: Bool?
    }

    struct GameSummary: Decodable, Identifiable, Equatable, Sendable {
        let gameSessionId: String
        let sequence: Int
        let gameId: String
        let rulesetId: String
        let status: String
        let completedAt: String?
        let winnerUserIds: [String]
        let winnerNames: [String]
        let standings: [Standing]?

        var id: String { gameSessionId }
    }

    let roomId: String
    let inviteCode: String?
    let gameId: String?
    let rulesetId: String?
    let status: Status
    let visibility: String
    let capacity: Int
    let memberCount: Int
    let isCurrentMember: Bool
    let canRejoin: Bool
    let updatedAt: String
    let players: [Player]
    let totalGames: Int
    let recentGames: [GameSummary]

    var id: String { roomId }
    var isSpectatingRejoin: Bool { !isCurrentMember && status == .playing }

    func rejoinIntent() -> NativeGameRoomIntent? {
        guard canRejoin, let code = inviteCode else { return nil }
        return try? NativeGameRoomIntent(input: code, role: isSpectatingRejoin ? .spectator : .player)
    }

    var statusTitle: String {
        switch status {
        case .waiting: return "等待开局"
        case .playing: return "对局进行中"
        case .completed: return "等待下一局"
        case .expired: return "已结束"
        }
    }

    var actionTitle: String {
        if isSpectatingRejoin { return "观战" }
        return isCurrentMember ? "回到房间" : "加入房间"
    }

    func gameName(in games: [NativeGame]) -> String {
        guard let gameId else { return "好友自由房" }
        return games.first { $0.gameId == gameId }?.name
            ?? ["stone-chess": "石子棋", "animal-chess": "斗兽棋", "dark-animal-chess": "暗兽棋",
                "ganyandyan": "干瞪眼", "snake": "联机贪吃蛇"][gameId]
            ?? "联机游戏"
    }

    func relativeTimeText(now: Date = Date()) -> String {
        guard let date = Self.parseDate(updatedAt) else { return "" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "刚刚" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟前" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) 小时前" }
        let days = hours / 24
        return "\(days) 天前"
    }

    var latestResultSummary: String? {
        guard let latest = recentGames.first else { return nil }
        if latest.status == "cancelled" { return "本局已取消" }
        if latest.status == "draw" { return "平局" }
        if let standings = latest.standings, !standings.isEmpty {
            return standings.prefix(3).map { row in
                let medal = Self.rankMedal(row.rank)
                let scoreText: String
                if let score = row.score, score.isFinite {
                    let formatted = score.rounded() == score ? String(Int(score)) : String(format: "%.1f", score)
                    scoreText = "(\(formatted))"
                } else {
                    scoreText = ""
                }
                return "\(medal) \(row.displayName)\(scoreText)"
            }.joined(separator: " · ")
        }
        if !latest.winnerNames.isEmpty {
            return "\(latest.winnerNames.joined(separator: " / ")) 胜出"
        }
        return "已完赛"
    }

    private static func rankMedal(_ rank: Int) -> String {
        switch rank {
        case 1: return "🥇"
        case 2: return "🥈"
        case 3: return "🥉"
        default: return "#\(rank)"
        }
    }

    private static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    static func decodeList(_ data: Data) throws -> [Self] {
        struct Response: Decodable {
            let ok: Bool
            let rooms: [NativeRecentRoom]
        }
        guard data.count <= 262_144 else { throw NativeRecentRoomError.invalidResponse }
        let response: Response
        do {
            response = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw NativeRecentRoomError.invalidResponse
        }
        guard response.ok, response.rooms.count <= 10 else { throw NativeRecentRoomError.invalidResponse }
        var seen = Set<String>()
        return try response.rooms.map { room in
            guard !room.roomId.isEmpty,
                  seen.insert(room.roomId).inserted,
                  room.inviteCode.map(NativeGameRoomIntent.validCode) ?? true,
                  room.gameId.map(NativeGame.validIdentifier) ?? true,
                  ["private", "public"].contains(room.visibility),
                  [4, 8].contains(room.capacity),
                  (0...room.capacity).contains(room.memberCount),
                  room.players.count <= 16,
                  room.totalGames >= 0,
                  room.recentGames.count <= 5
            else { throw NativeRecentRoomError.invalidResponse }

            let sanitizedPlayers = room.players.map { player in
                Player(
                    userId: player.userId,
                    displayName: player.displayName,
                    avatarUrl: player.safeAvatarURLString,
                    online: player.online,
                    isCurrentMember: player.isCurrentMember,
                    isOwner: player.isOwner,
                    isGuest: player.isGuest
                )
            }
            return NativeRecentRoom(
                roomId: room.roomId,
                inviteCode: room.inviteCode,
                gameId: room.gameId,
                rulesetId: room.rulesetId,
                status: room.status,
                visibility: room.visibility,
                capacity: room.capacity,
                memberCount: room.memberCount,
                isCurrentMember: room.isCurrentMember,
                canRejoin: room.canRejoin,
                updatedAt: room.updatedAt,
                players: sanitizedPlayers,
                totalGames: room.totalGames,
                recentGames: room.recentGames
            )
        }
    }
}

enum NativeRecentRoomError: Error, LocalizedError, Equatable, AccountRequestFailure {
    case unauthorized, identityChanged, invalidResponse, unavailable
    var isUnauthorized: Bool { self == .unauthorized }
    var errorDescription: String? {
        switch self {
        case .unauthorized: return "登录后可同步最近一起玩的房间。"
        case .identityChanged: return "账号已切换，请稍后刷新。"
        case .invalidResponse, .unavailable: return "暂时无法同步最近房间，请稍后重试。"
        }
    }
}
