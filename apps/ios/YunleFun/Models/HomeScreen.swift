import Foundation
import CryptoKit

struct HomeAppReference: Codable, Equatable, Hashable, Sendable {
    let appId: String
}
struct HomeRecentReference: Codable, Equatable, Sendable {
    let appId: String
    let usedAt: Int64
}
/// A user's source selection, never a URL or permission to run an application.
struct HomeApplicationSource: Codable, Equatable, Hashable, Sendable {
    let appId: String
    let ownerLogin: String
}
/// A Home Screen folder (sync schema 2). Members stay in `installedApps`, so
/// clients without folder support still show every app; the folder sits where
/// its first member is.
struct HomeFolder: Codable, Equatable, Hashable, Sendable, Identifiable {
    static let limit = 200
    static let nameLimit = 40
    let id: String
    var name: String
    var appIds: [String]

    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines) && name.count <= nameLimit
            && !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
    }
}

struct HomeConfiguration: Codable, Equatable, Sendable {
    var installedApps: [HomeAppReference] = []
    var dockApps: [HomeAppReference] = []
    var recentApps: [HomeRecentReference] = []
    var updatedAt: Int64 = 0
    var folders: [HomeFolder] = []
    var applicationSources: [HomeApplicationSource] = []

    func hasSameContent(as other: Self, includingFolders: Bool = true, includingSources: Bool = true) -> Bool {
        installedApps == other.installedApps && dockApps == other.dockApps && recentApps == other.recentApps
            && (!includingFolders || folders == other.folders)
            && (!includingSources || applicationSources.sorted { $0.appId < $1.appId } == other.applicationSources.sorted { $0.appId < $1.appId })
    }

    /// Compares with a server copy. A schema 1 server can't store folders, so
    /// they are left out of the comparison instead of looking like a change.
    func matches(_ remote: RemoteHomeScreen) -> Bool {
        hasSameContent(as: remote.configuration, includingFolders: remote.carriesFolders, includingSources: remote.carriesSources)
    }

    /// Takes a server copy. From a schema 1 server the local folders are kept
    /// (minus apps that are gone) rather than wiped.
    func adopting(_ remote: RemoteHomeScreen) -> HomeConfiguration {
        var next = remote.configuration
        if !remote.carriesFolders { next.folders = folders }
        if !remote.carriesSources { next.applicationSources = applicationSources }
        return next.sanitizingFolders()
    }

    /// Drops folder members that are no longer installed, pinned to the dock or
    /// already in an earlier folder, then folders left empty.
    func sanitizingFolders() -> HomeConfiguration {
        var next = self
        let installed = Set(installedApps.map(\.appId)), docked = Set(dockApps.map(\.appId))
        var seen = Set<String>()
        next.folders = folders.compactMap { folder in
            var folder = folder
            folder.appIds = folder.appIds.filter { installed.contains($0) && !docked.contains($0) && seen.insert($0).inserted }
            return folder.appIds.isEmpty ? nil : folder
        }
        let references = installed.union(docked).union(recentApps.map(\.appId))
        next.applicationSources = applicationSources.filter { references.contains($0.appId) }.sorted { $0.appId < $1.appId }
        return next
    }

    func folder(containing appId: String) -> HomeFolder? { folders.first { $0.appIds.contains(appId) } }

    func validate() throws {
        let groups = [installedApps.map(\.appId), dockApps.map(\.appId), recentApps.map(\.appId)]
        guard installedApps.count <= 1000, dockApps.count <= 4, recentApps.count <= 100, updatedAt >= 0, updatedAt <= 9_007_199_254_740_991,
              recentApps.allSatisfy({ $0.usedAt >= 0 && $0.usedAt <= 9_007_199_254_740_991 }),
              groups.allSatisfy({ ids in
                  Set(ids).count == ids.count && ids.allSatisfy {
                      !$0.isEmpty && $0.utf16.count <= 256 && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
                      && !$0.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
                  }
              }) else { throw HomeSyncError.invalidResponse }
        let installed = Set(installedApps.map(\.appId))
        var folderIDs = Set<String>(), members = Set<String>()
        guard folders.count <= HomeFolder.limit, folders.allSatisfy({ folder in
            Self.isValidFolderID(folder.id)
                && folderIDs.insert(folder.id).inserted && HomeFolder.isValidName(folder.name) && !folder.appIds.isEmpty
                && folder.appIds.allSatisfy { installed.contains($0) && members.insert($0).inserted }
        }) else { throw HomeSyncError.invalidResponse }
        let references = Set(groups.flatMap { $0 })
        var sourceIDs = Set<String>()
        guard applicationSources.count <= 1104, applicationSources.allSatisfy({ source in
            references.contains(source.appId) && sourceIDs.insert(source.appId).inserted
                && DeveloperProfile.normalizedLogin(source.ownerLogin) == source.ownerLogin
        }) else { throw HomeSyncError.invalidResponse }
    }

    private static func isValidFolderID(_ id: String) -> Bool {
        let utf8 = id.utf8
        guard (1...64).contains(utf8.count) else { return false }
        return utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 || $0 == 45
        }
    }
}
extension HomeConfiguration {
    enum CodingKeys: String, CodingKey { case installedApps, dockApps, recentApps, updatedAt, folders, applicationSources }
    /// `folders` is absent from schema 1 data and from snapshots saved before folders.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        installedApps = try c.decode([HomeAppReference].self, forKey: .installedApps)
        dockApps = try c.decode([HomeAppReference].self, forKey: .dockApps)
        recentApps = try c.decode([HomeRecentReference].self, forKey: .recentApps)
        updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
        folders = try c.decodeIfPresent([HomeFolder].self, forKey: .folders) ?? []
        applicationSources = c.contains(.applicationSources)
            ? try c.decode([HomeApplicationSource].self, forKey: .applicationSources).sorted { $0.appId < $1.appId } : []
    }
}
struct RemoteHomeScreen: Codable, Equatable, Sendable {
    var schemaVersion = 3
    let revision: String?
    let configuration: HomeConfiguration
    enum CodingKeys: String, CodingKey { case schemaVersion, revision, configuration }
    /// Schema 2 servers store folders; schema 1 responses never mention them.
    var carriesFolders: Bool { schemaVersion >= 2 }
    var carriesSources: Bool { schemaVersion >= 3 }
    func validate() throws {
        guard (1...3).contains(schemaVersion), carriesFolders || configuration.folders.isEmpty,
              carriesSources || configuration.applicationSources.isEmpty,
              revision == nil || (revision?.count == 64 && revision?.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) == true)
        else { throw HomeSyncError.invalidResponse }
        try configuration.validate()
        if revision == nil {
            guard configuration == HomeConfiguration() else { throw HomeSyncError.invalidResponse }
        }
    }
}
extension RemoteHomeScreen {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.contains(.revision) else { throw HomeSyncError.invalidResponse }
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        revision = try c.decodeIfPresent(String.self, forKey: .revision)
        configuration = try c.decode(HomeConfiguration.self, forKey: .configuration)
        if carriesSources {
            let content = try c.nestedContainer(keyedBy: HomeConfiguration.CodingKeys.self, forKey: .configuration)
            guard content.contains(.applicationSources), content.contains(.folders) else { throw HomeSyncError.invalidResponse }
            _ = try content.decode([HomeFolder].self, forKey: .folders)
        }
        try validate()
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        if let revision { try c.encode(revision, forKey: .revision) }
        else { try c.encodeNil(forKey: .revision) }
        try c.encode(configuration, forKey: .configuration)
    }
}
struct HomeScreenWrite: Codable, Sendable {
    static let schemaVersion = 3
    let baseRevision: String?
    let mutationId: String
    let configuration: HomeConfiguration
    enum CodingKeys: String, CodingKey { case schemaVersion, baseRevision, mutationId, configuration }
    init(baseRevision: String?, mutationId: String, configuration: HomeConfiguration) {
        self.baseRevision = baseRevision; self.mutationId = mutationId; self.configuration = configuration
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseRevision = try c.decodeIfPresent(String.self, forKey: .baseRevision)
        mutationId = try c.decode(String.self, forKey: .mutationId)
        configuration = try c.decode(HomeConfiguration.self, forKey: .configuration)
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.schemaVersion, forKey: .schemaVersion)
        if let baseRevision { try container.encode(baseRevision, forKey: .baseRevision) }
        else { try container.encodeNil(forKey: .baseRevision) }
        try container.encode(mutationId, forKey: .mutationId)
        try container.encode(configuration, forKey: .configuration)
    }
}

struct HomeLibrarySnapshot: Codable, Equatable {
    var version = 3
    var configuration = HomeConfiguration()
    var cachedApplications: [CloudApplication] = []
    var base: RemoteHomeScreen?
    var mutationId = UUID().uuidString
    var hasPendingChanges = false
    var syncEnabled = true
    var autoSyncEnabled = true
    var dockVisible = false
    var legacyImportID: String?
    var lastRestoreID: String?

    struct ResolutionIndex {
        private let snapshot: HomeLibrarySnapshot
        private let ids: [String: Int]
        private let markets: [String: Int]
        private let slugs: [String: Int]
        private let sources: [String: HomeApplicationSource]

        init(_ snapshot: HomeLibrarySnapshot) {
            self.snapshot = snapshot
            var ids = [String: Int]()
            ids.reserveCapacity(snapshot.cachedApplications.count)
            var markets = [String: Int]()
            var slugs = [String: Int]()
            for (position, app) in snapshot.cachedApplications.enumerated() {
                if ids[app.id] == nil { ids[app.id] = position }
                if let key = app.marketShortName { markets[key] = markets[key] == nil ? position : -1 }
                if let key = app.slug { slugs[key] = slugs[key] == nil ? position : -1 }
            }
            self.ids = ids
            self.markets = markets
            self.slugs = slugs
            self.sources = Dictionary(snapshot.configuration.applicationSources.map { ($0.appId, $0) },
                                      uniquingKeysWith: { first, _ in first })
        }

        func cachedApplication(reference: String) -> CloudApplication? {
            if let position = ids[reference] { return snapshot.cachedApplications[position] }
            if let position = markets[reference], position >= 0 { return snapshot.cachedApplications[position] }
            if let position = slugs[reference], position >= 0 { return snapshot.cachedApplications[position] }
            return nil
        }

        func resolve(reference: String) -> CloudApplication {
            snapshot.resolve(reference: reference, cached: cachedApplication(reference: reference), source: sources[reference])
        }
    }

    var applications: [CloudApplication] {
        let items = configuration.installedApps
        guard items.count > 12 || cachedApplications.count > 12 else { return items.map { application(reference: $0.appId) } }
        let index = ResolutionIndex(self)
        return items.map { index.resolve(reference: $0.appId) }
    }
    var dockApplications: [CloudApplication] {
        let items = configuration.dockApps
        guard items.count > 12 || cachedApplications.count > 12 else { return items.map { application(reference: $0.appId) } }
        let index = ResolutionIndex(self)
        return items.map { index.resolve(reference: $0.appId) }
    }
    var recentApplications: [CloudApplication] {
        recentApplications(limit: configuration.recentApps.count)
    }
    func recentApplications(limit: Int) -> [CloudApplication] {
        guard limit > 0 else { return [] }
        let slice = configuration.recentApps.prefix(limit)
        guard slice.count > 12 || cachedApplications.count > 12 else { return slice.map { application(reference: $0.appId) } }
        let index = ResolutionIndex(self)
        return slice.map { index.resolve(reference: $0.appId) }
    }
    var recentIDs: [String] { configuration.recentApps.map(\.appId) }

    func cachedApplication(reference: String) -> CloudApplication? {
        if let exact = cachedApplications.first(where: { $0.id == reference }) { return exact }
        let market = cachedApplications.filter { $0.marketShortName == reference }
        if market.count == 1 { return market[0] }
        let legacy = cachedApplications.filter { $0.slug == reference }
        return legacy.count == 1 ? legacy[0] : nil
    }

    func application(reference: String) -> CloudApplication {
        resolve(reference: reference, cached: cachedApplication(reference: reference),
                source: configuration.applicationSources.first { $0.appId == reference })
    }

    private func resolve(reference: String, cached: CloudApplication?, source: HomeApplicationSource?) -> CloudApplication {
        var app: CloudApplication
        if let source {
            if let cached, cached.personalMarketOwnerLogin?.lowercased() == source.ownerLogin.lowercased(),
               cached.accessOwnerID == nil, cached.accessWorkshopID == nil, cached.isUnavailable != true {
                app = cached
            } else {
                // A new device only knows the selected author. The existing
                // personal-market launch resolver must fetch and authorize it.
                // Never attach a market/scoped URL or its trust metadata here.
                app = CloudApplication(id: cached?.id ?? reference, name: cached?.name ?? "作者作品",
                                       description: "打开时读取作者当前公开发布的版本。", ownerLogin: source.ownerLogin,
                                       personalMarketOwnerLogin: source.ownerLogin)
            }
        } else if reference == "yun-home" {
            // Web ships this first-party entry outside the public database.
            // Resolve only its reserved legacy ID, never an arbitrary slug or URL.
            app = CloudApplication(id: "yun-home", name: "Yun Home", slug: "yun-home",
                                   description: "云端智能家居市场与设备控制台", websiteUrl: "https://home.yunle.fun/",
                                   emoji: "🏠", category: "生活方式", isOfficial: true)
        } else if let cached, cached.personalMarketOwnerLogin == nil {
            app = cached
        } else {
            // A remote market selection must not reuse the former author's URL.
            app = CloudApplication(id: cached?.id ?? reference, name: cached?.name.nilIfEmpty ?? "暂不可用",
                                   logo: cached?.logo, emoji: cached?.emoji, themeColor: cached?.themeColor,
                                   iconAssets: cached?.iconAssets, isUnavailable: true)
        }
        app.homeReference = reference
        return app
    }

    init() {}
    enum CodingKeys: String, CodingKey {
        case version, configuration, cachedApplications, base, mutationId, hasPendingChanges
        case syncEnabled, autoSyncEnabled, dockVisible, applications, recentIDs, legacyImportID, lastRestoreID
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let storedVersion = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        guard (1...3).contains(storedVersion) else { throw HomeSyncError.invalidResponse }
        if storedVersion == 1 {
            cachedApplications = try c.decode([CloudApplication].self, forKey: .applications)
            configuration.installedApps = cachedApplications.map { HomeAppReference(appId: $0.id) }
            let oldRecent = try c.decodeIfPresent([String].self, forKey: .recentIDs) ?? []
            // Version 1 stored order but no timestamps; do not invent recency.
            configuration.recentApps = oldRecent.map { HomeRecentReference(appId: $0, usedAt: 0) }
            hasPendingChanges = !configuration.installedApps.isEmpty || !oldRecent.isEmpty
        } else {
            configuration = try c.decode(HomeConfiguration.self, forKey: .configuration)
            cachedApplications = try c.decode([CloudApplication].self, forKey: .cachedApplications)
            if storedVersion == 3 {
                base = try c.decodeIfPresent(StoredBase.self, forKey: .base)?.value
            } else {
                base = try c.decodeIfPresent(RemoteHomeScreen.self, forKey: .base)
            }
            mutationId = try c.decode(String.self, forKey: .mutationId)
            hasPendingChanges = try c.decode(Bool.self, forKey: .hasPendingChanges)
            syncEnabled = try c.decodeIfPresent(Bool.self, forKey: .syncEnabled) ?? true
            autoSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSyncEnabled) ?? true
            dockVisible = try c.decodeIfPresent(Bool.self, forKey: .dockVisible) ?? false
            legacyImportID = try c.decodeIfPresent(String.self, forKey: .legacyImportID)
            lastRestoreID = try c.decodeIfPresent(String.self, forKey: .lastRestoreID)
        }
        if storedVersion < 3 {
            // Earlier versions kept provenance only in cached application data.
            // Migrate selected references without changing order or timestamps.
            let references = Set(configuration.installedApps.map(\.appId) + configuration.dockApps.map(\.appId) + configuration.recentApps.map(\.appId))
            configuration.applicationSources = try references.sorted().compactMap { reference in
                guard let app = cachedApplication(reference: reference), let login = app.personalMarketOwnerLogin else { return nil }
                guard DeveloperProfile.normalizedLogin(login) == login, app.accessOwnerID == nil, app.accessWorkshopID == nil
                else { throw HomeSyncError.invalidResponse }
                return HomeApplicationSource(appId: reference, ownerLogin: login)
            }
            if !configuration.applicationSources.isEmpty {
                hasPendingChanges = true
                // Re-reading a pre-upgrade file/backup must retain the same
                // retry identity, while never reusing the old schema payload ID.
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                var bytes = Array(SHA256.hash(data: Data("yunle-home-source-migration-v3:".utf8) + (try encoder.encode(configuration))).prefix(16))
                bytes[6] = (bytes[6] & 0x0f) | 0x80; bytes[8] = (bytes[8] & 0x3f) | 0x80
                let hex = bytes.map { String(format: "%02x", $0) }.joined()
                mutationId = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map {
                    String(hex[hex.index(hex.startIndex, offsetBy: $0.lowerBound)..<hex.index(hex.startIndex, offsetBy: $0.upperBound)])
                }.joined(separator: "-")
            }
        } else {
            let content = try c.nestedContainer(keyedBy: HomeConfiguration.CodingKeys.self, forKey: .configuration)
            guard content.contains(.applicationSources) else { throw HomeSyncError.invalidResponse }
        }
        guard UUID(uuidString: mutationId) != nil else { throw HomeSyncError.invalidResponse }
        if let legacyImportID, legacyImportID.count != 64 || !legacyImportID.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) { throw HomeSyncError.invalidResponse }
        if let lastRestoreID, UUID(uuidString: lastRestoreID) == nil { throw HomeSyncError.invalidResponse }
        try configuration.validate()
        try base?.validate()
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(legacyImportID, forKey: .legacyImportID)
        try c.encodeIfPresent(lastRestoreID, forKey: .lastRestoreID)
        try c.encode(configuration, forKey: .configuration)
        try c.encode(cachedApplications, forKey: .cachedApplications)
        try c.encodeIfPresent(base, forKey: .base)
        try c.encode(mutationId, forKey: .mutationId)
        try c.encode(hasPendingChanges, forKey: .hasPendingChanges)
        try c.encode(syncEnabled, forKey: .syncEnabled)
        try c.encode(autoSyncEnabled, forKey: .autoSyncEnabled)
        try c.encode(dockVisible, forKey: .dockVisible)
    }

    /// The old local writer omitted nil revisions. Recover only its complete,
    /// default schema 3 baseline; remote responses still use the strict decoder.
    private struct StoredBase: Decodable {
        let value: RemoteHomeScreen
        private struct Field: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Field.self)
            if fields.contains(Field(stringValue: "revision")) {
                value = try RemoteHomeScreen(from: decoder)
                return
            }
            guard Set(fields.allKeys.map(\.stringValue)) == ["schemaVersion", "configuration"] else { throw HomeSyncError.invalidResponse }
            let c = try decoder.container(keyedBy: RemoteHomeScreen.CodingKeys.self)
            guard try c.decode(Int.self, forKey: .schemaVersion) == 3 else { throw HomeSyncError.invalidResponse }
            let content = try c.nestedContainer(keyedBy: Field.self, forKey: .configuration)
            guard Set(content.allKeys.map(\.stringValue)) == ["installedApps", "dockApps", "recentApps", "updatedAt", "folders", "applicationSources"]
            else { throw HomeSyncError.invalidResponse }
            for key in content.allKeys {
                guard try !content.decodeNil(forKey: key) else { throw HomeSyncError.invalidResponse }
            }
            let configuration = try c.decode(HomeConfiguration.self, forKey: .configuration)
            guard configuration == HomeConfiguration() else { throw HomeSyncError.invalidResponse }
            value = RemoteHomeScreen(schemaVersion: 3, revision: nil, configuration: configuration)
            try value.validate()
        }
    }
}

enum HomeSyncError: Error, LocalizedError {
    case unauthorized, forbidden, unavailable, invalidResponse, unsupportedSchema, storage, conflict(RemoteHomeScreen), identityChanged
    case iCloudUnavailable, iCloudFull
    var errorDescription: String? {
        switch self {
        case .unauthorized: return "登录状态需要更新，请重新登录后同步。"
        case .forbidden: return "当前账号暂时无法同步云居，请检查账号状态。"
        case .unavailable: return "云同步暂时无法使用，更改已保存在此设备。"
        case .invalidResponse: return "云居数据暂时无法读取，现有内容已保留。"
        case .unsupportedSchema: return "云端服务尚不支持当前云居版本，更改已保留在此设备。请稍后再同步。"
        case .storage: return "无法保存云居，请检查设备存储空间后重试。"
        case .conflict: return "另一台设备更新了云居，请选择要保留的版本。"
        case .identityChanged: return "账号已发生变化，请重新操作。"
        case .iCloudUnavailable: return "iCloud 当前不可用，请在系统设置中登录 iCloud。更改已保存在此设备。"
        case .iCloudFull: return "云居内容超出 iCloud 同步容量，更改已保存在此设备。"
        }
    }
}
