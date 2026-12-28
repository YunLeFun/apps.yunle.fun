package `fun`.yunle.apps.account

import java.net.SocketTimeoutException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AccountProfileTest {
    private val vault = InMemoryAccountVault()
    private val api = YunleAuthService()
    private val session = AccountSession(api, vault)
    private val jpeg = byteArrayOf(1, 2, 3)
    private val avatar = "https://assets.yunle.fun/avatars/alice_new.webp"
    private var saved = """{"userId":"alice","nickname":"保存后","avatar":"$avatar","description":""}"""
    private var profile: Pair<Int, String> = 503 to "{}"
    private var profileTimeout = false
    private var onPatch: suspend () -> Unit = {}
    private var onRead: suspend () -> Unit = {}

    init {
        api.transport = YunleAuthHttpTransport { url, method, body, _, token, _ ->
            when {
                url.endsWith("/token") -> {
                    val id = if (body!!.decodeToString().contains("code=bob")) "bob" else "alice"
                    200 to """{"access_token":"$id","refresh_token":"test","expires_in":3600,"sub":"$id"}"""
                }
                url.endsWith("/userinfo") && token == "bob" -> 200 to """{"sub":"bob","name":"小雨"}"""
                url.endsWith("/profiles?userId=bob") -> 404 to "{}"
                url.endsWith("/userinfo") -> {
                    onRead()
                    200 to """{"sub":"alice","email":"a@example.org","name":"旧昵称","user_desc":"旧简介"}"""
                }
                url.endsWith("/profiles?userId=alice") -> {
                    assertEquals("GET", method)
                    assertNull(token)
                    if (profileTimeout) throw SocketTimeoutException("Simulated profile timeout")
                    profile
                }
                url.endsWith("/avatars") -> 200 to """{"fileID":"$avatar"}"""
                url.endsWith("/profiles/me") -> {
                    assertEquals("PATCH", method)
                    assertEquals(avatar, JSONObject(body!!.decodeToString()).getString("avatar"))
                    onPatch()
                    200 to saved
                }
                else -> error("Unexpected request: $url")
            }
        }
    }

    private suspend fun signIn(name: String = "alice") {
        session.signInWithOidc(OidcSignInRequest(name, "v1", YunleAuthService.REDIRECT_URI))
    }

    @Test
    fun saveUsesProfileReceiptAndSurvivesStaleIdentityOnReopen() = runBlocking {
        signIn()
        session.updateProfile("保存后", "", jpeg, "alice")
        val expected = session.overview().activeUser!!
        assertEquals(avatar, expected.picture)
        assertEquals("保存后", expected.name)
        assertTrue(expected.description.isNullOrEmpty())
        assertEquals("a@example.org", expected.email)
        val reopened = AccountSession(api, vault)
        reopened.restore()
        val restored = reopened.overview().activeUser!!
        assertEquals(avatar, restored.picture)
        assertEquals("保存后", restored.name)
        assertTrue(restored.description.isNullOrEmpty())
        profile = 200 to """{"userId":"alice","nickname":"其他设备","login":"cloud","avatar":"$avatar"}"""
        reopened.refreshProfile()
        assertEquals("其他设备", reopened.overview().activeUser!!.name)
        assertEquals("cloud", reopened.overview().activeUser!!.username)
    }

    @Test
    fun profileTimeoutDoesNotBlockSignInAndOmittedBioCannotRestoreClearedText() = runBlocking {
        profileTimeout = true
        signIn()
        assertEquals("旧简介", session.overview().activeUser!!.description)
        saved = """{"userId":"alice","nickname":"新昵称","avatar":"$avatar"}"""
        session.updateProfile("新昵称", "", jpeg, "alice")
        assertTrue(session.overview().activeUser!!.description.isNullOrEmpty())
        val restored = AccountSession(api, vault)
        restored.restore()
        assertEquals(avatar, restored.overview().activeUser!!.picture)
        assertTrue(restored.overview().activeUser!!.description.isNullOrEmpty())
        profileTimeout = false
        profile = 200 to saved
        restored.refreshProfile()
        assertTrue(restored.overview().activeUser!!.description.isNullOrEmpty())
    }

    @Test
    fun mismatchedProfileCannotReplaceActiveUser() = runBlocking {
        saved = """{"userId":"bob","nickname":"不应显示"}"""
        profile = 200 to saved
        signIn()
        val before = session.overview().activeUser!!
        assertEquals("旧昵称", before.name)
        val error = runCatching { session.updateProfile("新昵称", "", jpeg, "alice") }.exceptionOrNull()
        assertEquals(AccountError.INVALID_RESPONSE, (error as? AccountException)?.error)
        assertEquals(before, session.overview().activeUser)
    }

    @Test
    fun rapidSwitchBackRejectsLateSaveReceipt() = runBlocking {
        signIn("bob")
        signIn()
        val before = session.overview().users
        onPatch = {
            session.select("bob")
            session.select("alice")
        }
        val error = runCatching { session.updateProfile("过时", "", jpeg, "alice") }.exceptionOrNull()
        assertEquals(AccountError.SESSION_CHANGED, (error as? AccountException)?.error)
        assertEquals(before, session.overview().users)
    }

    @Test
    fun refreshThatStartedBeforeSaveCannotRevertNewAvatar() = runBlocking {
        signIn()
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        onRead = {
            onRead = {}
            started.complete(Unit)
            release.await()
        }
        val refresh = async { session.refreshProfile() }
        started.await()
        profile = 200 to """{"userId":"alice","nickname":"旧昵称"}"""
        try {
            session.updateProfile("保存后", "", jpeg, "alice")
        } finally {
            release.complete(Unit)
        }
        refresh.await()
        assertEquals(avatar, session.overview().activeUser!!.picture)
    }
}
