import Combine
import Foundation

@MainActor
protocol AccountAuthorizing: AnyObject {
    var user: AccountUser? { get }
    func authorization(forceRefresh: Bool) async throws -> AuthorizedAccount
}
extension AccountStore: AccountAuthorizing {}

enum AccountInitialRestorePhase: Equatable {
    case unprepared, pending, restoring, settled
}

@MainActor
final class AccountStore: ObservableObject {
    @Published private(set) var overview = AccountOverview()
    @Published private(set) var isRestoring = false
    @Published private(set) var notice: String?
    @Published private(set) var identityGeneration = UUID()
    @Published private(set) var selectionOperationGeneration = UUID()
    @Published private(set) var initialRestorePhase = AccountInitialRestorePhase.unprepared
    @Published private(set) var isAwaitingInitialLocalIdentity = false
    private let session: AccountSession
    private let signInOverview: @Sendable (AccountSession, AccountSignInCommit) async throws -> AccountOverview
    private let initialRestoreReconciliationOverview: @Sendable (AccountSession) async throws -> AccountOverview
    private let identityDidChange: (String?) -> Void
    private let accountWillRemove: (String) throws -> Void
    private let accountDidRemove: (String) -> Void
    private var selectionOperationEpoch = 0
    private var activeSignInAttemptID: UUID?
    private var lastProvenSuccess: AccountSignInSuccess?
    private var initialRestoreSelection: UUID?
    private var interactiveSignInSelections: Set<UUID> = []

    init(session: AccountSession = AccountSession(),
         signInOverview: (@Sendable (AccountSession, AccountSignInCommit) async throws -> AccountOverview)? = nil,
         initialRestoreReconciliationOverview: (@Sendable (AccountSession) async throws -> AccountOverview)? = nil,
         accountWillRemove: @escaping (String) throws -> Void = { _ in },
         accountDidRemove: @escaping (String) -> Void = { _ in },
         identityDidChange: @escaping (String?) -> Void = { _ in }) {
        self.session = session
        self.signInOverview = signInOverview ?? { session, commit in
            try await session.overview(matching: commit)
        }
        self.initialRestoreReconciliationOverview = initialRestoreReconciliationOverview ?? { session in
            try await session.overview()
        }
        self.identityDidChange = identityDidChange
        self.accountWillRemove = accountWillRemove
        self.accountDidRemove = accountDidRemove
    }

    var user: AccountUser? { overview.activeUser }
    var isInitialRestorePending: Bool { initialRestorePhase == .pending || initialRestorePhase == .restoring }
    /// An unreadable vault must not be used to bind account-owned records to a guest.
    var restoredOverview: AccountOverview? {
        guard initialRestorePhase == .settled, !isRestoring, overview.revision > 0 else { return nil }
        return overview
    }

    /// Reserve startup before the store is exposed to URL handlers. A later
    /// task must consume this exact selection, never create another boundary.
    func prepareInitialRestore(preloadedOverview: AccountOverview? = nil) {
        guard initialRestorePhase == .unprepared else { return }
        guard selectionOperationEpoch == 0, !isRestoring else {
            initialRestorePhase = .settled
            return
        }
        if let preloadedOverview {
            apply(preloadedOverview, notifyIdentityChange: false)
        }
        if user == nil { _ = beginSelectionOperation(advancingSelectionEpoch: false) }
        initialRestoreSelection = selectionOperationGeneration
        initialRestorePhase = .pending
        isAwaitingInitialLocalIdentity = preloadedOverview == nil
    }

    func consumeInitialRestore() async {
        guard initialRestorePhase == .pending, let selection = initialRestoreSelection else { return }
        guard selection == selectionOperationGeneration, !isRestoring, !Task.isCancelled else {
            settleInitialRestore()
            return
        }
        initialRestorePhase = .restoring
        isRestoring = true
        await performInitialRestore(selection: selection)
        await finishInitialRestore(selection: selection)
    }

    private func performInitialRestore(selection: UUID) async {
        guard await publishInitialRestore(selection: selection) else { return }
        do {
            try await session.restore()
            try Task.checkCancellation()
            guard initialRestoreIsCurrent(selection) else { return }
            notice = nil
        } catch is CancellationError { return }
        catch AccountError.sessionChanged { return }
        catch {
            guard initialRestoreIsCurrent(selection) else { return }
            notice = AccountError.message(for: error)
        }
        _ = await publishInitialRestore(selection: selection)
    }

    private func finishInitialRestore(selection: UUID) async {
        defer {
            isRestoring = false
            settleInitialRestore()
        }
        // Even a cancelled/stale restore can have invalidated an actor-side
        // credential. Reconcile a newly read authoritative snapshot, tied to
        // the selection in effect now rather than the original reservation.
        await reconcileInitialRestore(selection: selectionOperationGeneration, reportingFor: selection)
    }

    private func reconcileInitialRestore(selection: UUID, reportingFor original: UUID? = nil) async {
        guard selection == selectionOperationGeneration else { return }
        if user == nil, interactiveSignInSelections.contains(selection) { return }
        do {
            let latest = try await initialRestoreReconciliationOverview(session)
            guard selection == selectionOperationGeneration else { return }
            // A guest login owns publication of its committed identity and
            // continuation proof in one MainActor turn. Publishing it here
            // first would incorrectly expire that login's guest origin.
            if user == nil, interactiveSignInSelections.contains(selection) { return }
            apply(latest)
        } catch {
            if let original, initialRestoreIsCurrent(original), !Task.isCancelled, !(error is CancellationError) {
                notice = AccountError.message(for: error)
            }
        }
    }

    private func finishInteractiveSignIn(selection: UUID, published: Bool) async {
        interactiveSignInSelections.remove(selection)
        // A failed API or publication may leave a committed/saved identity in
        // the actor. Read it anew without refreshing a profile or borrowing a
        // later login's selection. Preserve the original sign-in error.
        if !published { await reconcileInitialRestore(selection: selection) }
    }

    func isCurrent(_ success: AccountSignInSuccess) -> Bool {
        lastProvenSuccess == success && user?.isUsable == true
            && success.target == AccountRequestBoundary(uid: user?.id, generation: identityGeneration)
    }

    func restore() async {
        guard !isRestoring else { return }
        // An initial restore can choose a saved identity, so it expires guest
        // continuation proofs. It must not reject an ordinary login whose
        // accepted identity is merely being published/refreshed by this restore.
        if user == nil { _ = beginSelectionOperation(advancingSelectionEpoch: false) }
        isRestoring = true
        defer { isRestoring = false }
        await publish()
        do {
            try await session.restore()
            notice = nil
        } catch is CancellationError { return }
        catch AccountError.sessionChanged { return }
        catch { notice = AccountError.message(for: error) }
        await publish()
    }

    func passwordSignIn(identifier: String, password: String, captcha: String?,
                        continuation: AccountSignInContinuation? = nil,
                        onCommitted: ((AccountSignInSuccess) -> Void)? = nil,
                        attemptID: UUID? = nil, onAuthenticated: (() -> Void)? = nil) async throws {
        try await interactiveSignIn(continuation: continuation, attemptID: attemptID,
                                    onCommitted: onCommitted, onAuthenticated: onAuthenticated) { attempt in
            try await session.passwordSignIn(identifier: identifier, password: password, captcha: captcha, attemptID: attempt)
        }
    }

    func sendVerification(address: VerificationAddress, captcha: String?) async throws -> VerificationChallenge {
        try await session.sendVerification(address: address, captcha: captcha)
    }

    func verify(_ challenge: VerificationChallenge, code: String, captcha: String?,
                continuation: AccountSignInContinuation? = nil,
                onCommitted: ((AccountSignInSuccess) -> Void)? = nil,
                attemptID: UUID? = nil, onAuthenticated: (() -> Void)? = nil) async throws {
        try await interactiveSignIn(continuation: continuation, attemptID: attemptID,
                                    onCommitted: onCommitted, onAuthenticated: onAuthenticated) { attempt in
            try await session.verify(challenge, code: code, captcha: captcha, attemptID: attempt)
        }
    }

    func signInWithWeChat(continuation: AccountSignInContinuation?, attemptID: UUID,
                          onCommitted: ((AccountSignInSuccess) -> Void)?, onAuthenticated: (() -> Void)?,
                          authorize: @MainActor @Sendable () async throws -> String) async throws {
        try await interactiveSignIn(continuation: continuation, attemptID: attemptID,
                                    onCommitted: onCommitted, onAuthenticated: onAuthenticated) { attempt in
            try await session.signInWithWeChat(attemptID: attempt, authorize: authorize)
        }
    }

    func weChatLoginAvailable() async -> Bool { await session.weChatLoginAvailable() }

    func weChatBinding(for accountID: String) async throws -> Bool {
        try await session.weChatBinding(for: accountID)
    }

    func changeWeChatBinding(code: String?, for accountID: String) async throws {
        try await session.changeWeChatBinding(code: code, for: accountID)
    }

    private func interactiveSignIn(continuation: AccountSignInContinuation?, attemptID: UUID?,
                                   onCommitted: ((AccountSignInSuccess) -> Void)?, onAuthenticated: (() -> Void)?,
                                   operation: (UUID) async throws -> AccountSignInCommit) async throws {
        try checkContinuation(continuation)
        let epoch = beginSelectionOperation()
        let attempt = attemptID ?? UUID()
        activeSignInAttemptID = attempt
        let continuationGeneration = selectionOperationGeneration
        interactiveSignInSelections.insert(continuationGeneration)
        do {
            let commit = try await operation(attempt)
            try await publishSignIn(commit, epoch: epoch, continuationGeneration: continuationGeneration,
                                    continuation: continuation, onCommitted: onCommitted, onAuthenticated: onAuthenticated)
            await finishInteractiveSignIn(selection: continuationGeneration, published: true)
        } catch {
            await finishInteractiveSignIn(selection: continuationGeneration, published: false)
            throw error
        }
    }

    func cancelSignIn(attemptID: UUID? = nil) async {
        if let attemptID, activeSignInAttemptID != attemptID { return }
        _ = beginSelectionOperation()
        let selection = selectionOperationGeneration
        // The actor checks again: another login may start while this call waits
        // to enter AccountSession after the Store-side check has succeeded.
        await session.cancelSignIn(attemptID: attemptID)
        await reconcileInitialRestore(selection: selection)
    }

    func authorization(forceRefresh: Bool = false) async throws -> AuthorizedAccount {
        do {
            let identity = try await session.authorization(forceRefresh: forceRefresh)
            await publish()
            guard user?.id == identity.userID else { throw AccountError.sessionChanged }
            return identity
        } catch {
            await publish()
            throw error
        }
    }

    func select(_ id: String) async throws {
        _ = beginSelectionOperation()
        try await session.select(id)
        await publish()
        await restore()
    }

    func remove(_ id: String) async throws {
        // Persist the detachment before removing the last saved credential.
        // Failure leaves the account and its existing data available to retry.
        try accountWillRemove(id)
        _ = beginSelectionOperation()
        let revocation = try await session.remove(id)
        // Clear private data and close identity-bound WebViews immediately;
        // a slow/offline remote sign-out must not delay the local transition.
        await publish()
        // Irreversible cleanup waits for the committed local removal, so a failed vault write
        // leaves the account and its data intact. It also runs after the identity change is
        // published, so identity-scoped stores can no longer write for the removed account.
        accountDidRemove(id)
        let revoked = await revocation.value
        notice = revoked ? nil : "已在此设备退出，暂时未能同步退出状态。"
    }

    func updateProfile(name: String, description: String) async throws {
        do {
            try await session.updateProfile(name: name, description: description)
            await publish()
        } catch {
            await publish()
            throw error
        }
    }

    func captcha() async throws -> CaptchaImage { try await session.captcha() }
    func verifyCaptcha(token: String, text: String) async throws -> String {
        try await session.verifyCaptcha(token: token, text: text)
    }

    private func publish() async {
        do {
            let next = try await session.overview()
            apply(next)
        } catch { notice = AccountError.message(for: error) }
    }

    private func initialRestoreIsCurrent(_ selection: UUID) -> Bool {
        initialRestorePhase == .restoring && initialRestoreSelection == selection
            && selectionOperationGeneration == selection
    }

    private func publishInitialRestore(selection: UUID) async -> Bool {
        defer { isAwaitingInitialLocalIdentity = false }
        do {
            let next = try await session.overview()
            try Task.checkCancellation()
            guard initialRestoreIsCurrent(selection) else { return false }
            apply(next)
            return true
        } catch {
            if initialRestoreIsCurrent(selection), !(error is CancellationError) {
                notice = AccountError.message(for: error)
            }
            return false
        }
    }

    private func settleInitialRestore() {
        isAwaitingInitialLocalIdentity = false
        guard isInitialRestorePending else { return }
        initialRestoreSelection = nil
        initialRestorePhase = .settled
    }

    private func publishSignIn(_ commit: AccountSignInCommit, epoch: Int, continuationGeneration: UUID,
                               continuation: AccountSignInContinuation?,
                               onCommitted: ((AccountSignInSuccess) -> Void)?,
                               onAuthenticated: (() -> Void)?) async throws {
        do {
            let next = try await signInOverview(session, commit)
            try checkContinuation(continuation)
            guard epoch == selectionOperationEpoch, activeSignInAttemptID == commit.attemptID,
                  next.activeID == commit.userID,
                  next.activeUser?.isUsable == true,
                  continuation == nil || continuationGeneration == selectionOperationGeneration else {
                throw AccountError.sessionChanged
            }
            // Keep publication and the continuation result in one MainActor turn.
            // A view rebuilt for this identity cannot substitute a later user.
            if next.revision >= overview.revision {
                apply(next)
            } else {
                // A newer profile for the same identity may already be visible.
                // Do not replace it with this earlier, matching login snapshot.
                guard overview.activeID == commit.userID, user?.isUsable == true else {
                    throw AccountError.sessionChanged
                }
            }
            notice = nil
            try Task.checkCancellation()
            onAuthenticated?()
            if let continuation {
                let success = AccountSignInSuccess(requestID: continuation.requestID, attemptID: commit.attemptID,
                    origin: continuation.origin,
                    target: AccountRequestBoundary(uid: commit.userID, generation: identityGeneration))
                lastProvenSuccess = success
                onCommitted?(success)
            }
        } catch {
            // Cancellation or an expired continuation does not roll back a login
            // already committed by the session. Publish its latest state only.
            await publish()
            throw error
        }
    }

    private func checkContinuation(_ continuation: AccountSignInContinuation?) throws {
        try Task.checkCancellation()
        guard let continuation else { return }
        guard continuation.origin.uid == nil, user == nil,
              continuation.origin == AccountRequestBoundary(uid: user?.id, generation: identityGeneration) else {
            throw AccountError.sessionChanged
        }
    }

    private func beginSelectionOperation(advancingSelectionEpoch: Bool = true) -> Int {
        if advancingSelectionEpoch {
            selectionOperationEpoch += 1
            activeSignInAttemptID = nil
        }
        lastProvenSuccess = nil
        selectionOperationGeneration = UUID()
        // A delayed startup task cannot refresh or publish over a later user
        // selection, including a same-UID choice or an in-flight manual login.
        settleInitialRestore()
        return selectionOperationEpoch
    }

    private func apply(_ next: AccountOverview, notifyIdentityChange: Bool = true) {
        guard next.revision >= overview.revision else { return }
        if next.activeID != overview.activeID {
            identityGeneration = UUID()
            if notifyIdentityChange {
                identityDidChange(next.activeID)
            }
        }
        overview = next
    }
}
