import Foundation
import ImageIO
import UIKit
import WebKit

/// Reads image metadata without decoding the source at full resolution, then
/// creates only the small thumbnail needed by the authorization surface.
enum AuthorizationImageDecoder {
    private static let maximumSourceDimension: Int64 = 8_192
    private static let maximumSourcePixels: Int64 = 16_777_216
    private static let thumbnailPixelSize = 256

    static func decode(_ data: Data) -> UIImage? {
        let sourceOptions = [
            kCGImageSourceShouldCache: false
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let widthNumber = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let heightNumber = properties[kCGImagePropertyPixelHeight] as? NSNumber
        else {
            return nil
        }

        let width = widthNumber.int64Value
        let height = heightNumber.int64Value
        guard width > 0,
              height > 0,
              width <= Self.maximumSourceDimension,
              height <= Self.maximumSourceDimension,
              width <= Self.maximumSourcePixels / height
        else {
            return nil
        }

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.thumbnailPixelSize,
        ] as CFDictionary
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            thumbnailOptions)
        else {
            return nil
        }
        return UIImage(cgImage: thumbnail)
    }
}

/// Streams an HTTPS image with a hard byte ceiling and no redirects. The
/// response is never buffered past the consent surface's 2 MB policy.
final class BoundedHTTPSImageLoader: NSObject, URLSessionDataDelegate,
    URLSessionTaskDelegate {
    private static let allowedMIMETypes: Set<String> = [
        "image/gif",
        "image/heic",
        "image/heif",
        "image/jpeg",
        "image/png",
        "image/webp",
    ]

    private let maximumBytes: Int
    private let completion: (Data?) -> Void
    private var received = Data()
    private var session: URLSession?
    private var completed = false

    init(maximumBytes: Int, completion: @escaping (Data?) -> Void) {
        self.maximumBytes = maximumBytes
        self.completion = completion
        super.init()
    }

    func start(url: URL) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 6
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        session.dataTask(with: url).resume()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              http.url?.scheme?.lowercased() == "https",
              (200..<300).contains(http.statusCode),
              http.mimeType.map({ Self.allowedMIMETypes.contains($0.lowercased()) }) == true,
              response.expectedContentLength == NSURLSessionTransferSizeUnknown
                || response.expectedContentLength <= Int64(maximumBytes)
        else {
            completionHandler(.cancel)
            finish(nil)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        guard received.count <= maximumBytes - data.count else {
            dataTask.cancel()
            finish(nil)
            return
        }
        received.append(data)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        finish(error == nil ? received : nil)
    }

    private func finish(_ data: Data?) {
        guard !completed else { return }
        completed = true
        completion(data)
        session?.invalidateAndCancel()
        session = nil
    }
}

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
