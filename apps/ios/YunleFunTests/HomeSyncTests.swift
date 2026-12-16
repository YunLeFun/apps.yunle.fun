import CoreSpotlight
import XCTest
@testable import YunleFun

@MainActor
final class HomeSyncTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    func testRestoresAllReferencesWithoutDroppingUnknownAppsOrChoosingAmbiguousSlugs() async throws {
        let remote = cloud("a", installed: ["old-cook", "unknown", "ambiguous"], dock: ["dock-only"], recent: ["unknown", "old-cook"])
        let service = HomeTestService(remote: remote)
        let library = HomeLibrary(directory: directory, accountID: "a")
        library.updateCatalog([
            CloudApplication(id: "canonical-cook", name: "食用手册", slug: "old-cook"),
            CloudApplication(id: "one", name: "同名应用一", slug: "ambiguous"),
            CloudApplication(id: "two", name: "同名应用二", slug: "ambiguous"),
        ])
        let sync = coordinator(library, service)
        await sync.synchronize()
        XCTAssertEqual(library.snapshot.configuration, remote.configuration)
        XCTAssertEqual(library.snapshot.applications.map(\.homeKey), ["old-cook", "unknown", "ambiguous"])
        XCTAssertEqual(library.snapshot.applications.first?.id, "canonical-cook")
        XCTAssertTrue(library.snapshot.applications[1].isUnavailable == true)
        XCTAssertTrue(library.snapshot.applications[2].isUnavailable == true)
        XCTAssertFalse(library.snapshot.hasPendingChanges)
        let saves = await service.writes
        XCTAssertTrue(saves.isEmpty)
    }

    // A synthetic payload is relayed by the local test harness, never by an account API.
    func testAndroidLayoutRoundTrip() throws {
        guard let stage = ProcessInfo.processInfo.environment["YLF_LAYOUT_RELAY"] else {
            throw XCTSkip("Run the isolated two-platform layout relay")
        }
        let library = HomeLibrary(directory: directory, accountID: "fixture")
        if stage == "emit" {
            for id in ["a", "b", "c", "d"] {
                library.add(CloudApplication(id: id, name: id))
            }
            let folder = try XCTUnwrap(library.createFolder(named: "日常", with: ["a", "b"], at: "a"))
            library.setPinned(CloudApplication(id: "c", name: "c"), true)
            library.setPinned(CloudApplication(id: "d", name: "d"), true)
            let initial = RemoteHomeScreen(revision: String(repeating: "a", count: 64),
                                           configuration: library.snapshot.configuration)
            try initial.validate()
            let data = try JSONEncoder().encode(initial)
            print("YLF_SYNTHETIC_LAYOUT=\(folder):\(data.base64EncodedString())")
        } else {
            let parts = stage.split(separator: ":")
            guard parts.count == 2 else { return XCTFail("Missing relay response") }
            let data = try XCTUnwrap(Data(base64Encoded: String(parts[1])))
            let remote = try JSONDecoder().decode(RemoteHomeScreen.self, from: data)
            try remote.validate()
            try library.adopt(remote)
            let restored = HomeLibrary(directory: directory, accountID: "fixture").snapshot.configuration
            XCTAssertEqual(restored.installedApps.map(\.appId), ["b", "a", "c", "d"])
            XCTAssertEqual(restored.dockApps.map(\.appId), ["d", "c"])
            XCTAssertEqual(restored.folders, [HomeFolder(id: String(parts[0]), name: "跨端", appIds: ["b", "a"])])
        }
    }

    func testSpotlightOnlyRoutesPublicSearchAction() {
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: "unrelated"]
        XCTAssertNil(SpotlightSearch.route(for: activity))
        let item = SpotlightSearch.item()
        XCTAssertEqual(item.attributeSet.title, "搜索云应用")
        XCTAssertNil(item.attributeSet.contentURL)
        activity.userInfo = [CSSearchableItemActivityIdentifier: item.uniqueIdentifier]
        XCTAssertEqual(SpotlightSearch.route(for: activity)?.absoluteString, "yunlefun://search")
    }

    func testSearchUsesOfflineAppsAndDeduplicatesPublicMatches() {
        let local = CloudApplication(id: "one", name: "本机便笺")
        let publicApp = CloudApplication(id: "one", name: "公开便笺")
        let apps = HomeResults.results(local: [local, local], catalog: [publicApp], term: "便笺")
        XCTAssertEqual(apps.map(\.name), ["本机便笺"])
        XCTAssertTrue(HomeResults.results(local: [local], catalog: [], term: "无结果").isEmpty)
    }

    func testLayoutUndoPersistsAndDoesNotFollowIdentity() {
        let library = HomeLibrary(directory: directory, accountID: "a")
        let app = CloudApplication(id: "notes", name: "便笺")
        library.add(app)
        library.setPinned(app, true)
        XCTAssertTrue(library.canUndoLayout)
        library.undoLayout()
        XCTAssertFalse(library.isPinned(app))
        XCTAssertTrue(library.contains(app))
        XCTAssertFalse(HomeLibrary(directory: directory, accountID: "a").isPinned(app))
        library.remove(app)
        library.activateAccount("b")
        XCTAssertFalse(library.canUndoLayout)
        library.undoLayout()
        XCTAssertFalse(library.contains(app))
    }

    func testOfflineChangesKeepTheirRetryIdentityAcrossRestartAndAccounts() async throws {
        let library = HomeLibrary(directory: directory, accountID: "a")
        library.add(CloudApplication(id: "a-app", name: "离线应用"))
        let mutationId = library.snapshot.mutationId
        let service = HomeTestService(remote: cloud(nil), loadFailure: URLError(.notConnectedToInternet))
        let sync = coordinator(library, service)
        await sync.synchronize()
        guard case .failed = sync.phase else { return XCTFail("Offline is an explicit retryable state") }
        let reopened = HomeLibrary(directory: directory, accountID: "a")
        XCTAssertEqual(reopened.snapshot.mutationId, mutationId)
        XCTAssertEqual(reopened.snapshot.applications.map(\.id), ["a-app"])
        XCTAssertTrue(reopened.snapshot.hasPendingChanges)
        reopened.activateAccount("b")
        XCTAssertTrue(reopened.snapshot.applications.isEmpty)
    }

    func testFirstSyncConflictRequiresAChoiceAndKeepsARecoveryCopy() async throws {
        let remote = cloud("b", installed: ["cloud-app"])
        let service = HomeTestService(remote: remote)
        let library = HomeLibrary(directory: directory, accountID: "a")
        library.add(CloudApplication(id: "local-app", name: "本地应用"))
        let original = library.snapshot.configuration
        let sync = coordinator(library, service)
        await sync.synchronize()
        guard case .conflict(let conflict) = sync.phase else { return XCTFail("Both versions must remain available") }
        XCTAssertEqual(library.snapshot.configuration, original)
        await sync.resolve(.cloud, conflict: conflict)
        XCTAssertEqual(library.snapshot.configuration, remote.configuration)
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".conflict-") }
        XCTAssertEqual(backups.count, 1)
        let backup = try JSONDecoder().decode(HomeLibrarySnapshot.self, from: Data(contentsOf: XCTUnwrap(backups.first)))
        XCTAssertEqual(backup.configuration, original)
        XCTAssertTrue(backup.hasPendingChanges)
    }

    func testUploadAcknowledgementNeverOverwritesEditsMadeDuringUpload() async throws {
        let gate = HomeTestGate()
        let service = HomeTestService(remote: cloud(nil), saveGate: gate)
        let library = HomeLibrary(directory: directory, accountID: "a")
        library.setAutoSyncEnabled(false)
        try library.adopt(cloud(nil))
        library.add(CloudApplication(id: "first", name: "第一个应用"))
        let sync = coordinator(library, service)
        let upload = Task { await sync.synchronize() }
        await gate.waitUntilEntered()
        library.add(CloudApplication(id: "second", name: "后来添加"))
        let latestMutation = library.snapshot.mutationId
        await gate.open()
        await upload.value
        XCTAssertEqual(library.snapshot.applications.map(\.id), ["first", "second"])
        XCTAssertEqual(library.snapshot.mutationId, latestMutation)
        XCTAssertTrue(library.snapshot.hasPendingChanges)
        XCTAssertEqual(library.snapshot.base?.configuration.installedApps.map(\.appId), ["first"])
        await sync.synchronize()
        XCTAssertFalse(library.snapshot.hasPendingChanges)
        let writes = await service.writes
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes.last?.configuration.installedApps.map(\.appId), ["first", "second"])
    }

    func testLateResponseCannotEnterAnotherAccountsNamespace() async throws {
        let gate = HomeTestGate()
        let service = HomeTestService(remote: cloud("a", installed: ["private-a"]), loadGate: gate)
        let library = HomeLibrary(directory: directory, accountID: "a")
        let auth = HomeTestAuthorizer("a")
        let sync = HomeSyncCoordinator(accounts: auth, library: library, service: service, monitorNetwork: false)
        let loading = Task { await sync.synchronize() }
        await gate.waitUntilEntered()
        library.activateAccount("b")
        auth.user = AccountUser(id: "b")
        library.setAutoSyncEnabled(false)
        sync.identityChanged()
        await gate.open()
        await loading.value
        XCTAssertTrue(library.snapshot.applications.isEmpty)
        XCTAssertNil(library.snapshot.base)
        XCTAssertEqual(sync.phase, .idle)
    }

    func testDisablingSyncDiscardsAnAlreadyRunningRead() async throws {
        let gate = HomeTestGate()
        let service = HomeTestService(remote: cloud("a", installed: ["remote"]), loadGate: gate)
        let library = HomeLibrary(directory: directory, accountID: "a")
        let sync = coordinator(library, service)
        let loading = Task { await sync.synchronize() }
        await gate.waitUntilEntered()
        library.setSyncEnabled(false)
        await gate.open()
        await loading.value
        XCTAssertTrue(library.snapshot.applications.isEmpty)
        XCTAssertEqual(sync.phase, .idle)
    }

    func testUnauthorizedRequestRefreshesOnceWithoutChangingTheOwner() async {
        let auth = HomeTestAuthorizer("a")
        let service = HomeTestService(remote: cloud("a"), unauthorizedOnce: true)
        let library = HomeLibrary(directory: directory, accountID: "a")
        let sync = HomeSyncCoordinator(accounts: auth, library: library, service: service, monitorNetwork: false)
        await sync.synchronize()
        XCTAssertEqual(auth.refreshRequests, [false, true])
        XCTAssertEqual(sync.phase, .idle)
        XCTAssertNotNil(library.snapshot.base)
    }

    func testChangingLocalDataWhileComparingPreventsAnOutdatedCloudChoice() async {
        let service = HomeTestService(remote: cloud("a", installed: ["remote"]))
        let library = HomeLibrary(directory: directory, accountID: "a")
        library.add(CloudApplication(id: "first", name: "第一个"))
        let sync = coordinator(library, service)
        await sync.synchronize()
        guard case .conflict(let conflict) = sync.phase else { return XCTFail() }
        library.add(CloudApplication(id: "second", name: "第二个"))
        await sync.resolve(.cloud, conflict: conflict)
        XCTAssertEqual(library.snapshot.applications.map(\.id), ["first", "second"])
        guard case .conflict(let refreshed) = sync.phase else { return XCTFail() }
        XCTAssertNotEqual(refreshed.id, conflict.id)
    }

    func testVersionOneMigrationPreservesOrderAndUnknownTimestamps() throws {
        let data = Data(#"{"version":1,"applications":[{"_id":"legacy","name":"旧应用"}],"recentIDs":["legacy","missing"]}"#.utf8)
        let state = try JSONDecoder().decode(HomeLibrarySnapshot.self, from: data)
        XCTAssertEqual(state.version, 3)
        XCTAssertEqual(state.applications.map(\.id), ["legacy"])
        XCTAssertEqual(state.recentIDs, ["legacy", "missing"])
        XCTAssertEqual(state.configuration.recentApps.map(\.usedAt), [0, 0])
        XCTAssertTrue(state.hasPendingChanges)
        XCTAssertThrowsError(try JSONDecoder().decode(HomeLibrarySnapshot.self, from: Data(#"{"version":4}"#.utf8)))
    }

    func testDockAndLegacyRemovalKeepTheCloudReference() throws {
        let library = HomeLibrary(directory: directory)
        let app = CloudApplication(id: "record", name: "旧应用", slug: "legacy")
        library.updateCatalog([app])
        try library.adopt(cloud("a", installed: ["legacy"], dock: ["legacy"], recent: ["legacy"]))
        XCTAssertTrue(library.contains(app))
        library.remove(app)
        XCTAssertTrue(library.snapshot.configuration.installedApps.isEmpty)
        XCTAssertTrue(library.snapshot.configuration.dockApps.isEmpty)
        XCTAssertTrue(library.snapshot.configuration.recentApps.isEmpty)
        for index in 0..<5 { library.setPinned(CloudApplication(id: String(index), name: "应用"), true) }
        XCTAssertEqual(library.snapshot.dockApplications.count, 4)
    }

    private func coordinator(_ library: HomeLibrary, _ service: HomeTestService) -> HomeSyncCoordinator {
        HomeSyncCoordinator(accounts: HomeTestAuthorizer("a"), library: library, service: service, monitorNetwork: false)
    }

    func testTwoLocalClientsSyncTheSourceAndAnExplicitMarketSelection() async throws {
        let first = HomeLibrary(directory: directory.appendingPathComponent("one"), accountID: "a")
        first.setAutoSyncEnabled(false)
        let service = HomeTestService(remote: cloud(nil))
        first.add(CloudApplication(id: "cook", name: "作者版本", websiteUrl: "https://author.invalid/", personalMarketOwnerLogin: "Author"))
        let sync = coordinator(first, service)
        await sync.synchronize()
        XCTAssertFalse(first.snapshot.hasPendingChanges)
        let second = HomeLibrary(directory: directory.appendingPathComponent("two"), accountID: "a")
        second.setAutoSyncEnabled(false)
        let secondSync = coordinator(second, service)
        await secondSync.synchronize()
        XCTAssertEqual(second.snapshot.configuration.applicationSources, first.snapshot.configuration.applicationSources)
        XCTAssertEqual(second.snapshot.applications.first?.personalMarketOwnerLogin, "Author")
        XCTAssertNil(second.snapshot.applications.first?.launchURL)
        first.add(CloudApplication(id: "cook", name: "市场版本", websiteUrl: "https://market.invalid/"))
        await sync.synchronize()
        await secondSync.synchronize()
        XCTAssertTrue(second.snapshot.configuration.applicationSources.isEmpty)
        XCTAssertNil(second.snapshot.applications.first?.personalMarketOwnerLogin)
    }

    func testOlderServerKeepsSourceOnlyChangesPendingWithAnExplicitError() async throws {
        let library = HomeLibrary(directory: directory, accountID: "a")
        library.setAutoSyncEnabled(false)
        let old = RemoteHomeScreen(schemaVersion: 2, revision: nil, configuration: HomeConfiguration())
        library.add(CloudApplication(id: "cook", name: "作者版本", personalMarketOwnerLogin: "Author"))
        let mutation = library.snapshot.mutationId
        let service = HomeTestService(remote: old)
        let sync = coordinator(library, service)
        await sync.synchronize()
        XCTAssertEqual(sync.phase, .failed(ServiceFailure(message: HomeSyncError.unsupportedSchema.localizedDescription)))
        XCTAssertEqual(library.snapshot.mutationId, mutation)
        XCTAssertTrue(library.snapshot.hasPendingChanges)
        let writes = await service.writes
        XCTAssertTrue(writes.isEmpty, "Do not send a schema 3 payload to a server declaring only schema 2")
    }

    func testSourceOnlyConflictKeepsBothVersionsAndBacksUpTheDeviceSelection() async throws {
        let library = HomeLibrary(directory: directory, accountID: "a")
        library.setAutoSyncEnabled(false)
        let base = cloud("a", installed: ["cook"])
        try library.adopt(base)
        library.add(CloudApplication(id: "cook", name: "本机作者", personalMarketOwnerLogin: "LocalAuthor"))
        let local = library.snapshot
        var remoteContent = base.configuration
        remoteContent.applicationSources = [.init(appId: "cook", ownerLogin: "RemoteAuthor")]
        let remote = RemoteHomeScreen(revision: String(repeating: "b", count: 64), configuration: remoteContent)
        let sync = coordinator(library, HomeTestService(remote: remote))
        await sync.synchronize()
        guard case .conflict(let conflict) = sync.phase else { return XCTFail("A source-only change must not silently choose a revision") }
        await sync.resolve(.cloud, conflict: conflict)
        XCTAssertEqual(library.snapshot.applications.first?.personalMarketOwnerLogin, "RemoteAuthor")
        XCTAssertNil(library.snapshot.applications.first?.launchURL)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first { $0.lastPathComponent.contains(".conflict-") })
        XCTAssertEqual(try JSONDecoder().decode(HomeLibrarySnapshot.self, from: Data(contentsOf: file)), local)
    }
    private func cloud(_ revision: String?, installed: [String] = [], dock: [String] = [], recent: [String] = []) -> RemoteHomeScreen {
        RemoteHomeScreen(revision: revision.map { String(repeating: $0, count: 64) },
                         configuration: HomeConfiguration(installedApps: installed.map { HomeAppReference(appId: $0) },
                                                          dockApps: dock.map { HomeAppReference(appId: $0) },
                                                          recentApps: recent.map { HomeRecentReference(appId: $0, usedAt: 10) },
                                                          updatedAt: revision == nil ? 0 : 100))
    }

    func testSourceResponseCannotBeAppliedAfterAnAccountRoundTrip() async throws {
        let library = HomeLibrary(directory: directory, accountID: "a")
        library.setAutoSyncEnabled(false)
        library.add(CloudApplication(id: "cook", name: "本机版本", personalMarketOwnerLogin: "LocalAuthor"))
        let local = library.snapshot
        let gate = HomeTestGate()
        let remote = RemoteHomeScreen(revision: String(repeating: "a", count: 64),
                                      configuration: HomeConfiguration(installedApps: [.init(appId: "cook")], applicationSources: [.init(appId: "cook", ownerLogin: "LateAuthor")]))
        let auth = HomeTestAuthorizer("a")
        let sync = HomeSyncCoordinator(accounts: auth, library: library, service: HomeTestService(remote: remote, loadGate: gate), monitorNetwork: false)
        let loading = Task { await sync.synchronize() }
        await gate.waitUntilEntered()
        library.activateAccount("b"); auth.user = AccountUser(id: "b"); sync.identityChanged()
        library.activateAccount("a"); auth.user = AccountUser(id: "a"); sync.identityChanged()
        await gate.open(); await loading.value
        XCTAssertEqual(library.snapshot, local)
        XCTAssertEqual(library.snapshot.applications.first?.personalMarketOwnerLogin, "LocalAuthor")
    }

    // MARK: Guest iCloud sync

    func testGuestICloudUploadsAndASecondDeviceAdoptsIt() async throws {
        let store = HomeTestKeyValueStore()
        let first = HomeLibrary(directory: directory.appendingPathComponent("first"))
        first.add(CloudApplication(id: "guest-app", name: "访客应用"))
        let firstSync = guestCoordinator(first, iCloud(store))
        await firstSync.synchronize()
        XCTAssertEqual(firstSync.phase, .idle)
        XCTAssertFalse(first.snapshot.hasPendingChanges)
        XCTAssertNotNil(store.values[HomeICloudSync.recordKey])

        let second = HomeLibrary(directory: directory.appendingPathComponent("second"))
        let secondSync = guestCoordinator(second, iCloud(store))
        await secondSync.synchronize()
        XCTAssertEqual(second.snapshot.configuration, first.snapshot.configuration)
        XCTAssertEqual(second.snapshot.base?.revision, first.snapshot.base?.revision)
    }

    func testGuestICloudNeverSilentlyReplacesALayoutItWasNotComparedWith() async throws {
        let store = HomeTestKeyValueStore()
        let first = HomeLibrary(directory: directory.appendingPathComponent("first"))
        first.add(CloudApplication(id: "first-app", name: "第一台"))
        await guestCoordinator(first, iCloud(store)).synchronize()

        let second = HomeLibrary(directory: directory.appendingPathComponent("second"))
        second.add(CloudApplication(id: "second-app", name: "第二台"))
        let original = second.snapshot.configuration
        let sync = guestCoordinator(second, iCloud(store))
        await sync.synchronize()
        guard case .conflict(let conflict) = sync.phase else { return XCTFail("Both guest layouts must stay available") }
        XCTAssertNil(conflict.accountID)
        XCTAssertEqual(second.snapshot.configuration, original)
        await sync.resolve(.device, conflict: conflict)
        XCTAssertEqual(sync.phase, .idle)
        let stored = try JSONDecoder().decode(RemoteHomeScreen.self, from: XCTUnwrap(store.values[HomeICloudSync.recordKey]))
        XCTAssertTrue(original.hasSameContent(as: stored.configuration))
    }

    func testEmptyICloudNeverErasesTheGuestLayout() async throws {
        let store = HomeTestKeyValueStore()
        let library = HomeLibrary(directory: directory)
        library.add(CloudApplication(id: "kept", name: "保留的应用"))
        let sync = guestCoordinator(library, iCloud(store))
        await sync.synchronize()
        store.values = [:]
        await sync.synchronize()
        XCTAssertEqual(library.snapshot.applications.map(\.id), ["kept"])
        XCTAssertFalse(library.snapshot.hasPendingChanges)
        XCTAssertNotNil(store.values[HomeICloudSync.recordKey])
    }

    func testAnotherICloudAccountIsComparedInsteadOfAdopted() async throws {
        let store = HomeTestKeyValueStore()
        var appleID = Data("apple-id-a".utf8)
        let library = HomeLibrary(directory: directory)
        library.add(CloudApplication(id: "mine", name: "本机应用"))
        let sync = guestCoordinator(library, iCloud(store, identity: { appleID }))
        await sync.synchronize()
        XCTAssertFalse(library.snapshot.hasPendingChanges)
        let original = library.snapshot.configuration

        let other = HomeTestKeyValueStore()
        _ = try iCloud(other).save(HomeScreenWrite(baseRevision: nil, mutationId: UUID().uuidString,
                                                   configuration: HomeConfiguration(installedApps: [.init(appId: "theirs")])))
        store.values = other.values
        appleID = Data("apple-id-b".utf8)
        await sync.synchronize()
        guard case .conflict = sync.phase else { return XCTFail("A different iCloud account must not replace the layout") }
        XCTAssertEqual(library.snapshot.configuration, original)
    }

    func testGuestICloudReportsUnavailableAndStaysOffUntilEnabled() async throws {
        let store = HomeTestKeyValueStore()
        let library = HomeLibrary(directory: directory)
        library.add(CloudApplication(id: "local", name: "本机应用"))
        let off = iCloud(store)
        off.isEnabled = false
        let idle = guestCoordinator(library, off)
        await idle.synchronize()
        XCTAssertFalse(idle.isActive)
        XCTAssertEqual(idle.message, "iCloud 同步已关闭")
        XCTAssertTrue(store.values.isEmpty)

        let signedOut = guestCoordinator(library, iCloud(store, identity: { nil }))
        await signedOut.synchronize()
        XCTAssertEqual(signedOut.phase, .failed(ServiceFailure(message: HomeSyncError.iCloudUnavailable.localizedDescription)))
        XCTAssertTrue(store.values.isEmpty)
        XCTAssertTrue(library.snapshot.hasPendingChanges)
    }

    func testSignedInAccountsNeverWriteToICloud() async throws {
        let store = HomeTestKeyValueStore()
        let library = HomeLibrary(directory: directory, accountID: "a")
        library.add(CloudApplication(id: "account-app", name: "账号应用"))
        let service = HomeTestService(remote: cloud(nil))
        let sync = HomeSyncCoordinator(accounts: HomeTestAuthorizer("a"), library: library, service: service,
                                       iCloud: iCloud(store), monitorNetwork: false)
        await sync.synchronize()
        let writes = await service.writes
        XCTAssertEqual(writes.count, 1)
        XCTAssertTrue(store.values.isEmpty)
    }

    func testICloudRetryOfALandedWriteReturnsTheStoredCopy() throws {
        let sync = iCloud(HomeTestKeyValueStore())
        let write = HomeScreenWrite(baseRevision: nil, mutationId: UUID().uuidString,
                                    configuration: HomeConfiguration(installedApps: [.init(appId: "one")]))
        let saved = try sync.save(write)
        XCTAssertEqual(try sync.save(write), saved)
        let stale = HomeScreenWrite(baseRevision: nil, mutationId: UUID().uuidString,
                                    configuration: HomeConfiguration(installedApps: [.init(appId: "two")]))
        XCTAssertThrowsError(try sync.save(stale)) { error in
            guard case HomeSyncError.conflict(let current) = error else { return XCTFail("Stale writes must conflict") }
            XCTAssertEqual(current, saved)
        }
    }

    func testScheduleIfStaleSkipsRecentIdleSyncButRunsWhenStaleOrDirtyOrFailed() async throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let library = HomeLibrary(directory: directory, accountID: "a")
        let service = HomeTestService(remote: cloud("a", installed: ["app-1"]))
        let sync = HomeSyncCoordinator(accounts: HomeTestAuthorizer("a"), library: library, service: service,
                                       monitorNetwork: false, now: { now })
        await sync.synchronize()
        XCTAssertEqual(sync.phase, .idle)
        let initialLoads = await service.loadCount
        XCTAssertEqual(initialLoads, 1)

        // Within maxAge while idle and clean: no scheduled sync.
        now = now.addingTimeInterval(30)
        sync.scheduleIfStale(maxAge: 60)
        try await Task.sleep(nanoseconds: 650_000_000)
        let afterFreshSchedule = await service.loadCount
        XCTAssertEqual(afterFreshSchedule, 1)

        // Past maxAge: schedules sync.
        now = now.addingTimeInterval(31)
        sync.scheduleIfStale(maxAge: 60)
        try await Task.sleep(nanoseconds: 700_000_000)
        let afterStaleSchedule = await service.loadCount
        XCTAssertEqual(afterStaleSchedule, 2)

        // Pending local changes within maxAge: still schedules sync.
        now = now.addingTimeInterval(10)
        library.add(CloudApplication(id: "app-2", name: "新应用"))
        sync.scheduleIfStale(maxAge: 60)
        try await Task.sleep(nanoseconds: 700_000_000)
        let writesAfterEdit = await service.writes.count
        XCTAssertEqual(writesAfterEdit, 1)

        // Failed phase within maxAge: still schedules sync.
        let failingService = HomeTestService(remote: cloud("b"), loadFailure: URLError(.notConnectedToInternet))
        let failingSync = HomeSyncCoordinator(accounts: HomeTestAuthorizer("a"), library: library, service: failingService,
                                              monitorNetwork: false, now: { now })
        await failingSync.synchronize()
        guard case .failed = failingSync.phase else { return XCTFail("Expected failed phase") }
        failingSync.scheduleIfStale(maxAge: 60)
        try await Task.sleep(nanoseconds: 700_000_000)
        let failedLoads = await failingService.loadCount
        XCTAssertEqual(failedLoads, 2)
    }

    func testPersistedLastSyncedAtSkipsColdLaunchSyncWhenFreshAndClean() async throws {
        let suite = "HomeSyncTests.persisted.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let libraryDir = directory.appendingPathComponent("persisted")
        let firstLibrary = HomeLibrary(directory: libraryDir, accountID: "a")
        let firstService = HomeTestService(remote: cloud("a", installed: ["app-1"]))
        let firstSync = HomeSyncCoordinator(accounts: HomeTestAuthorizer("a"), library: firstLibrary, service: firstService,
                                            monitorNetwork: false, lastSyncedDefaults: defaults, now: { now })
        await firstSync.synchronize()
        let firstLoads = await firstService.loadCount
        XCTAssertEqual(firstLoads, 1)

        // Relaunch within maxAge with persisted base and no pending changes: skips scheduled sync.
        now = now.addingTimeInterval(60)
        let relaunchedLibrary = HomeLibrary(directory: libraryDir, accountID: "a")
        let relaunchedService = HomeTestService(remote: cloud("a", installed: ["app-1"]))
        let relaunchedSync = HomeSyncCoordinator(accounts: HomeTestAuthorizer("a"), library: relaunchedLibrary, service: relaunchedService,
                                                 monitorNetwork: false, lastSyncedDefaults: defaults, now: { now })
        relaunchedSync.scheduleIfStale(maxAge: 300)
        try await Task.sleep(nanoseconds: 650_000_000)
        let freshRelaunchLoads = await relaunchedService.loadCount
        XCTAssertEqual(freshRelaunchLoads, 0)

        // Pending local edits still sync even when timestamp is fresh.
        relaunchedLibrary.add(CloudApplication(id: "app-2", name: "新应用"))
        relaunchedSync.scheduleIfStale(maxAge: 300)
        try await Task.sleep(nanoseconds: 700_000_000)
        let dirtyWrites = await relaunchedService.writes.count
        XCTAssertEqual(dirtyWrites, 1)

        // Stale relaunch past maxAge runs sync again.
        now = now.addingTimeInterval(301)
        let staleLibrary = HomeLibrary(directory: libraryDir, accountID: "a")
        let staleService = HomeTestService(remote: cloud("a", installed: ["app-1", "app-2"]))
        let staleSync = HomeSyncCoordinator(accounts: HomeTestAuthorizer("a"), library: staleLibrary, service: staleService,
                                            monitorNetwork: false, lastSyncedDefaults: defaults, now: { now })
        staleSync.scheduleIfStale(maxAge: 300)
        try await Task.sleep(nanoseconds: 700_000_000)
        let staleLoads = await staleService.loadCount
        XCTAssertEqual(staleLoads, 1)

        // Failed sync invalidates persisted freshness so a clean relaunch retries instead of skipping.
        let failingService = HomeTestService(remote: cloud("a"), loadFailure: URLError(.notConnectedToInternet))
        let failingSync = HomeSyncCoordinator(accounts: HomeTestAuthorizer("a"), library: staleLibrary, service: failingService,
                                              monitorNetwork: false, lastSyncedDefaults: defaults, now: { now })
        await failingSync.synchronize()
        guard case .failed = failingSync.phase else { return XCTFail("Expected failed phase") }
        let retryLibrary = HomeLibrary(directory: libraryDir, accountID: "a")
        let retryService = HomeTestService(remote: cloud("a", installed: ["app-1", "app-2"]))
        let retrySync = HomeSyncCoordinator(accounts: HomeTestAuthorizer("a"), library: retryLibrary, service: retryService,
                                            monitorNetwork: false, lastSyncedDefaults: defaults, now: { now })
        retrySync.scheduleIfStale(maxAge: 300)
        try await Task.sleep(nanoseconds: 700_000_000)
        let retryLoads = await retryService.loadCount
        XCTAssertEqual(retryLoads, 1)

        // Clearing removes the persisted timestamp.
        HomeSyncCoordinator.clearLastSyncedAt(accountID: "a", defaults: defaults)
        XCTAssertNil(defaults.object(forKey: HomeSyncCoordinator.lastSyncedKey(accountID: "a")))
    }

    func testGuestICloudSyncDoesNotPersistFreshnessOrSkipIdentityChanges() async throws {
        let suite = "HomeSyncTests.guest.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = HomeTestKeyValueStore()
        var appleID: Data? = Data("apple-id-a".utf8)
        let libraryDir = directory.appendingPathComponent("guest-icloud")
        let firstLibrary = HomeLibrary(directory: libraryDir)
        firstLibrary.add(CloudApplication(id: "mine", name: "本机应用"))
        let guestAuth = HomeTestAuthorizer("unused")
        guestAuth.user = nil
        let first = HomeSyncCoordinator(accounts: guestAuth, library: firstLibrary, service: HomeTestService(remote: cloud(nil)),
                                        iCloud: iCloud(store, identity: { appleID }), monitorNetwork: false,
                                        lastSyncedDefaults: defaults, now: { now })
        await first.synchronize()
        XCTAssertEqual(first.phase, .idle)

        // In the same session, an Apple ID change must not be skipped by scheduleIfStale.
        store.values[HomeICloudSync.recordKey] = try JSONEncoder().encode(cloud("b", installed: ["other-apple-app"]))
        appleID = Data("apple-id-b".utf8)
        now = now.addingTimeInterval(30)
        first.scheduleIfStale(maxAge: 300)
        try await Task.sleep(nanoseconds: 700_000_000)
        guard case .conflict = first.phase else { return XCTFail("Apple ID change must run sync and surface conflict") }

        // Signed out of iCloud must not skip scheduleIfStale even when lastSyncedAt is fresh.
        let cleanDir = directory.appendingPathComponent("guest-signed-out")
        let cleanLibrary = HomeLibrary(directory: cleanDir)
        let cleanStore = HomeTestKeyValueStore()
        var signedOutID: Data? = Data("apple-id-a".utf8)
        let cleanSync = HomeSyncCoordinator(accounts: guestAuth, library: cleanLibrary, service: HomeTestService(remote: cloud(nil)),
                                            iCloud: iCloud(cleanStore, identity: { signedOutID }), monitorNetwork: false,
                                            lastSyncedDefaults: defaults, now: { now })
        await cleanSync.synchronize()
        XCTAssertEqual(cleanSync.phase, .idle)
        signedOutID = nil
        now = now.addingTimeInterval(30)
        cleanSync.scheduleIfStale(maxAge: 300)
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(cleanSync.phase, .failed(ServiceFailure(message: HomeSyncError.iCloudUnavailable.localizedDescription)))

        // Relaunching as guest does not reuse persisted freshness.
        signedOutID = Data("apple-id-a".utf8)
        cleanStore.values[HomeICloudSync.recordKey] = try JSONEncoder().encode(cloud("c", installed: ["updated-guest-app"]))
        let relaunchedLibrary = HomeLibrary(directory: cleanDir)
        let relaunched = HomeSyncCoordinator(accounts: guestAuth, library: relaunchedLibrary, service: HomeTestService(remote: cloud(nil)),
                                             iCloud: iCloud(cleanStore, identity: { signedOutID }), monitorNetwork: false,
                                             lastSyncedDefaults: defaults, now: { now })
        relaunched.scheduleIfStale(maxAge: 300)
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(relaunched.phase, .idle)
        XCTAssertEqual(relaunchedLibrary.snapshot.applications.map(\.id), ["updated-guest-app"])
    }

    private func iCloud(_ store: HomeTestKeyValueStore, identity: @escaping () -> Data? = { Data("apple-id-a".utf8) }) -> HomeICloudSync {
        let suite = "HomeSyncTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let sync = HomeICloudSync(store: store, defaults: defaults, identity: identity, observeChanges: false)
        sync.isEnabled = true
        return sync
    }
    private func guestCoordinator(_ library: HomeLibrary, _ iCloud: HomeICloudSync) -> HomeSyncCoordinator {
        let guest = HomeTestAuthorizer("unused")
        guest.user = nil
        library.setAutoSyncEnabled(false)
        return HomeSyncCoordinator(accounts: guest, library: library, service: HomeTestService(remote: cloud(nil)),
                                   iCloud: iCloud, monitorNetwork: false)
    }
}

@MainActor
private final class HomeTestAuthorizer: AccountAuthorizing {
    var user: AccountUser?
    private(set) var refreshRequests: [Bool] = []
    init(_ id: String) { user = AccountUser(id: id) }
    func authorization(forceRefresh: Bool) async throws -> AuthorizedAccount {
        refreshRequests.append(forceRefresh)
        return AuthorizedAccount(userID: user!.id, accessToken: "test-only")
    }
}
private actor HomeTestService: HomeSyncServing {
    private var remote: RemoteHomeScreen
    private let loadFailure: Error?
    private let loadGate: HomeTestGate?
    private let saveGate: HomeTestGate?
    private var unauthorizedOnce: Bool
    private(set) var loadCount = 0
    private(set) var writes: [HomeScreenWrite] = []
    init(remote: RemoteHomeScreen, loadFailure: Error? = nil, loadGate: HomeTestGate? = nil,
         saveGate: HomeTestGate? = nil, unauthorizedOnce: Bool = false) {
        self.remote = remote; self.loadFailure = loadFailure; self.loadGate = loadGate
        self.saveGate = saveGate; self.unauthorizedOnce = unauthorizedOnce
    }
    func load(identity: AuthorizedAccount) async throws -> RemoteHomeScreen {
        loadCount += 1
        let response = remote
        await loadGate?.wait()
        if let loadFailure { throw loadFailure }
        if unauthorizedOnce { unauthorizedOnce = false; throw HomeSyncError.unauthorized }
        return response
    }
    func save(_ write: HomeScreenWrite, identity: AuthorizedAccount) async throws -> RemoteHomeScreen {
        writes.append(write)
        await saveGate?.wait()
        var config = write.configuration
        config.updatedAt = Int64(200 + writes.count)
        remote = RemoteHomeScreen(revision: String(repeating: String(writes.count), count: 64), configuration: config)
        return remote
    }
}
private actor HomeTestGate {
    private var entered = false
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var entry: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        entered = true
        entry.forEach { $0.resume() }; entry = []
        if !opened { await withCheckedContinuation { waiting.append($0) } }
    }
    func waitUntilEntered() async { if !entered { await withCheckedContinuation { entry.append($0) } } }
    func open() { opened = true; waiting.forEach { $0.resume() }; waiting = [] }
}
private final class HomeTestKeyValueStore: HomeKeyValueStoring {
    var values: [String: Data] = [:]
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { values[key] = data }
    func synchronize() -> Bool { true }
}
