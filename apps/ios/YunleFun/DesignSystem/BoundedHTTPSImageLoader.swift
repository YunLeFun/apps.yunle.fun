import ImageIO
import UIKit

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
