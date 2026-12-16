import Foundation

/// Only these public destinations may be opened by a feature QR code.
enum HomeFeature: String, CaseIterable, Identifiable {
    case scan, friends, join, create, settings, sync, history, controls, apps, search
    var id: String { rawValue }

    var label: (title: String, icon: String) {
        switch self {
        case .scan: return ("扫一扫", "qrcode.viewfinder")
        case .friends: return ("添加好友", "person.badge.plus")
        case .join: return ("加入房间", "person.2.badge.plus")
        case .create: return ("创建房间", "plus.circle")
        case .settings: return ("设置", "gearshape")
        case .sync: return ("云居同步", "icloud")
        case .history: return ("浏览历史", "clock.arrow.circlepath")
        case .controls: return ("游戏交互设置", "gamecontroller")
        case .apps: return ("添加应用", "square.grid.2x2")
        case .search: return ("搜索", "magnifyingglass")
        }
    }

    func matches(_ text: String) -> Bool {
        if label.title.localizedStandardContains(text) { return true }
        switch self {
        case .scan: return "扫码 二维码 相册".localizedStandardContains(text)
        case .sync: return "云同步 iCloud".localizedStandardContains(text)
        case .settings: return "外观 显示模式 最近使用 常用应用 备份 缓存".localizedStandardContains(text)
        default: return false
        }
    }
}

enum HomeRoute: Equatable {
    case feature(HomeFeature)
    case game(String, mode: String?)
    case link(URL)

    static func parse(_ url: URL) -> Self? {
        if let card = ConversationCardLink.parse(url) { return .link(card.url) }
        if NativeGameRoomInvitation.parse(url) != nil { return .link(url) }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        if parts.scheme == "yunlefun", parts.port == nil {
            if url.absoluteString == "yunlefun://search" { return .feature(.search) }
            guard parts.host == "feature", parts.percentEncodedPath.hasPrefix("/"),
                  let feature = HomeFeature(rawValue: String(parts.percentEncodedPath.dropFirst())) else { return nil }
            return .feature(feature)
        }
        guard NativeGame.publicHTTPS(url), parts.host?.lowercased() == "play.yunle.fun" else { return nil }
        let path = parts.percentEncodedPath.components(separatedBy: "/")
        guard (3...4).contains(path.count), path[0].isEmpty, path[1] == "games",
              path.dropFirst(2).allSatisfy(NativeGame.validIdentifier) else { return nil }
        return .game(path[2], mode: path.count == 4 ? path[3] : nil)
    }
}

enum ScanPurpose { case general, workshop, room, friend }
enum NativeDestination: Hashable {
    case user(String)
    case workshop(String)
    case application(String)
    case developer(String)
}
enum ScanResult: Equatable {
    case destination(NativeDestination)
    case room(NativeGameRoomIntent)
    case route(HomeRoute)
    case website(URL)
    case text(String)
    case unsupportedWorkshop
    case unsupportedLink
}
struct ScanCandidate: Identifiable, Equatable {
    let id = UUID()
    let payload: String
    let result: ScanResult
    var title: String {
        switch result {
        case .destination(.user): return "个人主页"
        case .destination(.workshop): return "个人工坊"
        case .destination(.application): return "云应用"
        case .destination(.developer): return "作者主页"
        case .route(.feature(let feature)): return feature.label.title
        case .route(.game): return "打开游戏"
        case .route(.link): return "打开邀请或共享卡片"
        case .room(let room): return (room.role == .spectator ? "观战 " : "加入房间 ") + room.inviteCode
        case .website(let url): return url.host ?? "网址"
        case .text: return "文本"
        case .unsupportedWorkshop: return "不是工坊二维码"
        case .unsupportedLink: return "无法打开此链接"
        }
    }
}
enum NativeLink {
    static func destination(_ url: URL) -> NativeDestination? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        if NativeGame.publicHTTPS(url), ["yunle.fun", "www.yunle.fun"].contains(parts.host?.lowercased() ?? ""),
           parts.percentEncodedPath.hasPrefix("/u/") {
            let key = String(parts.percentEncodedPath.dropFirst(3))
            return UserLink.valid(key) ? .user(key) : nil
        }
        let path: String
        if parts.scheme?.lowercased() == "https", parts.host?.lowercased() == "apps.yunle.fun", parts.port == nil || parts.port == 443 {
            path = parts.path
        } else if parts.scheme?.lowercased() == "yunlefun", parts.port == nil,
                  let host = parts.host?.lowercased(), host == "w" || host == "workshop" || host == "app" || host == "developer" {
            path = "/" + (host == "workshop" ? "w" : host) + parts.path
        } else { return nil }
        var segments = path.split(separator: "/", omittingEmptySubsequences: false)
        if segments.last == "" { segments.removeLast() }
        guard segments.count == 3, segments[0] == "" else { return nil }
        let key = String(segments[2])
        if segments[1] == "w", let id = WorkshopLink.normalize(key) { return .workshop(id) }
        if segments[1] == "app", validAppKey(key) { return .application(key) }
        if segments[1] == "developer", DeveloperProfile.normalizedLogin(key) == key { return .developer(key) }
        return nil
    }
    static func validAppKey(_ key: String) -> Bool {
        key.utf8.count <= 256 && key.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
    }
    static func publicApplication(key: String, in applications: [CloudApplication]) -> CloudApplication? {
        // A publisher's legacy slug is not a globally unique public identifier.
        let exact = applications.filter { $0.id == key }
        if exact.count == 1 { return exact[0] }
        let market = applications.filter { $0.marketShortName?.lowercased() == key.lowercased() }
        return market.count == 1 ? market[0] : nil
    }
    static func publicApplication(websiteURL: URL, in applications: [CloudApplication]) -> CloudApplication? {
        // Match the entire public URL, never just its host: Play and other
        // publishers can serve several apps on the same origin.
        let matches = applications.filter {
            $0.accessWorkshopID == nil && $0.accessOwnerID == nil && $0.personalMarketOwnerLogin == nil
                && $0.isUnavailable != true && $0.isPublic != false
                && ($0.audience == nil || $0.audience == "public")
                && $0.shareWebsitePayload == websiteURL.absoluteString
        }
        return matches.count == 1 ? matches[0] : nil
    }
}
enum ScanParser {
    static func parse(_ payload: String, purpose: ScanPurpose) -> ScanResult {
        let value = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 10_000,
              !value.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 10 && $0.value != 13 && $0.value != 9 })
        else { return .unsupportedLink }
        if purpose == .friend {
            guard let url = URL(string: value), case .user(let id) = NativeLink.destination(url) else { return .unsupportedLink }
            return .destination(.user(id))
        }
        if purpose == .workshop {
            return WorkshopLink.parse(value).map { .destination(.workshop($0)) } ?? .unsupportedWorkshop
        }
        if let url = URL(string: value), let room = NativeGameRoomIntent.parse(url) {
            return .room(room)
        }
        if purpose == .room { return .unsupportedLink }
        if let url = URL(string: value), let route = HomeRoute.parse(url) { return .route(route) }
        if let url = URL(string: value), let destination = NativeLink.destination(url) { return .destination(destination) }
        guard let parts = URLComponents(string: value), let scheme = parts.scheme?.lowercased() else { return .text(value) }
        guard scheme == "https" || scheme == "http", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, !value.contains("\n"), !value.contains("\r"),
              let url = parts.url else { return .unsupportedLink }
        // Malformed first-party routes do not fall through into a browser that
        // could run account flows or interpret different path semantics.
        if host.lowercased() == "apps.yunle.fun" { return .unsupportedLink }
        return .website(url)
    }
}
enum ScanImageError: Error, Equatable {
    case invalidImage, tooLarge, noCode
    var message: String {
        switch self {
        case .invalidImage: return "图片无法读取，请选择另一张图片。"
        case .tooLarge: return "图片过大，请裁剪二维码区域后重试。"
        case .noCode: return "未识别到二维码，请选择更清晰的图片，或裁剪二维码区域后重试。"
        }
    }
}

enum WorkshopLink {
    static func normalize(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return value.range(of: "^[2-9A-HJKMNP-Z]{6}$", options: .regularExpression) != nil ? value : nil
    }
    static func parse(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = normalize(value) { return id }
        guard let url = URLComponents(string: value), url.scheme?.lowercased() == "https", url.host?.lowercased() == "apps.yunle.fun",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              url.query == nil, url.fragment == nil else { return nil }
        let segments = url.path.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 3 || (segments.count == 4 && segments.last == ""),
              segments[0] == "", segments[1] == "w" else { return nil }
        return normalize(String(segments[2]))
    }
}

enum UserLink {
    static func valid(_ value: String) -> Bool {
        value.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil
    }

    static func identifier(_ input: String) -> String? {
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = term.hasPrefix("@") ? String(term.dropFirst()) : term
        if valid(name) { return name }
        guard let url = URL(string: term), case .user(let key) = NativeLink.destination(url) else { return nil }
        return key
    }

    static func url(_ key: String) -> URL {
        URL(string: "https://yunle.fun/u")!.appendingPathComponent(key)
    }
}
