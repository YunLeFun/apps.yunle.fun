import Foundation
import WebKit

/// 根据设备物理内存选择保守的 WebView 自动上限；会员可手动提高到 7 个。
enum WebViewSessionPolicy {
    private static let gibibyte: UInt64 = 1_024 * 1_024 * 1_024
    private static let memberLimitRange = 2...7

    static func automaticLimit(physicalMemory: UInt64) -> Int {
        if physicalMemory < 5 * gibibyte { return 2 }
        if physicalMemory < 7 * gibibyte { return 3 }
        if physicalMemory < 10 * gibibyte { return 4 }
        return 5
    }

    static func memberLimit(_ preferredLimit: Int?) -> Int? {
        guard let preferredLimit, memberLimitRange.contains(preferredLimit) else { return nil }
        return preferredLimit
    }
}

/// Shared by native SwiftUI runtime surfaces.
/// Web input cannot choose the identity cookies this method deletes.
@MainActor
enum HostIdentitySessions {
    private static let identitySessionCookies: [(host: String, name: String)] = [
        ("play.yunle.fun", "__Host-ylf_play_session"),
        ("api.play.yunle.fun", "__Host-ylf_play_session"),
        ("cms.yunle.fun", "__Host-ylf-cms-session"),
        ("cms.yunle.fun", "h3"),
    ]

    static func clear(completion: @escaping () -> Void) {
        clear(in: .default(), completion: completion)
    }

    static func clear(in dataStore: WKWebsiteDataStore,
                      completion: @escaping () -> Void) {
        // Identity resets also run before any browser exists. Keep a WebKit
        // context for this store alive through both enumeration and deletion;
        // a detached cookie store can stall across iOS process suspension.
        // The context never loads a page or joins the visible session pool.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        let context = WKWebView(frame: .zero, configuration: configuration)
        let cookieStore = dataStore.httpCookieStore
        cookieStore.getAllCookies { cookies in
            let identityCookies = cookies.filter { cookie in
                let host = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                return identitySessionCookies.contains { $0.host == host && $0.name == cookie.name }
            }
            let group = DispatchGroup()
            identityCookies.forEach { cookie in
                group.enter()
                cookieStore.delete(cookie) { group.leave() }
            }
            group.notify(queue: .main) {
                withExtendedLifetime(context) { completion() }
            }
        }
    }
}
