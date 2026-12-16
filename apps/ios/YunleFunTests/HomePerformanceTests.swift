import Combine
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import YunleFun

@MainActor
final class HomePerformanceTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("home-perf-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    func testHomeRenderLookupsAndUnchangedRefreshBaseline() async throws {
        let catalogApps = (0..<80).map { index in
            CloudApplication(
                id: "app-\(index)",
                name: "应用 \(index)",
                slug: "slug-\(index)",
                marketShortName: "app-\(index)",
                description: "测试应用描述 \(index)",
                websiteUrl: "https://app-\(index).yunle.fun/",
                emoji: "✨",
                category: "效率工具"
            )
        }
        let library = HomeLibrary(directory: directory.appendingPathComponent("home"), accountID: "perf-user")
        for app in catalogApps.prefix(40) {
            library.add(app)
        }
        for app in catalogApps.prefix(4) {
            library.setPinned(app, true)
        }
        _ = library.createFolder(named: "工具", with: ["app-4", "app-5", "app-6", "app-7"], at: "app-4")
        _ = library.createFolder(named: "娱乐", with: ["app-8", "app-9", "app-10", "app-11"], at: "app-8")
        _ = library.createFolder(named: "开发", with: ["app-12", "app-13", "app-14", "app-15"], at: "app-12")
        for app in catalogApps.prefix(40) {
            library.recordUse(app)
        }
        library.updateCatalog(catalogApps)

        let remote = RemoteHomeScreen(
            revision: String(repeating: "a", count: 64),
            configuration: library.snapshot.configuration
        )
        try library.adopt(remote)

        let catalogURL = directory.appendingPathComponent("catalog.json")
        let catalog = CatalogStore(service: PerfCatalogService(items: catalogApps), cacheURL: catalogURL)
        await catalog.load()
        library.updateCatalog(catalog.applications, markingMissingPublicAppsUnavailable: true)

        var state = AccountVaultState()
        state.activeID = "perf-user"
        state.accounts = [
            SavedAccount(
                user: AccountUser(id: "perf-user", name: "性能测试"),
                credential: AccountCredential(
                    accessToken: "perf-token",
                    refreshToken: "perf-refresh",
                    expiresAt: Date().addingTimeInterval(3600)
                )
            )
        ]
        let vault = PerfMemoryVault(data: try JSONEncoder().encode(state))
        let accounts = AccountStore(session: AccountSession(api: PerfAuthService(), vault: vault))
        await accounts.restore()

        let sync = HomeSyncCoordinator(
            accounts: accounts,
            library: library,
            service: PerfHomeSyncService(remote: remote),
            monitorNetwork: false
        )
        await sync.synchronize()
        XCTAssertEqual(sync.phase, .idle)

        // Phase A: simulate 10 HomeView body lookup passes.
        let renderStart = DispatchTime.now().uptimeNanoseconds
        var visibleCount = 0
        for _ in 0..<10 {
            let installed = library.installedApplications
            let dock = library.dockApplications
            let recent = library.recentApplications(limit: 4)
            let pinned = library.pinnedKeys
            let mainApps = library.snapshot.dockVisible ? installed.filter { !pinned.contains($0.homeKey) } : installed
            let items = HomeGridItem.items(mainApps, folders: library.snapshot.configuration.folders)
            for app in dock + recent {
                if library.contains(app) { visibleCount += 1 }
                if library.isPinned(app) { visibleCount += 1 }
                if library.folderByAppKey[app.homeKey] != nil { visibleCount += 1 }
            }
            for item in items {
                if case .app(let app) = item {
                    if library.contains(app) { visibleCount += 1 }
                    if library.contains(app) { visibleCount += 1 }
                    if library.isPinned(app) { visibleCount += 1 }
                    if library.folderByAppKey[app.homeKey] != nil { visibleCount += 1 }
                    if library.contains(app) { visibleCount += 1 }
                }
            }
        }
        let renderUs = (DispatchTime.now().uptimeNanoseconds - renderStart) / 1_000
        XCTAssertGreaterThan(visibleCount, 0)

        // Phase B: unchanged pull-to-refresh cycle.
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: library.fileURL.path)

        var libraryPublications = 0
        var catalogPublications = 0
        var accountPublications = 0
        let c1 = library.objectWillChange.sink { _ in libraryPublications += 1 }
        let c2 = catalog.objectWillChange.sink { _ in catalogPublications += 1 }
        let c3 = accounts.objectWillChange.sink { _ in accountPublications += 1 }
        defer { c1.cancel(); c2.cancel(); c3.cancel() }

        let refreshStart = DispatchTime.now().uptimeNanoseconds
        await catalog.load()
        library.updateCatalog(catalog.applications, markingMissingPublicAppsUnavailable: catalog.error == nil && catalog.successfulLoadID != nil)
        await sync.recheck()
        let refreshUs = (DispatchTime.now().uptimeNanoseconds - refreshStart) / 1_000

        let modifiedAfter = try FileManager.default.attributesOfItem(atPath: library.fileURL.path)[.modificationDate] as? Date
        let didRewriteLibraryFile = modifiedAfter != stamp

        print("PERF_HOME render_us=\(renderUs) refresh_us=\(refreshUs) lib_pub=\(libraryPublications) cat_pub=\(catalogPublications) acct_pub=\(accountPublications) lib_disk_write=\(didRewriteLibraryFile)")

        XCTAssertEqual(libraryPublications, 0, "Unchanged refresh must not publish HomeLibrary changes")
        XCTAssertEqual(catalogPublications, 2, "Unchanged live catalog refresh must only publish loading start/end")
        XCTAssertEqual(accountPublications, 0, "Unchanged authorization check must not publish AccountStore overview")
        XCTAssertFalse(didRewriteLibraryFile, "Unchanged refresh must not rewrite HomeLibrary to disk")
    }

    func testDeferredLogsSurviveImmediateAccountSwitch() {
        let store = DiagnosticLogStore(directory: directory.appendingPathComponent("logs"), deferDiskWrites: true)
        store.record(.info, message: "catalog.updated")
        store.activateAccount("another")
        XCTAssertTrue(store.entries.isEmpty)
        store.activateAccount(nil)
        XCTAssertEqual(store.entries.map(\.message), ["catalog.updated"])
    }

    func testDiagnosticLogStoreDeferredWritesSkipMainActorDiskIOAndCoalesce() async throws {
        let logDirectory = directory.appendingPathComponent("logs", isDirectory: true)
        let store = DiagnosticLogStore(directory: logDirectory, deferDiskWrites: true)
        let logFile = logDirectory.appendingPathComponent("guest.json")

        store.record(.info, message: "home.sync.syncing")
        store.record(.info, message: "catalog.updated")
        store.record(.info, message: "home.sync.idle")
        XCTAssertEqual(store.entries.map(\.message), ["home.sync.syncing", "catalog.updated", "home.sync.idle"])

        let deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: logFile.path) && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: logFile.path))

        let reopened = DiagnosticLogStore(directory: logDirectory, deferDiskWrites: false)
        XCTAssertEqual(reopened.entries.map(\.message), ["home.sync.syncing", "catalog.updated", "home.sync.idle"])
        store.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: logFile.path))
    }

    func testIconManifestParseAndSVGDecodeAndPipelineBaseline() async throws {
        // 1. 60-entry CatalogIconManifest parsing
        let manifestEntries = (0..<60).map { index -> [String: Any] in
            let slug = "sample-app-\(index)"
            return [
                "slug": slug,
                "desktopAsset": [
                    "kind": "official",
                    "version": "v1",
                    "usage": "desktop-selected",
                    "thumbnail": [
                        "url": "https://yunlefun-cos-1253292018.cos.ap-shanghai.myqcloud.com/desktop/app-icons/v1/\(slug).webp",
                        "width": 256,
                        "height": 256,
                        "mime": "image/webp",
                        "bytes": 1200,
                        "sha256": String(repeating: "a", count: 64)
                    ],
                    "source": [
                        "kind": "official-source",
                        "url": "https://example.test/icons/\(slug).svg",
                        "sha256": String(repeating: "b", count: 64)
                    ]
                ]
            ]
        }
        let manifestBytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "assets": manifestEntries])

        let manifestStart = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<20 {
            let manifest = try CatalogIconManifest(data: manifestBytes)
            XCTAssertEqual(manifest.assets.count, 60)
        }
        let manifestUs = (DispatchTime.now().uptimeNanoseconds - manifestStart) / 1_000

        // 2. Realistic 60-element SVG decode
        let svgElements = (0..<60).map { i in
            let x = (i % 10) * 9 + 5
            let y = (i / 10) * 14 + 5
            return "<rect id=\"tile-\(i)\" x=\"\(x)\" y=\"\(y)\" width=\"7\" height=\"10\" rx=\"2\" fill=\"#4f46e5\"/>"
        }.joined()
        let svgString = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100\" height=\"100\">\(svgElements)</svg>"
        let svgData = Data(svgString.utf8)

        let svgStart = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<20 {
            let bitmap = try ApplicationImageDecoder.decode(svgData, maximumPixelSize: 128)
            XCTAssertEqual(bitmap.image.width, 128)
        }
        let svgUs = (DispatchTime.now().uptimeNanoseconds - svgStart) / 1_000

        // 3. Warm memory cache lookup & 256 KB download through ApplicationImagePipeline
        let largePNG = try makeNoisyPNG(size: 280)
        XCTAssertGreaterThanOrEqual(largePNG.count, 200_000)

        let host = UUID().uuidString.lowercased() + ".perf-icons.test"
        let fixture = PerfIconFixture(replies: [
            "/small.svg": (200, svgData),
            "/large.png": (200, largePNG)
        ])
        PerfIconProtocol.register(host, fixture: fixture)
        defer { PerfIconProtocol.unregister(host) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PerfIconProtocol.self]
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil

        let cacheDir = directory.appendingPathComponent("icon-cache", isDirectory: true)
        let pipeline = ApplicationImagePipeline(session: URLSession(configuration: config), cacheDirectory: cacheDir)
        let smallCandidate = ApplicationIconCandidate(
            url: URL(string: "https://\(host)/small.svg")!,
            role: .appIcon,
            revision: "v1"
        )
        _ = try await pipeline.load([smallCandidate], pixelSize: 128)

        let lookupStart = DispatchTime.now().uptimeNanoseconds
        var hits = 0
        for _ in 0..<2_000 {
            if pipeline.cachedIcon([smallCandidate], pixelSize: 128) != nil {
                hits += 1
            }
        }
        let cachedIconUs = (DispatchTime.now().uptimeNanoseconds - lookupStart) / 1_000
        XCTAssertEqual(hits, 2_000)

        let largeCandidate = ApplicationIconCandidate(
            url: URL(string: "https://\(host)/large.png")!,
            role: .appIcon,
            revision: "v1"
        )
        let downloadStart = DispatchTime.now().uptimeNanoseconds
        let downloaded = try await pipeline.load([largeCandidate], pixelSize: 128)
        let download256KBUs = (DispatchTime.now().uptimeNanoseconds - downloadStart) / 1_000
        XCTAssertEqual(downloaded.bitmap.image.width, 128)

        print("PERF_ASSETS manifest_us=\(manifestUs) svg_us=\(svgUs) cached_icon_us=\(cachedIconUs) download_256kb_us=\(download256KBUs)")
    }

    func testUnversioned304RevalidationSkipsDiskRewrite() async throws {
        let svgData = Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><rect width="64" height="64" fill="#0ea5e9"/></svg>"##.utf8)
        let host = UUID().uuidString.lowercased() + ".perf-304.test"
        let cacheDir = directory.appendingPathComponent("icon-cache-304", isDirectory: true)
        let candidate = ApplicationIconCandidate(url: URL(string: "https://\(host)/icon.svg")!, role: .appIcon)

        let firstFixture = PerfIconFixture(replies: ["/icon.svg": (200, svgData)], headers: ["ETag": "\"v1\"", "Last-Modified": "Wed, 21 Oct 2015 07:28:00 GMT"])
        PerfIconProtocol.register(host, fixture: firstFixture)
        defer { PerfIconProtocol.unregister(host) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PerfIconProtocol.self]
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil

        let writer = ApplicationImagePipeline(session: URLSession(configuration: config), cacheDirectory: cacheDir)
        let loaded = try await writer.load([candidate], pixelSize: 128)
        XCTAssertEqual(loaded.bitmap.image.width, 128)

        let files = try FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)
        let cacheFile = try XCTUnwrap(files.first)
        let inodeBefore = (try FileManager.default.attributesOfItem(atPath: cacheFile.path)[.systemFileNumber] as? NSNumber)?.uint64Value

        let unchangedFixture = PerfIconFixture(replies: ["/icon.svg": (304, Data())])
        PerfIconProtocol.register(host, fixture: unchangedFixture)
        let reopened = ApplicationImagePipeline(session: URLSession(configuration: config), cacheDirectory: cacheDir)
        let revalidated = try await reopened.load([candidate], pixelSize: 128)
        XCTAssertEqual(revalidated.bitmap.image.width, 128)

        let inodeAfter = (try FileManager.default.attributesOfItem(atPath: cacheFile.path)[.systemFileNumber] as? NSNumber)?.uint64Value
        XCTAssertEqual(inodeAfter, inodeBefore, "Unchanged 304 revalidation must not atomically rewrite the disk cache file")
    }

    private func makeNoisyPNG(size: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        var state: UInt32 = 0x12345678
        for i in stride(from: 0, to: bytes.count, by: 4) {
            state = state &* 1664525 &+ 1013904223
            bytes[i] = UInt8(truncatingIfNeeded: state >> 24)
            bytes[i + 1] = UInt8(truncatingIfNeeded: state >> 16)
            bytes[i + 2] = UInt8(truncatingIfNeeded: state >> 8)
            bytes[i + 3] = 255
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}

private struct PerfCatalogService: CatalogServing {
    let items: [CloudApplication]
    func applications() async throws -> [CloudApplication] { items }
}

private actor PerfHomeSyncService: HomeSyncServing {
    let remote: RemoteHomeScreen
    init(remote: RemoteHomeScreen) { self.remote = remote }
    func load(identity: AuthorizedAccount) async throws -> RemoteHomeScreen { remote }
    func save(_ write: HomeScreenWrite, identity: AuthorizedAccount) async throws -> RemoteHomeScreen { remote }
}

private final class PerfMemoryVault: AccountVault, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    init(data: Data?) { self.data = data }
    func read() throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        return data
    }
    func write(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        self.data = data
    }
}

private struct PerfAuthService: AccountAuthenticating {
    func exchangeAuthorizationCode(_ request: OidcSignInRequest, deviceID: String) async throws -> AuthTokenResponse {
        throw AccountError.unavailable
    }
    func refresh(_ refreshToken: String, deviceID: String) async throws -> AuthTokenResponse {
        throw AccountError.unavailable
    }
    func user(accessToken: String, deviceID: String) async throws -> AccountUser {
        AccountUser(id: "perf-user", name: "性能测试")
    }
    func signOut(accessToken: String, deviceID: String) async throws {}
    func updateProfile(userID: String, name: String, description: String, accessToken: String, deviceID: String) async throws {}
}

private final class PerfIconFixture: @unchecked Sendable {
    let replies: [String: (Int, Data)]
    let headers: [String: String]
    init(replies: [String: (Int, Data)], headers: [String: String] = [:]) {
        self.replies = replies
        self.headers = headers
    }
    func reply(for path: String) -> (Int, Data) { replies[path] ?? (404, Data()) }
}

private final class PerfIconProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var fixtures: [String: PerfIconFixture] = [:]

    static func register(_ host: String, fixture: PerfIconFixture) {
        lock.lock(); defer { lock.unlock() }
        fixtures[host] = fixture
    }

    static func unregister(_ host: String) {
        lock.lock(); defer { lock.unlock() }
        fixtures.removeValue(forKey: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        lock.lock(); defer { lock.unlock() }
        return fixtures[host] != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        Self.lock.lock()
        let fixture = Self.fixtures[host]
        Self.lock.unlock()
        let (status, data) = fixture?.reply(for: request.url?.path ?? "") ?? (404, Data())
        var allHeaders = fixture?.headers ?? [:]
        allHeaders["Content-Length"] = String(data.count)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: allHeaders
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
