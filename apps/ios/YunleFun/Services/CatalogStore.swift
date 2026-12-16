import Foundation
import Combine
import OSLog

@MainActor
final class CatalogStore: ObservableObject {
    @Published private(set) var applications: [CloudApplication] = [] {
        didSet { lookup = nil }
    }
    private var lookup: [String: Int]?
    private var persisted = false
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
            persisted = true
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
                    persisted = true
                    isCached = true
                }
            }
            let result = try await service.applications()
            try Task.checkCancellation()
            let changed = applications != result
            let wasCached = isCached
            let hadFailure = failure != nil
            if changed {
                applications = result
                persisted = false
            }
            if hadFailure { failure = nil }
            if wasCached { isCached = false }
            if successfulLoadID == nil || changed || wasCached || hadFailure {
                successfulLoadID = UUID()
            }
            do {
                try await Task.detached(priority: .utility) { [cacheURL, persisted] in
                    if persisted && FileManager.default.fileExists(atPath: cacheURL.path) { return }
                    let data = try JSONEncoder().encode(result)
                    try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: cacheURL, options: .atomic)
                }.value
                persisted = true
            } catch {
                logger.error("Public catalog cache could not be saved: \(error.localizedDescription, privacy: .public)")
            }
        } catch is CancellationError {
            return
        } catch let issue as URLError where issue.code == .cancelled {
            return
        } catch {
            let nextFailure = ServiceFailure(message: (error as? LocalizedError)?.errorDescription ?? "无法连接工坊，请检查网络后重试。", error: error)
            if failure != nextFailure { failure = nextFailure }
            let cached = !applications.isEmpty
            if isCached != cached { isCached = cached }
        }
    }

    func application(id: String) -> CloudApplication? {
        if lookup == nil {
            // Keep the original first-match rule even when an alias collides with a later ID.
            var positions = [String: Int]()
            for (index, app) in applications.enumerated().reversed() {
                positions[app.id] = index
                if let key = app.marketShortName { positions[key] = index }
                if let key = app.slug { positions[key] = index }
            }
            lookup = positions
        }
        return lookup?[id].map { applications[$0] }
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
