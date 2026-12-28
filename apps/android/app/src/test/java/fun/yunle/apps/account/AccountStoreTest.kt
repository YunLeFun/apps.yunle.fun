package `fun`.yunle.apps.account

import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private class FakeAccountApi : AccountAuthenticating {
    val usersByToken = mutableMapOf<String, AccountUser>()
    var refreshCounter = 0

    override suspend fun exchangeAuthorizationCode(
        request: OidcSignInRequest,
        deviceID: String,
    ): AuthTokenResponse {
        val id = when {
            request.code.contains("alice") -> "user_alice"
            request.code.contains("bob") -> "user_bob"
            else -> throw AccountException(AccountError.EXPIRED_SESSION)
        }
        val token = "acc_${id}_${++refreshCounter}"
        usersByToken[token] = AccountUser(id = id, name = request.code, username = request.code)
        return AuthTokenResponse(
            accessToken = token,
            refreshToken = "ref_${id.removePrefix("user_")}_$refreshCounter",
            expiresIn = 3600,
            subject = id,
        )
    }

    override suspend fun refresh(refreshToken: String, deviceID: String): AuthTokenResponse {
        val uid = refreshToken.split("_")[1].let { "user_$it" }
        val token = "acc_${uid}_${++refreshCounter}"
        usersByToken[token] = AccountUser(id = uid, name = uid)
        return AuthTokenResponse(
            accessToken = token,
            refreshToken = "ref_${uid.removePrefix("user_")}_$refreshCounter",
            expiresIn = 3600,
            subject = uid,
        )
    }

    override suspend fun user(accessToken: String, deviceID: String): AccountUser =
        usersByToken[accessToken] ?: throw AccountException(AccountError.EXPIRED_SESSION)

    override suspend fun signOut(accessToken: String, deviceID: String) {}

    override suspend fun updateProfile(
        userID: String,
        name: String,
        description: String,
        avatar: String?,
        accessToken: String,
        deviceID: String,
    ): AccountProfile {
        val current = usersByToken[accessToken] ?: throw AccountException(AccountError.EXPIRED_SESSION)
        usersByToken[accessToken] = current.copy(name = name, description = description)
        return AccountProfile(userID, name, avatar = avatar, description = description)
    }
}

class AccountStoreTest {
    @Test
    fun `sign in switch and remove track identityGeneration and vault persistence`() = runBlocking {
        val vault = InMemoryAccountVault()
        val api = FakeAccountApi()
        val retiredIds = mutableListOf<String>()
        val identityHistory = mutableListOf<String?>()

        val store = AccountStore(
            session = AccountSession(api = api, vault = vault),
            accountWillRemove = { retiredIds += it },
            identityDidChange = { identityHistory += it },
        )

        store.signInWithOidc(OidcSignInRequest(code = "alice", codeVerifier = "v1", redirectUri = YunleAuthService.REDIRECT_URI))
        assertEquals("user_alice", store.user?.id)
        val genAlice1 = store.identityGeneration.value

        store.signInWithOidc(OidcSignInRequest(code = "bob", codeVerifier = "v2", redirectUri = YunleAuthService.REDIRECT_URI))
        assertEquals("user_bob", store.user?.id)
        val genBob = store.identityGeneration.value
        assertNotEquals(genAlice1, genBob)

        // Switching back to A advances identityGeneration so stale requests are rejected
        store.select("user_alice")
        assertEquals("user_alice", store.user?.id)
        val genAlice2 = store.identityGeneration.value
        assertNotEquals(genAlice1, genAlice2)

        store.updateProfile(name = "Alice Updated", description = "Builder")
        assertEquals("Alice Updated", store.user?.name)
        assertEquals("Builder", store.user?.description)

        store.remove("user_alice")
        assertNull(store.user)
        assertTrue("user_alice" in retiredIds)
        assertEquals(listOf("user_alice", "user_bob", "user_alice", null), identityHistory)

        // Vault survives store recreation with remaining saved account (Bob)
        val reloaded = AccountStore(session = AccountSession(api = api, vault = vault))
        reloaded.prepareInitialRestore()
        reloaded.consumeInitialRestore()
        assertEquals(listOf("user_bob"), reloaded.overview.value.users.map { it.id })
    }

    @Test
    fun `oidc broker delivers matching callback and fails cleanly on cancel`() = runBlocking {
        val deferred = YunleOidcAuthBroker.begin("state-1")
        assertTrue(YunleOidcAuthBroker.deliver("yunlefun://auth/callback?code=c1&state=state-1"))
        assertEquals("yunlefun://auth/callback?code=c1&state=state-1", deferred.await())

        val cancelled = YunleOidcAuthBroker.begin("state-2")
        YunleOidcAuthBroker.cancel(cancelled)
        val thrown = runCatching { cancelled.await() }.exceptionOrNull() as? AccountException
        assertEquals(AccountError.CANCELLED, thrown?.error)
    }

    @Test
    fun `stale callbacks leave the current browser sign-in pending`() = runBlocking {
        val current = YunleOidcAuthBroker.begin("current")
        try {
            val redirect = YunleAuthService.REDIRECT_URI
            for (query in listOf(
                "code=x&state=old", "error=access_denied&state=old",
                "code=x", "code=x&state=old&state=current", "state=%",
            )) {
                assertFalse(YunleOidcAuthBroker.deliver("$redirect?$query"))
                assertFalse(current.isCompleted)
            }
            val valid = "$redirect?code=ok&state=current"
            assertTrue(YunleOidcAuthBroker.deliver(valid))
            assertEquals(valid, current.await())
            assertFalse(YunleOidcAuthBroker.deliver(valid))
        } finally {
            YunleOidcAuthBroker.cancel(current)
        }
    }

    @Test
    fun `same generation does not advance without active user change`() = runBlocking {
        val store = AccountStore(session = AccountSession(api = FakeAccountApi(), vault = InMemoryAccountVault()))
        val initialGen: UUID = store.identityGeneration.value
        store.prepareInitialRestore()
        store.consumeInitialRestore()
        assertNull(store.user)
        assertEquals(initialGen, store.identityGeneration.value)
    }
}
