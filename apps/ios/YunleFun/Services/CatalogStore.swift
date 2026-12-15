import Foundation
import Combine
import OSLog

@MainActor
final class CatalogStore: ObservableObject {
    @Published private(set) var applications: [CloudApplication] = []
    @Published private(set) var isLoading = false
    @Published private(set) var failure: ServiceFailure?
    @Published private(set) var isCached = false
    @Published private(set) var successfulLoadID: UUID?
    private let service: CatalogServing
    private let cacheURL: URL
    private var pendingCache: Task<[CloudApplication]?, Never>?
    private let logger = Logger(subsystem: "fun.yunle.apps", category: "catalog")

    var error: String? { failure?.message }

    init(service: CatalogServing = CatalogService(), cacheURL: URL? = nil, deferCacheRead: Bool = false) {
        self.service = service
        self.cacheURL = cacheURL ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("public-catalog.json")
        if deferCacheRead {
            pendingCache = Task.detached(priority: .userInitiated) { [cacheURL = self.cacheURL, logger] in
                Self.readCache(at: cacheURL, logger: logger)
            }
        } else if let cached = Self.readCache(at: self.cacheURL, logger: logger) {
            applications = cached
            isCached = true
        }
    }

    private nonisolated static func readCache(at url: URL, logger: Logger) -> [CloudApplication]? {
        do {
            return try JSONDecoder().decode([CloudApplication].self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A new installation has no cached public catalog.
        } catch {
            logger.error("Public catalog cache could not be read: \(error.localizedDescription, privacy: .public)")
        }
        return nil
    }

    var categories: [String] {
        ["全部"] + Set(applications.map(\.browseCategory)).sorted()
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            if let pendingCache {
                let cached = await pendingCache.value
                try Task.checkCancellation()
                self.pendingCache = nil
                if let cached {
                    applications = cached
                    isCached = true
                }
            }
            let result = try await service.applications()
            try Task.checkCancellation()
            if applications != result { applications = result }
            failure = nil
            isCached = false
            successfulLoadID = UUID()
            do {
                try await Task.detached(priority: .utility) { [cacheURL] in
                    let data = try JSONEncoder().encode(result)
                    try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: cacheURL, options: .atomic)
                }.value
            } catch {
                logger.error("Public catalog cache could not be saved: \(error.localizedDescription, privacy: .public)")
            }
        } catch is CancellationError {
            return
        } catch let issue as URLError where issue.code == .cancelled {
            return
        } catch {
            failure = ServiceFailure(message: (error as? LocalizedError)?.errorDescription ?? "无法连接工坊，请检查网络后重试。", error: error)
            isCached = !applications.isEmpty
        }
    }

    func application(id: String) -> CloudApplication? {
        applications.first { $0.id == id || $0.marketShortName == id || $0.slug == id }
    }
}

struct ServiceFailure: Equatable {
    let message: String
    let isOffline: Bool

    init(message: String, error: Error? = nil) {
        self.message = message
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost: isOffline = true
        default: isOffline = false
        }
    }
}
