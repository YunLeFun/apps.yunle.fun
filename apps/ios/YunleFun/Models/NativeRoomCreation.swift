import Foundation

struct NativeRoomCreationDraft: Codable, Equatable {
    var gameID: String?
    var isPublic = false
    enum RaceLimit: Int, Codable, CaseIterable { case four = 4, six = 6, eight = 8 }
    // Older creation journals must retry the original four-seat request.
    var raceLimit: RaceLimit?
    var automaticCapacity: Int? = nil
    var allowGuestJoin = false

    var roomCapacity: Int {
        if let raceLimit {
            return gameID == "chaos-athletics" && raceLimit != .four ? 8 : 4
        }
        return automaticCapacity == 8 ? 8 : 4
    }

    init(gameID: String? = nil, isPublic: Bool = false, raceLimit: RaceLimit? = nil,
         automaticCapacity: Int? = nil, allowGuestJoin: Bool = false) {
        self.gameID = gameID
        self.isPublic = isPublic
        self.raceLimit = raceLimit
        self.automaticCapacity = automaticCapacity
        self.allowGuestJoin = allowGuestJoin
    }

    private enum CodingKeys: String, CodingKey {
        case gameID, isPublic, raceLimit, automaticCapacity, allowGuestJoin
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        gameID = try container.decodeIfPresent(String.self, forKey: .gameID)
        isPublic = try container.decodeIfPresent(Bool.self, forKey: .isPublic) ?? false
        raceLimit = try container.decodeIfPresent(RaceLimit.self, forKey: .raceLimit)
        automaticCapacity = try container.decodeIfPresent(Int.self, forKey: .automaticCapacity)
        allowGuestJoin = try container.decodeIfPresent(Bool.self, forKey: .allowGuestJoin) ?? false
    }

    static let rulesets = ["gomoku": "freestyle-15", "stone-chess": "erdingyi-4", "animal-chess": "classic-7x9",
                           "dark-animal-chess": "basic-4x4", "gem-duel": "duel-standard", "flight-chess": "classic-4",
                           "ganyandyan": "classic-wild", "storm-cloud": "cloud-4", "chaos-athletics": "grand-prix-4",
                           "snake": "arena-24-v1"]
    func payload() throws -> Data {
        var fields: [String: Any] = ["roomCapacity": roomCapacity, "visibility": isPublic ? "public" : "private"]
        if !isPublic && allowGuestJoin {
            fields["allowGuestJoin"] = true
        }
        if let gameID {
            guard var ruleset = Self.rulesets[gameID] else { throw NativeRoomCreationError.invalidInput }
            if gameID == "chaos-athletics" {
                if let raceLimit {
                    ruleset = "grand-prix-\(raceLimit.rawValue)"
                } else if roomCapacity == 8 {
                    ruleset = "grand-prix-8"
                }
            }
            fields["game"] = ["gameId": gameID, "rulesetId": ruleset, "rulesetVersion": 1]
        } else { fields["game"] = NSNull() }
        return try JSONSerialization.data(withJSONObject: fields)
    }
}

enum NativeRoomCreationError: Error, LocalizedError, Equatable, AccountRequestFailure {
    case unauthorized, identityChanged, consentRequired, invalidResponse, invalidInput, forbidden, unavailable
    var isUnauthorized: Bool { self == .unauthorized }
    var errorDescription: String? {
        switch self {
        case .unauthorized: return "登录已失效，请重新登录后再试。"
        case .identityChanged: return "账号已变化，请重新打开创建房间。"
        case .consentRequired: return "需要允许云乐坊间使用当前账号的标识、昵称和头像后继续。"
        case .invalidInput: return "这个游戏暂不支持原生创房，请重新选择。"
        case .forbidden: return "当前账号暂时无法创房，请确认账号状态及手机号验证。"
        case .invalidResponse, .unavailable: return "暂时无法确认创房结果。请重试，同一次操作会沿用原请求，避免重复创建。"
        }
    }
}

struct NativeRoomCreationOperation: Codable {
    let key: UUID
    let draft: NativeRoomCreationDraft
    var inviteCode: String?
}
