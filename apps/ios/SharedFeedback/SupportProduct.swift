import Foundation

enum SupportProduct {
    static func title(_ id: String) -> String {
        switch id {
        case "www": return "云乐坊账号与服务"
        case "todo": return "云待办"
        case "life": return "云生"
        case "cook": return "云食册 / 食用手册"
        case "play": return "Play 游戏"
        case "yunbox": return "云匣 YunBox"
        case "drive": return "Drive"
        case "cms": return "CMS"
        case "advjs": return "AdvJS"
        default: return id
        }
    }
    static let submissionIDs = ["www", "cook", "todo", "life", "play", "yunbox", "drive", "cms", "advjs"]
}
