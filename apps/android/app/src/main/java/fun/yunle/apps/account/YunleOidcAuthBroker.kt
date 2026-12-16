package `fun`.yunle.apps.account

import kotlinx.coroutines.CompletableDeferred

/** Bridges system-browser OIDC callback URIs back to the pending sign-in flow. */
internal object YunleOidcAuthBroker {
    private val lock = Any()
    private var pendingState: String? = null
    private var pendingDeferred: CompletableDeferred<String>? = null

    fun begin(state: String): CompletableDeferred<String> {
        synchronized(lock) {
            pendingDeferred?.completeExceptionally(AccountException(AccountError.CANCELLED))
            val next = CompletableDeferred<String>()
            pendingState = state
            pendingDeferred = next
            return next
        }
    }

    fun deliver(callbackUrl: String): Boolean {
        val target = synchronized(lock) {
            val expectedState = pendingState
            val deferred = pendingDeferred
            if (expectedState == null || deferred == null) {
                return@synchronized null
            }
            // A late browser redirect must not consume a newer sign-in attempt.
            try {
                YunleAuthService.validatedCallbackQuery(callbackUrl, expectedState)
            } catch (_: AccountException) {
                return@synchronized null
            }
            pendingState = null
            pendingDeferred = null
            deferred
        } ?: return false
        return target.complete(callbackUrl)
    }

    fun cancel(deferred: CompletableDeferred<String>? = null) {
        synchronized(lock) {
            if (deferred != null && pendingDeferred !== deferred) return
            pendingDeferred?.completeExceptionally(AccountException(AccountError.CANCELLED))
            pendingDeferred = null
            pendingState = null
        }
    }
}
