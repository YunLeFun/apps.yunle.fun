import Combine
import Foundation
import OSLog

protocol NativeGameCatalogServing {
    func catalog() async throws -> NativeGameCatalog
}

struct NativeGameCatalogService: NativeGameCatalogServing {
    static let endpoint = URL(string: "https://play.yunle.fun/native/catalog-v1.json")!
    let endpoint: URL
    let session: URLSession

    init(session: URLSession? = nil, endpoint: URL = Self.endpoint) {
        self.endpoint = endpoint
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.timeoutIntervalForRequest = 15
            self.session = URLSession(configuration: configuration, delegate: NativeGameNoRedirects(), delegateQueue: nil)
        }
    }

    func catalog() async throws -> NativeGameCatalog {
        guard NativeGame.publicHTTPS(endpoint) else { throw NativeGameError.invalidCatalog }
        let transport = NativeGameHostEnvironment.transportURL(endpoint)
        var request = URLRequest(url: transport)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == transport else { throw NativeGameError.invalidCatalog }
        guard http.statusCode == 200 else { throw NativeGameError.http(http.statusCode) }
        guard http.mimeType?.lowercased() == "application/json" else { throw NativeGameError.invalidCatalog }
        return try NativeGameCatalog.decode(data)
    }

    static func bundledData(bundle: Bundle = .main) -> Data? {
        guard let url = bundle.url(forResource: "native-game-catalog-v1", withExtension: "json") else { return nil }
        return try? Data(contentsOf: url)
    }
}

private final class NativeGameNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class NativeGameCatalogStore: ObservableObject {
    enum Source: Equatable { case bundled, saved, online }
    @Published private(set) var catalog: NativeGameCatalog?
    @Published private(set) var source: Source?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    @Published private(set) var storageNotice: String?
    private let service: NativeGameCatalogServing
    private let cacheURL: URL
    private var didAttemptLoad = false
    private var lastOnlineLoadAt: Date?
    private let logger = Logger(subsystem: "fun.yunle.apps", category: "game-catalog")

    private var pendingSnapshot: Task<(NativeGameCatalog, Source)?, Never>?

    init(service: NativeGameCatalogServing = NativeGameCatalogService(), cacheURL: URL? = nil,
         bundledData: @escaping @Sendable () -> Data?, deferSnapshot: Bool) {
        self.service = service
        let url = cacheURL ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(NativeGameHostEnvironment.previewOrigin == nil ? "Games/catalog-v1.json" : "Games/Preview18146/catalog-v1.json")
        self.cacheURL = url
        if deferSnapshot {
            pendingSnapshot = Task.detached(priority: .userInitiated) {
                Self.snapshot(at: url, bundledData: bundledData())
            }
        } else if let snapshot = Self.snapshot(at: url, bundledData: bundledData()) {
            (catalog, source) = snapshot
        }
    }

    convenience init(service: NativeGameCatalogServing = NativeGameCatalogService(), cacheURL: URL? = nil,
                     bundledData: Data? = NativeGameCatalogService.bundledData()) {
        self.init(service: service, cacheURL: cacheURL, bundledData: { bundledData }, deferSnapshot: false)
    }

    private nonisolated static func snapshot(at url: URL, bundledData: Data?) -> (NativeGameCatalog, Source)? {
        let saved = (try? Data(contentsOf: url)).flatMap { try? NativeGameCatalog.decode($0) }
        guard let bundled = bundledData.flatMap({ try? NativeGameCatalog.decode($0) }) else {
            return saved.map { ($0, .saved) }
        }
        if let saved, let savedDate = NativeGameCatalog.date(saved.generatedAt),
           let bundledDate = NativeGameCatalog.date(bundled.generatedAt), savedDate >= bundledDate {
            return (saved, .saved)
        }
        return (bundled, .bundled)
    }

    var isRestoringSnapshot: Bool { pendingSnapshot != nil }

    func restoreSnapshot() async {
        guard let pendingSnapshot else { return }
        let snapshot = await pendingSnapshot.value
        // Another waiter may already have installed a newer online catalog.
        guard self.pendingSnapshot != nil else { return }
        self.pendingSnapshot = nil
        if let snapshot { (catalog, source) = snapshot }
    }

    // All three sources pass NativeGame.validate() before publication.
    var games: [NativeGame] { catalog?.games ?? [] }
    func game(id: String) -> NativeGame? { games.first { $0.gameId == id } }

    func refreshIfNeeded(maxAge: TimeInterval = 300) async {
        let isStale = lastOnlineLoadAt.map { Date().timeIntervalSince($0) >= maxAge } ?? true
        if source != .online || isStale {
            await load(force: true)
        }
    }

    func load(force: Bool = false) async {
        await restoreSnapshot()
        guard !isLoading, force || !didAttemptLoad else { return }
        didAttemptLoad = true
        isLoading = true
        defer { isLoading = false }
        do {
            let next = try await service.catalog()
            try Task.checkCancellation()
            try await Task.detached(priority: .userInitiated) { try next.validate() }.value
            try Task.checkCancellation()
            let needsSave = source == .bundled || catalog != next || storageNotice != nil
            if catalog != next { catalog = next }
            source = .online
            lastOnlineLoadAt = Date()
            error = nil
            guard needsSave else { return }
            do {
                try await Task.detached(priority: .utility) { [cacheURL] in
                    let data = try JSONEncoder().encode(next)
                    try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: cacheURL, options: .atomic)
                }.value
                storageNotice = nil
            } catch {
                storageNotice = "游戏列表已更新，本机暂时无法保存离线列表。"
                logger.error("Game catalog snapshot could not be saved")
            }
        } catch is CancellationError {
            didAttemptLoad = false
        } catch let issue as URLError where issue.code == .cancelled {
            didAttemptLoad = false
        } catch {
            didAttemptLoad = false
            self.error = (error as? LocalizedError)?.errorDescription ?? "游戏列表暂时无法更新，请稍后刷新。"
        }
    }
}
