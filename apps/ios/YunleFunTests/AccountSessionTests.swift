import Security
import XCTest
#if os(macOS)
@testable import YunleFunMac
#else
@testable import YunleFun
#endif

final class AccountSessionTests: XCTestCase {
    func testAccountAvatarSourcesAndFallback() throws {
        func avatar(_ fields: String) throws -> String? {
            let data = Data(#"{"sub":"a",\#(fields)}"#.utf8)
            return try JSONDecoder().decode(AccountUser.self, from: data).avatarURL?.absoluteString
        }
        XCTAssertEqual(try avatar(#""picture":" https://example.com/a ","user_metadata":{"avatarUrl":"https://example.com/b"}"#), "https://example.com/a")
        XCTAssertEqual(try avatar(#""picture":" ","user_metadata":{"avatarUrl":"https://example.com/b"}"#), "https://example.com/b")
        XCTAssertEqual(try avatar(#""user_metadata":{"picture":"https://example.com/c"}"#), "https://example.com/c")
        XCTAssertNil(try avatar(#""picture":null"#))
        XCTAssertNil(try avatar(#""picture":"file:///private/photo""#))
    }

    private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor
    func testAccountStoreChangesItsIdentityGenerationForEveryAccountTransition() async throws {
        let session = AccountSession(api: AccountTestAPI(), vault: try vaultWithAccounts(["a", "b"]), now: { self.fixedNow })
        let store = AccountStore(session: session)
        await store.restore()
        let first = store.identityGeneration
        await store.restore()
        XCTAssertEqual(store.identityGeneration, first, "Refreshing the same identity must not discard drafts")
        try await store.select("b")
        let second = store.identityGeneration
        XCTAssertNotEqual(first, second)
        try await store.select("a")
        XCTAssertNotEqual(store.identityGeneration, first, "A to B to A is still a different session")
        XCTAssertNotEqual(store.identityGeneration, second)
    }

    func testConcurrentAuthorizationRotatesOnceAndPersistsBeforeReturning() async throws {
        let gate = AccountTestGate()
        let api = AccountTestAPI(refreshGate: gate)
        let vault = try vaultWithAccounts(["a"], expired: true)
        let session = AccountSession(api: api, vault: vault, now: { self.fixedNow })
        let requests = (0..<24).map { _ in Task { try await session.authorization() } }
        await gate.waitUntilEntered()
        await gate.open()
        for request in requests {
            let identity = try await request.value
            XCTAssertEqual(identity.userID, "a")
            XCTAssertEqual(identity.accessToken, "rotated-a")
        }
        let count = await api.refreshCount
        XCTAssertEqual(count, 1)
        let saved = try JSONDecoder().decode(AccountVaultState.self, from: XCTUnwrap(vault.read()))
        XCTAssertEqual(saved.accounts.first?.credential.refreshToken, "rotated-refresh-a")
    }

    func testSwitchDuringRefreshSavesRotationButRejectsTheOldRequest() async throws {
        let gate = AccountTestGate()
        let api = AccountTestAPI(refreshGate: gate)
        let vault = try vaultWithAccounts(["a", "b"], expired: true)
        let session = AccountSession(api: api, vault: vault, now: { self.fixedNow })
        let pending = Task { try await session.authorization() }
        await gate.waitUntilEntered()
        try await session.select("b")
        await gate.open()
        do { _ = try await pending.value; XCTFail("A's pending request must not run as B") }
        catch { XCTAssertEqual(error as? AccountError, .sessionChanged) }
        let state = try JSONDecoder().decode(AccountVaultState.self, from: XCTUnwrap(vault.read()))
        XCTAssertEqual(state.activeID, "b")
        XCTAssertEqual(state.accounts.first?.credential.accessToken, "rotated-a")
    }

    func testLogoutWinsOverARefreshAlreadyInFlight() async throws {
        let gate = AccountTestGate()
        let api = AccountTestAPI(refreshGate: gate)
        let vault = try vaultWithAccounts(["a"], expired: true)
        let session = AccountSession(api: api, vault: vault, now: { self.fixedNow })
        let pending = Task { try await session.authorization() }
        await gate.waitUntilEntered()
        _ = try await session.remove("a")
        await gate.open()
        do { _ = try await pending.value; XCTFail("A removed account must not be recreated") }
        catch { XCTAssertEqual(error as? AccountError, .signedOut) }
        let overview = try await session.overview()
        XCTAssertNil(overview.activeID)
        XCTAssertTrue(overview.users.isEmpty)
    }

    func testCancelledLoginCannotReplaceTheCurrentAccount() async throws {
        let gate = AccountTestGate()
        let api = AccountTestAPI(userGate: gate)
        let vault = try vaultWithAccounts(["a"])
        let session = AccountSession(api: api, vault: vault, now: { self.fixedNow })
        let login = Task { try await session.signInWithOidc(OidcSignInRequest(code: "c", codeVerifier: "verifier", redirectURI: YunleAuthService.redirectURI)) }
        await gate.waitUntilEntered()
        await session.cancelSignIn()
        await gate.open()
        do { _ = try await login.value; XCTFail("Cancelled login must not commit") }
        catch { XCTAssertEqual(error as? AccountError, .sessionChanged) }
        let overview = try await session.overview()
        XCTAssertEqual(overview.activeID, "a")
        XCTAssertEqual(overview.users.map(\.id), ["a"])
    }

    func testLateProfileFailureCannotRemoveANewerLoginOfTheSameAccount() async throws {
        let gate = AccountTestGate()
        let api = AccountTestAPI(userGate: gate, rejectedUserToken: "original-a")
        let vault = try vaultWithAccounts(["a"])
        let session = AccountSession(api: api, vault: vault, now: { self.fixedNow })
        let profile = Task { try await session.refreshProfile() }
        await gate.waitUntilEntered()
        await api.disableUserGate()
        try await session.signInWithOidc(OidcSignInRequest(code: "a", codeVerifier: "verifier", redirectURI: YunleAuthService.redirectURI))
        await gate.open()
        do { try await profile.value; XCTFail("Stale profile must be ignored") }
        catch { XCTAssertEqual(error as? AccountError, .sessionChanged) }
        let identity = try await session.authorization()
        XCTAssertEqual(identity.accessToken, "login-a")
        let count = await api.refreshCount
        XCTAssertEqual(count, 0)
    }

    func testNetworkFailurePreservesTheAccountButRevokedRefreshRemovesIt() async throws {
        let vault = try vaultWithAccounts(["a"], expired: true)
        let api = AccountTestAPI(refreshFailure: .network)
        let session = AccountSession(api: api, vault: vault, now: { self.fixedNow })
        let original = try vault.read()
        do { _ = try await session.authorization(); XCTFail("Offline authorization must fail explicitly") }
        catch { XCTAssertTrue(error is URLError) }
        XCTAssertEqual(try vault.read(), original)
        let offline = try await session.overview()
        XCTAssertEqual(offline.activeID, "a")
        await api.setRefreshFailure(.revoked)
        do { _ = try await session.authorization(); XCTFail("Revoked credentials cannot authorize") }
        catch { XCTAssertEqual(error as? AccountError, .expiredSession) }
        let revoked = try await session.overview()
        XCTAssertNil(revoked.activeID)
        XCTAssertTrue(revoked.users.isEmpty)
    }

    func testLateProfileWriteAfterAccountRoundtripCannotRefreshOrSucceed() async throws {
        let gate = AccountTestGate()
        let api = AccountTestAPI(profileWriteGate: gate)
        let session = AccountSession(api: api, vault: try vaultWithAccounts(["a", "b"]), now: { self.fixedNow })
        let pending = Task { try await session.updateProfile(name: "旧编辑", description: "来自上一身份代次") }
        await gate.waitUntilEntered()
        try await session.select("b")
        try await session.select("a")
        let before = try await session.overview()
        await gate.open()
        do { try await pending.value; XCTFail("An old edit must not succeed after A to B to A") }
        catch { XCTAssertEqual(error as? AccountError, .sessionChanged) }
        let after = try await session.overview()
        let reads = await api.userCount
        XCTAssertEqual(after, before, "The stale completion must not refresh the current account projection")
        XCTAssertEqual(reads, 0)
    }

    func testLateProfileWriteCannotRefreshANewerLoginOfTheSameAccount() async throws {
        let gate = AccountTestGate()
        let api = AccountTestAPI(profileWriteGate: gate)
        let session = AccountSession(api: api, vault: try vaultWithAccounts(["a"]), now: { self.fixedNow })
        let pending = Task { try await session.updateProfile(name: "旧编辑", description: "来自上一登录") }
        await gate.waitUntilEntered()
        try await session.signInWithOidc(OidcSignInRequest(code: "a", codeVerifier: "verifier", redirectURI: YunleAuthService.redirectURI))
        let before = try await session.overview()
        await gate.open()
        do { try await pending.value; XCTFail("A late edit must not complete in the replacement login") }
        catch { XCTAssertEqual(error as? AccountError, .sessionChanged) }
        let after = try await session.overview()
        let reads = await api.userCount
        XCTAssertEqual(after, before)
        XCTAssertEqual(reads, 1, "Only the new login may fetch its user; the old write must not fetch again")
    }

    func testCurrentProfileWriteRefreshesAndPersistsTheServerProfile() async throws {
        let api = AccountTestAPI()
        let vault = try vaultWithAccounts(["a"])
        let session = AccountSession(api: api, vault: vault, now: { self.fixedNow })
        try await session.updateProfile(name: "新昵称", description: "多行\n简介 🧩")
        let overview = try await session.overview()
        XCTAssertEqual(overview.activeUser?.name, "新昵称")
        XCTAssertEqual(overview.activeUser?.description, "多行\n简介 🧩")
        let restored = try await AccountSession(api: api, vault: vault, now: { self.fixedNow }).overview()
        XCTAssertEqual(restored.activeUser, overview.activeUser)
    }

    func testRotatedCredentialSurvivesATemporaryKeychainWriteFailureInMemory() async throws {
        let vault = try vaultWithAccounts(["a"], expired: true)
        let api = AccountTestAPI()
        let session = AccountSession(api: api, vault: vault, now: { self.fixedNow })
        _ = try await session.overview()
        vault.failNextWrite()
        do { _ = try await session.authorization(); XCTFail("Persistence must succeed before authorization returns") }
        catch { XCTAssertEqual(error as? AccountError, .storage) }
        let identity = try await session.authorization()
        XCTAssertEqual(identity.accessToken, "rotated-a")
        let count = await api.refreshCount
        XCTAssertEqual(count, 1, "The consumed refresh token must never be reused")
        let saved = try JSONDecoder().decode(AccountVaultState.self, from: XCTUnwrap(vault.read()))
        XCTAssertEqual(saved.accounts.first?.credential.refreshToken, "rotated-refresh-a")
    }

    func testUnreadableVaultIsPreservedRatherThanReplacedByLogin() async throws {
        let original = Data("not-a-valid-account-envelope".utf8)
        let vault = MemoryAccountVault(data: original)
        let session = AccountSession(api: AccountTestAPI(), vault: vault)
        do { try await session.signInWithOidc(OidcSignInRequest(code: "a", codeVerifier: "verifier", redirectURI: YunleAuthService.redirectURI)); XCTFail() }
        catch { XCTAssertEqual(error as? AccountError, .unsupportedVault) }
        XCTAssertEqual(try vault.read(), original)
    }

    func testActualKeychainRoundTripDoesNotSynchronizeCredentials() throws {
        let service = "fun.yunle.apps.tests.\(UUID().uuidString)"
        let vault = KeychainAccountVault(service: service)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        defer { SecItemDelete(query as CFDictionary) }
        XCTAssertNil(try vault.read())
        try vault.write(Data("first-test-value".utf8))
        try vault.write(Data("rotated-test-value".utf8))
        XCTAssertEqual(try vault.read(), Data("rotated-test-value".utf8))
        var attributesQuery = query
        // Explicitly require a non-synchronizable item on both platforms.
        attributesQuery[kSecAttrSynchronizable as String] = false
        attributesQuery[kSecReturnAttributes as String] = true
        var attributes: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(attributesQuery as CFDictionary, &attributes), errSecSuccess)
        let savedAttributes = try XCTUnwrap(attributes as? [String: Any])
        // A missing synchronizable attribute also means false for the macOS
        // file-based keychain. See Apple's kSecAttrSynchronizable documentation.
        XCTAssertFalse(savedAttributes[kSecAttrSynchronizable as String] as? Bool ?? false)
        #if os(iOS)
        XCTAssertEqual(savedAttributes[kSecAttrAccessible as String] as? String,
                       kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #endif
        // macOS file-based keychain items do not expose kSecAttrAccessible.
        // That attribute applies there only when the data-protection keychain
        // or synchronizable items are explicitly enabled; this vault uses neither.
    }

    @MainActor
    func testAccountIdentityChangesBeforePublishingAndBeforeRemoteLogoutCompletes() async throws {
        let gate = AccountTestGate()
        let api = AccountTestAPI(signOutGate: gate)
        let vault = try vaultWithAccounts(["a", "b"])
        weak var visibleStore: AccountStore?
        var previousIDs: [String?] = []
        var projectedID: String?
        let logoutPublished = expectation(description: "Local account identity cleared")
        let store = AccountStore(session: AccountSession(api: api, vault: vault, now: { self.fixedNow }), identityDidChange: { id in
            previousIDs.append(visibleStore?.user?.id)
            projectedID = id
            if id == nil { logoutPublished.fulfill() }
        })
        visibleStore = store
        await store.restore()
        XCTAssertEqual(projectedID, "a")
        XCTAssertEqual(previousIDs.count, 1)
        XCTAssertNil(previousIDs[0])
        try await store.select("b")
        XCTAssertEqual(previousIDs[1], "a", "Identity consumers must transition before the new metadata is published")
        XCTAssertEqual(projectedID, "b")
        let logout = Task { try await store.remove("b") }
        await gate.waitUntilEntered()
        await fulfillment(of: [logoutPublished], timeout: 2)
        XCTAssertNil(projectedID)
        XCTAssertNil(store.user, "Remote signout must not hold the old identity on screen")
        XCTAssertEqual(previousIDs.last!, "b")
        await gate.open()
        try await logout.value
    }

    #if os(iOS)
    // The iOS HomeLibrary integration extends the shared identity ordering test.
    @MainActor
    func testAccountProjectionChangesBeforePublishingAndBeforeRemoteLogoutCompletes() async throws {
        let gate = AccountTestGate()
        let api = AccountTestAPI(signOutGate: gate)
        let vault = try vaultWithAccounts(["a", "b"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = HomeLibrary(directory: directory)
        library.activateAccount("a")
        library.add(CloudApplication(id: "private-a", name: "A 的应用"))
        library.activateAccount(nil)
        library.add(CloudApplication(id: "guest", name: "访客应用"))
        weak var visibleStore: AccountStore?
        var previousIDs: [String?] = []
        let logoutPublished = expectation(description: "Local account projection cleared")
        let store = AccountStore(session: AccountSession(api: api, vault: vault, now: { self.fixedNow }), identityDidChange: { id in
            previousIDs.append(visibleStore?.user?.id)
            library.activateAccount(id)
            if id == nil { logoutPublished.fulfill() }
        })
        visibleStore = store
        await store.restore()
        XCTAssertEqual(store.user?.id, "a")
        XCTAssertEqual(previousIDs.count, 1)
        XCTAssertNil(previousIDs[0])
        XCTAssertEqual(library.snapshot.applications.map(\.id), ["private-a"])
        try await store.select("b")
        XCTAssertEqual(previousIDs[1], "a", "Old metadata must remain unpublished until its data is cleared")
        XCTAssertTrue(library.snapshot.applications.isEmpty)
        let logout = Task { try await store.remove("b") }
        await gate.waitUntilEntered()
        await fulfillment(of: [logoutPublished], timeout: 2)
        XCTAssertNil(store.user, "Remote signout must not hold the old identity on screen")
        XCTAssertEqual(library.snapshot.applications.map(\.id), ["guest"])
        await gate.open()
        try await logout.value
    }
    #endif

    @MainActor
    func testRemovalPreflightFailurePreservesSavedAccountAndPublishedIdentity() async throws {
        let vault = try vaultWithAccounts(["a", "b"])
        let store = AccountStore(session: AccountSession(api: AccountTestAPI(), vault: vault, now: { self.fixedNow }),
                                 accountWillRemove: { _ in throw AccountError.storage })
        await store.restore()
        let before = try vault.read(), generation = store.identityGeneration
        do { try await store.remove("a"); XCTFail("Removal must not proceed without durable profile detachment") }
        catch { XCTAssertEqual(error as? AccountError, .storage) }
        XCTAssertEqual(try vault.read(), before)
        XCTAssertEqual(store.user?.id, "a")
        XCTAssertEqual(store.identityGeneration, generation)
        XCTAssertEqual(store.overview.users.map(\.id), ["a", "b"])
    }

    @MainActor
    func testRemovalDetachesWebProfilesBeforeDeletingSavedCredentials() async throws {
        let vault = try vaultWithAccounts(["a", "b"])
        var detached: [String] = []
        let store = AccountStore(session: AccountSession(api: AccountTestAPI(), vault: vault, now: { self.fixedNow }),
                                 accountWillRemove: { id in
            let state = try JSONDecoder().decode(AccountVaultState.self, from: XCTUnwrap(vault.read()))
            XCTAssertTrue(state.accounts.contains { $0.user.id == id })
            detached.append(id)
        })
        await store.restore()
        try await store.remove("a")
        XCTAssertEqual(detached, ["a"])
        let state = try JSONDecoder().decode(AccountVaultState.self, from: XCTUnwrap(vault.read()))
        XCTAssertEqual(state.accounts.map { $0.user.id }, ["b"])
        XCTAssertNil(store.user)
    }

    #if os(iOS)
    @MainActor
    func testRemovingAnAccountDeletesOnlyItsAssistantHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = AssistantHistory(directory: directory)
        for id in ["a", "b"] {
            history.save(try XCTUnwrap(AssistantHistory.conversation(id: "thread-" + id,
                messages: [AssistantMessage(id: "q", role: .user, content: "问题")])), accountID: id)
        }
        let vault = try vaultWithAccounts(["a", "b"])
        final class Box { var store: AccountStore?; var userAtCleanup: String?? }
        let box = Box()
        let store = AccountStore(session: AccountSession(api: AccountTestAPI(), vault: vault, now: { self.fixedNow }),
                                 accountDidRemove: { id in
            // Identity-scoped stores must already see the change, so nothing can write for the removed account.
            box.userAtCleanup = .some(box.store?.user?.id)
            history.deleteAll(accountID: id)
        })
        box.store = store
        await store.restore()
        vault.failNextWrite()
        do { try await store.remove("a"); XCTFail("The failed vault write must be reported") }
        catch { XCTAssertEqual(error as? AccountError, .storage) }
        XCTAssertEqual(store.user?.id, "a")
        XCTAssertEqual(history.load(accountID: "a").map(\.id), ["thread-a"], "A failed local removal keeps the account's history")
        try await store.remove("a")
        XCTAssertNotNil(box.userAtCleanup)
        XCTAssertNotEqual(box.userAtCleanup ?? nil, "a", "History is deleted only after the removed identity is published")
        XCTAssertTrue(history.load(accountID: "a").isEmpty)
        XCTAssertEqual(history.load(accountID: "b").map(\.id), ["thread-b"])
    }
    #endif

    @MainActor
    func testFailedVaultRemovalPreservesAccountAndOwnerOnlyProfileRecovery() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("profiles.json")
        let profiles = WebProfileRepository(fileURL: file, namespace: "removal-fixture")
        let app = CloudApplication(id: "removal-fixture", name: "Removal fixture",
                                   websiteUrl: "https://profiles.invalid/removal")
        let original = try profiles.select(.account("a"), application: app)
        let other = try profiles.select(.account("b"), application: app)
        let guest = try profiles.select(.guest, application: app)
        let vault = try vaultWithAccounts(["a", "b"])
        let api = AccountTestAPI()
        let store = AccountStore(session: AccountSession(api: api, vault: vault, now: { self.fixedNow }),
                                 accountWillRemove: { try profiles.retire($0) })
        await store.restore()
        let saved = try vault.read(), generation = store.identityGeneration
        vault.failNextWrite()
        do { try await store.remove("a"); XCTFail("The failed vault write must be reported") }
        catch { XCTAssertEqual(error as? AccountError, .storage) }

        XCTAssertEqual(try vault.read(), saved)
        XCTAssertEqual(store.user?.id, "a")
        XCTAssertEqual(store.identityGeneration, generation)
        let failedSignOuts = await api.signOutCount
        XCTAssertEqual(failedSignOuts, 0, "A failed local removal must not revoke the saved session")

        // Reconstruct both stores from their durable state. Detachment already
        // committed, so this failure preserves recovery rather than rolling it back.
        let reloaded = WebProfileRepository(fileURL: file, namespace: "removal-fixture")
        let restored = AccountStore(session: AccountSession(api: api, vault: vault, now: { self.fixedNow }),
                                    accountWillRemove: { try reloaded.retire($0) })
        await restored.restore()
        XCTAssertEqual(restored.user?.id, "a")
        XCTAssertEqual(restored.overview.users.map(\.id), ["a", "b"])
        let detached = try reloaded.snapshot(for: .account("a"), application: app)
        XCTAssertNil(detached.active)
        XCTAssertEqual(detached.retained, [original])
        XCTAssertEqual(try reloaded.select(.account("b"), application: app), other)
        XCTAssertEqual(try reloaded.select(.guest, application: app), guest)
        XCTAssertThrowsError(try reloaded.activateRetained(original, accountID: "b", application: app,
                                                          replacing: other))

        let fresh = try reloaded.select(.account("a"), application: app)
        XCTAssertNotEqual(fresh.identifier, original.identifier)
        try reloaded.activateRetained(original, accountID: "a", application: app, replacing: fresh)
        XCTAssertEqual(try reloaded.select(.account("a"), application: app), original)
        XCTAssertEqual(try reloaded.retained(for: .account("a"), application: app), [fresh])

        try await restored.remove("a")
        XCTAssertNil(restored.user)
        let state = try JSONDecoder().decode(AccountVaultState.self, from: XCTUnwrap(vault.read()))
        XCTAssertEqual(state.accounts.map { $0.user.id }, ["b"])
        let retried = try reloaded.snapshot(for: .account("a"), application: app)
        XCTAssertNil(retried.active)
        XCTAssertEqual(retried.retained, [fresh, original], "Retry must preserve both stores exactly once")
        let completedSignOuts = await api.signOutCount
        XCTAssertEqual(completedSignOuts, 1)
        XCTAssertEqual(try reloaded.select(.account("b"), application: app), other)
        XCTAssertEqual(try reloaded.select(.guest, application: app), guest)
    }

    @MainActor
    func testFailedInactiveAccountRemovalDoesNotChangeTheSelectedAccount() async throws {
        let vault = try vaultWithAccounts(["a", "b"])
        let api = AccountTestAPI()
        let store = AccountStore(session: AccountSession(api: api, vault: vault, now: { self.fixedNow }))
        await store.restore()
        let saved = try vault.read(), generation = store.identityGeneration
        vault.failNextWrite()
        do { try await store.remove("b"); XCTFail("The failed vault write must be reported") }
        catch { XCTAssertEqual(error as? AccountError, .storage) }
        XCTAssertEqual(try vault.read(), saved)
        XCTAssertEqual(store.user?.id, "a")
        XCTAssertEqual(store.overview.users.map(\.id), ["a", "b"])
        XCTAssertEqual(store.identityGeneration, generation)
        let failedSignOuts = await api.signOutCount
        XCTAssertEqual(failedSignOuts, 0)

        try await store.remove("b")
        XCTAssertEqual(store.user?.id, "a")
        XCTAssertEqual(store.overview.users.map(\.id), ["a"])
        XCTAssertEqual(store.identityGeneration, generation)
        let completedSignOuts = await api.signOutCount
        XCTAssertEqual(completedSignOuts, 1)
    }

    private func vaultWithAccounts(_ ids: [String], expired: Bool = false) throws -> MemoryAccountVault {
        var state = AccountVaultState()
        state.activeID = ids.first
        state.accounts = ids.map {
            SavedAccount(user: AccountUser(id: $0, name: "用户 \($0)"), credential: AccountCredential(
                accessToken: "original-\($0)", refreshToken: "refresh-\($0)",
                expiresAt: fixedNow.addingTimeInterval(expired ? -1 : 3600)))
        }
        return MemoryAccountVault(data: try JSONEncoder().encode(state))
    }
}

private final class MemoryAccountVault: AccountVault, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var fail = false
    init(data: Data? = nil) { self.data = data }
    func read() throws -> Data? { lock.lock(); defer { lock.unlock() }; return data }
    func write(_ value: Data) throws {
        lock.lock(); defer { lock.unlock() }
        if fail { fail = false; throw AccountError.storage }
        data = value
    }
    func failNextWrite() { lock.lock(); defer { lock.unlock() }; fail = true }
}

private actor AccountTestGate {
    private var entered = false
    private var opened = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var held: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        entered = true
        entryWaiters.forEach { $0.resume() }; entryWaiters = []
        if !opened { await withCheckedContinuation { held.append($0) } }
    }
    func waitUntilEntered() async {
        if !entered { await withCheckedContinuation { entryWaiters.append($0) } }
    }
    func open() { opened = true; held.forEach { $0.resume() }; held = [] }
}

private actor AccountTestAPI: AccountAuthenticating {
    enum RefreshFailure { case network, revoked }
    private(set) var refreshCount = 0
    private(set) var userCount = 0
    private(set) var signOutCount = 0
    private let refreshGate: AccountTestGate?
    private var userGate: AccountTestGate?
    private let signOutGate: AccountTestGate?
    private let profileWriteGate: AccountTestGate?
    private var profiles: [String: (name: String, description: String)] = [:]
    private let rejectedUserToken: String?
    private var refreshFailure: RefreshFailure?
    init(refreshGate: AccountTestGate? = nil, userGate: AccountTestGate? = nil,
         rejectedUserToken: String? = nil, refreshFailure: RefreshFailure? = nil, signOutGate: AccountTestGate? = nil,
         profileWriteGate: AccountTestGate? = nil) {
        self.refreshGate = refreshGate; self.userGate = userGate
        self.rejectedUserToken = rejectedUserToken; self.refreshFailure = refreshFailure
        self.signOutGate = signOutGate
        self.profileWriteGate = profileWriteGate
    }
    func disableUserGate() { userGate = nil }
    func setRefreshFailure(_ value: RefreshFailure) { refreshFailure = value }
    func exchangeAuthorizationCode(_ request: OidcSignInRequest, deviceID: String) async throws -> AuthTokenResponse {
        AuthTokenResponse(accessToken: "login-\(request.code)", refreshToken: "login-refresh-\(request.code)", expiresIn: 3600, subject: request.code)
    }
    func refresh(_ refreshToken: String, deviceID: String) async throws -> AuthTokenResponse {
        refreshCount += 1
        await refreshGate?.wait()
        if refreshFailure == .network { throw URLError(.notConnectedToInternet) }
        if refreshFailure == .revoked { throw AccountError.expiredSession }
        let id = String(refreshToken.dropFirst("refresh-".count))
        return AuthTokenResponse(accessToken: "rotated-\(id)", refreshToken: "rotated-refresh-\(id)", expiresIn: 3600, subject: id)
    }
    func user(accessToken: String, deviceID: String) async throws -> AccountUser {
        userCount += 1
        await userGate?.wait()
        if accessToken == rejectedUserToken { throw AccountError.expiredSession }
        let id = String(accessToken.split(separator: "-").last!)
        return AccountUser(id: id, name: profiles[id]?.name, description: profiles[id]?.description)
    }
    func signOut(accessToken: String, deviceID: String) async throws {
        signOutCount += 1
        await signOutGate?.wait()
    }
    func updateProfile(userID: String, name: String, description: String, accessToken: String, deviceID: String) async throws {
        await profileWriteGate?.wait()
        profiles[userID] = (name, description)
    }
}

extension AccountSessionTests {
    func testPublicProfileAndAvatarSaveAreScopedAndPersisted() async throws {
        let host = UUID().uuidString.lowercased() + ".invalid"
        let fixture = AuthHTTPFixture(replies: [
            (200, #"{"sub":"a","email":"a@example.org","picture":"https://avatars.githubusercontent.com/u/1"}"#),
            (200, #"{"userId":"a","nickname":"官网","avatar":"https://assets.yunle.fun/avatars/original.webp"}"#),
            (200, #"{"fileID":"https://assets.yunle.fun/avatars/new.jpg"}"#),
            (200, #"{"userId":"a","nickname":"新名字","login":"username","avatar":"https://assets.yunle.fun/avatars/new.jpg","description":""}"#),
            (200, #"{"sub":"a","nickname":"旧名字"}"#),
            (503, "{}"),
            (200, #"{"userId":"b","nickname":"其他账号"}"#)
        ])
        AuthHTTPProtocol.register(host, fixture: fixture)
        defer { AuthHTTPProtocol.unregister(host) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthHTTPProtocol.self]
        let origin = URL(string: "https://\(host)")!
        let api = YunleAuthService(session: URLSession(configuration: config), authOrigin: origin, apiOrigin: origin)
        let vault = try vaultWithAccounts(["a", "b"])
        let session = AccountSession(api: api, vault: vault, now: { self.fixedNow })
        try await session.restore()
        let user = try await session.overview().activeUser
        XCTAssertEqual(user?.name, "官网")
        XCTAssertEqual(user?.picture, "https://assets.yunle.fun/avatars/original.webp")
        XCTAssertEqual(user?.email, "a@example.org")
        XCTAssertEqual(fixture.requests[1].url?.query, "userId=a")
        XCTAssertNil(fixture.requests[1].value(forHTTPHeaderField: "Authorization"))
        let changes = ProfileChanges(nickname: "新名字", description: "", login: "username")
        do {
            try await session.saveProfile(userID: "b", changes: changes, jpeg: Data([1]))
            XCTFail("A draft for a different user must not upload")
        } catch { XCTAssertEqual(error as? AccountError, .sessionChanged) }
        XCTAssertEqual(fixture.requests.count, 2)
        try await session.saveProfile(userID: "a", changes: changes, jpeg: Data([1]))
        XCTAssertEqual(fixture.requests[2].url?.path, "/v1/avatars")
        XCTAssertEqual(fixture.requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer original-a")
        XCTAssertEqual(fixture.requests[3].url?.path, "/v1/account/profiles/me")
        let saved = try await session.overview().activeUser
        XCTAssertEqual(saved?.picture, "https://assets.yunle.fun/avatars/new.jpg")
        XCTAssertEqual(saved?.username, "username")
        XCTAssertEqual(saved?.description, "")
        XCTAssertEqual(saved?.email, "a@example.org")
        try await session.refreshProfile()
        do {
            try await session.saveProfile(userID: "a", changes: changes, jpeg: nil)
            XCTFail("Reject wrong user in PATCH response")
        } catch { XCTAssertEqual(error as? AccountError, .invalidResponse) }
        let restored = try await AccountSession(api: api, vault: vault, now: { self.fixedNow }).overview()
        XCTAssertEqual(restored.activeUser?.picture, saved?.picture)
        XCTAssertEqual(restored.activeUser?.name, saved?.name)
    }

    func testProfileConstraints() {
        XCTAssertTrue(ProfileChanges.validLogin("user_1"))
        for login in ["tmp_123456", "a", "123456", "a!23456"] { XCTAssertFalse(ProfileChanges.validLogin(login)) }
        XCTAssertNil(PublicAccountProfile.displayURL("https://assets.yunle.fun.example/avatars/a.jpg"))
        XCTAssertNil(PublicAccountProfile.displayURL("https://example.com/avatar.png"))
        XCTAssertNotNil(PublicAccountProfile.displayURL("https://thirdwx.qlogo.cn/a"))
    }
}

#if os(iOS)
import UIKit

extension AccountSessionTests {
    func testSquareAvatarAndOffsetBounds() async throws {
        let input = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 50)).image { _ in }
        let decoded = await AvatarSource.decode(try XCTUnwrap(input.pngData()))
        let source = AvatarSource(image: try XCTUnwrap(decoded))
        let offset = CGSize(width: -12, height: 20)
        let frame = source.frame(zoom: 2, offset: offset)
        XCTAssertEqual(frame.maxX, 1, accuracy: 0.01)
        XCTAssertEqual(frame.minY, 0, accuracy: 0.01)
        let jpeg = source.jpeg(zoom: 2, offset: offset)
        XCTAssertEqual(UIImage(data: jpeg)?.size, CGSize(width: 512, height: 512))
        XCTAssertLessThan(jpeg.count, 2 * 1024 * 1024)
    }
}
#endif
