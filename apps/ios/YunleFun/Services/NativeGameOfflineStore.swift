import CryptoKit
import Foundation

/// Verified public static game bundles persisted under Application Support so
/// offline cold-starts and LAN party hosting never depend on HTTP cache eviction.
actor NativeGameOfflineStore {
    struct FileRecord: Codable, Equatable, Sendable {
        let path: String
        let sha256: String
        let byteCount: Int
        let contentType: String
    }

    struct OfflineBundleMetadata: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let gameID: String
        let version: String
        let generatedAt: String
        let totalBytes: Int
        let offlineShell: NativeGameResourceManifest.OfflineShell
        let files: [FileRecord]
    }

    private struct CachedBundle {
        let metadata: OfflineBundleMetadata
        let filesByPath: [String: FileRecord]
        let directory: URL
    }

    private let rootDirectory: URL
    private let fileManager = FileManager.default
    private var cache: [String: CachedBundle] = [:]

    init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.rootDirectory = appSupport
                .appendingPathComponent("YunleFun", isDirectory: true)
                .appendingPathComponent("OfflineGameBundles", isDirectory: true)
        }
    }

    func save(manifest: NativeGameResourceManifest, files: [String: Data]) throws {
        try manifest.validate(gameID: manifest.gameId)
        guard let offlineShell = manifest.offlineShell else {
            throw NativeGameResourceCacheError.invalidManifest
        }

        let stagingRoot = rootDirectory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        let targetDir = rootDirectory.appendingPathComponent(manifest.gameId, isDirectory: true)
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: stagingRoot)
        }

        var records: [FileRecord] = []
        var totalBytes = 0
        for resource in manifest.resources where resource.url.host?.lowercased() == "play.yunle.fun" {
            let path = try Self.validatedRelativeAssetPath(from: resource.url, gameID: manifest.gameId)
            guard let data = files[path] else {
                throw NativeGameResourceCacheError.integrity
            }
            guard data.count == resource.byteCount,
                  Self.sha256Hex(data) == resource.sha256 else {
                throw NativeGameResourceCacheError.integrity
            }
            let destination = stagingRoot.appendingPathComponent(String(path.dropFirst()), isDirectory: false)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            records.append(FileRecord(
                path: path,
                sha256: resource.sha256,
                byteCount: data.count,
                contentType: resource.contentType
            ))
            totalBytes += data.count
        }

        let recordPaths = Set(records.map(\.path))
        guard recordPaths.contains(offlineShell.entryScript),
              offlineShell.entryStyles.allSatisfy({ recordPaths.contains($0) }) else {
            throw NativeGameResourceCacheError.invalidManifest
        }

        let metadata = OfflineBundleMetadata(
            schemaVersion: 1,
            gameID: manifest.gameId,
            version: manifest.version,
            generatedAt: manifest.generatedAt,
            totalBytes: totalBytes,
            offlineShell: offlineShell,
            files: records
        )
        let metadataURL = stagingRoot.appendingPathComponent("bundle-v1.json", isDirectory: false)
        let encoded = try JSONEncoder().encode(metadata)
        try encoded.write(to: metadataURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        var excludedRoot = rootDirectory
        var rootValues = URLResourceValues()
        rootValues.isExcludedFromBackup = true
        try? excludedRoot.setResourceValues(rootValues)

        if fileManager.fileExists(atPath: targetDir.path) {
            _ = try fileManager.replaceItemAt(targetDir, withItemAt: stagingRoot)
        } else {
            try fileManager.moveItem(at: stagingRoot, to: targetDir)
        }

        var excludedTarget = targetDir
        var targetValues = URLResourceValues()
        targetValues.isExcludedFromBackup = true
        try? excludedTarget.setResourceValues(targetValues)

        let filesByPath = Dictionary(uniqueKeysWithValues: records.map { ($0.path, $0) })
        cache[manifest.gameId] = CachedBundle(metadata: metadata, filesByPath: filesByPath, directory: targetDir)
    }

    func metadata(for gameID: String) -> OfflineBundleMetadata? {
        guard NativeGame.validIdentifier(gameID) else { return nil }
        return loadBundle(gameID: gameID)?.metadata
    }

    func readyGameIDs() -> Set<String> {
        guard fileManager.fileExists(atPath: rootDirectory.path),
              let contents = try? fileManager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var result = Set<String>()
        for url in contents {
            let gameID = url.lastPathComponent
            guard NativeGame.validIdentifier(gameID), loadBundle(gameID: gameID) != nil else { continue }
            result.insert(gameID)
        }
        return result
    }

    func file(forPath path: String, gameID: String) -> (data: Data, contentType: String)? {
        guard Self.isSafeRequestPath(path),
              let bundle = loadBundle(gameID: gameID),
              let record = bundle.filesByPath[path] else {
            return nil
        }
        let target = bundle.directory.appendingPathComponent(String(record.path.dropFirst()), isDirectory: false)
        guard let data = try? Data(contentsOf: target), data.count == record.byteCount else {
            return nil
        }
        return (data, record.contentType)
    }

    func shellHTML(for gameID: String) -> Data? {
        guard let bundle = loadBundle(gameID: gameID) else { return nil }
        let shell = bundle.metadata.offlineShell
        guard let entryScript = Self.escapeHTMLAttribute(shell.entryScript) else { return nil }
        let styleLinks = shell.entryStyles.compactMap { style -> String? in
            guard let escaped = Self.escapeHTMLAttribute(style) else { return nil }
            return #"<link rel="stylesheet" href="\#(escaped)" crossorigin>"#
        }.joined()
        let importMap = "{\"imports\":{\"#entry\":\"\(entryScript)\"}}"
        let html = """
        <!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"><title>云乐坊间</title><script type="importmap">\(importMap)</script><script>try{var t=localStorage.getItem("ylf-play-theme"),d=t?t==="dark":matchMedia("(prefers-color-scheme:dark)").matches;document.documentElement.classList.toggle("dark",d);document.documentElement.style.colorScheme=d?"dark":"light"}catch{}</script>\(styleLinks)<script type="module" src="\(entryScript)" crossorigin></script><meta name="theme-color" content="#2563eb"><meta name="color-scheme" content="light dark"></head><body><div id="__nuxt"></div><div id="teleports"></div><script>window.__NUXT__={};window.__NUXT__.config={public:{apiBaseUrl:"https://api.play.yunle.fun",workshopStorageClientId:"play-workshop-storage",authClientId:"play-web",authOrigin:"https://auth.yunle.fun",authRedirectUri:"https://play.yunle.fun/auth/callback",authResource:"https://api.yunle.fun",multiplayerEnabled:false,paperStarOnlineEnabled:false,trustSafetyReportUrl:""},app:{baseURL:"/",buildId:"offline-local",buildAssetsDir:"/_nuxt/",cdnURL:""}}</script><script type="application/json" data-nuxt-data="nuxt-app" data-ssr="false" id="__NUXT_DATA__">[{"prerenderedAt":1,"serverRendered":2},0,false]</script></body></html>
        """
        return Data(html.utf8)
    }

    func remove(gameID: String) {
        guard NativeGame.validIdentifier(gameID) else { return }
        cache.removeValue(forKey: gameID)
        let targetDir = rootDirectory.appendingPathComponent(gameID, isDirectory: true)
        try? fileManager.removeItem(at: targetDir)
    }

    func removeAll() {
        cache.removeAll()
        try? fileManager.removeItem(at: rootDirectory)
    }

    private func loadBundle(gameID: String) -> CachedBundle? {
        if let existing = cache[gameID],
           fileManager.fileExists(atPath: existing.directory.appendingPathComponent("bundle-v1.json").path) {
            return existing
        }
        let targetDir = rootDirectory.appendingPathComponent(gameID, isDirectory: true)
        let metadataURL = targetDir.appendingPathComponent("bundle-v1.json", isDirectory: false)
        guard let data = try? Data(contentsOf: metadataURL),
              let metadata = try? JSONDecoder().decode(OfflineBundleMetadata.self, from: data),
              metadata.schemaVersion == 1,
              metadata.gameID == gameID,
              NativeGameResourcePolicy.isDigest(metadata.version),
              metadata.files.count <= 512 else {
            return nil
        }
        var filesByPath = [String: FileRecord]()
        for record in metadata.files {
            guard Self.isSafeRequestPath(record.path),
                  NativeGameResourcePolicy.isDigest(record.sha256),
                  record.byteCount > 0,
                  filesByPath[record.path] == nil else {
                return nil
            }
            let fileURL = targetDir.appendingPathComponent(String(record.path.dropFirst()), isDirectory: false)
            guard fileManager.fileExists(atPath: fileURL.path) else {
                return nil
            }
            filesByPath[record.path] = record
        }
        guard filesByPath[metadata.offlineShell.entryScript] != nil,
              metadata.offlineShell.entryStyles.allSatisfy({ filesByPath[$0] != nil }) else {
            return nil
        }
        let cached = CachedBundle(metadata: metadata, filesByPath: filesByPath, directory: targetDir)
        cache[gameID] = cached
        return cached
    }

    static func isSafeRequestPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"),
              !path.contains("%"),
              !path.contains("\\"),
              path.range(of: #"\A/(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-][A-Za-z0-9_.-]*\z"#, options: .regularExpression) != nil else {
            return false
        }
        return !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    }

    static func validatedRelativeAssetPath(from url: URL, gameID: String) throws -> String {
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              isSafeRequestPath(path),
              path.hasPrefix("/_nuxt/") || path.hasPrefix("/games/\(gameID)/") else {
            throw NativeGameResourceCacheError.invalidResource
        }
        return path
    }

    private static func escapeHTMLAttribute(_ value: String) -> String? {
        guard isSafeRequestPath(value), value.hasPrefix("/_nuxt/"),
              !value.contains("\""), !value.contains("<"), !value.contains(">") else {
            return nil
        }
        return value
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
