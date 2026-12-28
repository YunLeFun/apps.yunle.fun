package `fun`.yunle.apps.account

import java.io.BufferedInputStream
import java.io.Closeable
import java.net.InetAddress
import java.net.ServerSocket
import java.net.URLDecoder
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class YunleAuthServiceTest {
    @Test
    fun contactRouteEscapesAccountAndKeepsIdentityInFragment() {
        assertEquals("https://auth.yunle.fun/account/contacts#uid=id%26channel%3Dphone&channel=email",
            YunleAuthService.contactCenter("id&channel=phone", false))
        assertNull(YunleAuthService.contactCenter("", true))
        assertNull(YunleAuthService.contactCenter("a".repeat(257), true))
    }

    @Test
    fun avatarRequiresManagedFileAndPatchesOnlyAfterValidation() = runBlocking {
        val api = YunleAuthService()
        var url = "https://assets.yunle.fun/avatars/guest.jpg"
        var writes = 0
        api.transport = YunleAuthHttpTransport { path, method, body, _, token, _ ->
            assertEquals("test-token", token)
            val json = JSONObject(body!!.decodeToString())
            if (path.endsWith("/v1/avatars")) {
                assertEquals("POST", method)
                assertEquals("data:image/jpeg;base64,AQID", json.getString("data"))
                200 to JSONObject().put("fileID", url).toString()
            } else {
                assertEquals("PATCH", method)
                assertEquals(url, json.getString("avatar"))
                writes++
                200 to JSONObject().put("userId", "a").put("avatar", url).toString()
            }
        }
        val jpeg = byteArrayOf(1, 2, 3)
        val avatar = api.uploadAvatar(jpeg, "test-token", "unit")
        api.updateProfile("a", "nick", "", avatar, "test-token", "unit")
        url = "https://other.invalid/avatars/guest.jpg"
        assertTrue(runCatching { api.uploadAvatar(jpeg, "test-token", "unit") }.isFailure)
        assertTrue(runCatching { api.updateProfile("a", "nick", "", url, "test-token", "unit") }.isFailure)
        assertEquals(1, writes)
    }

    private data class RecordedRequest(
        val method: String,
        val path: String,
        val headers: Map<String, String>,
        val body: String,
    )

    private class LocalStubServer(
        private val handler: (RecordedRequest) -> Pair<Int, String>,
    ) : Closeable {
        private val server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        private val pool = Executors.newCachedThreadPool()
        val requests = ConcurrentLinkedQueue<RecordedRequest>()
        val origin: String get() = "http://127.0.0.1:${server.localPort}"

        init {
            pool.execute {
                while (!server.isClosed) {
                    val socket = runCatching { server.accept() }.getOrNull() ?: break
                    pool.execute {
                        socket.use { s ->
                            val input = BufferedInputStream(s.getInputStream())
                            val buf = ArrayList<Byte>()
                            while (true) {
                                val b = input.read()
                                if (b == -1) return@use
                                buf.add(b.toByte())
                                val n = buf.size
                                if (n >= 4 &&
                                    buf[n - 4] == '\r'.code.toByte() &&
                                    buf[n - 3] == '\n'.code.toByte() &&
                                    buf[n - 2] == '\r'.code.toByte() &&
                                    buf[n - 1] == '\n'.code.toByte()
                                ) {
                                    break
                                }
                            }
                            val lines = buf.toByteArray().toString(Charsets.UTF_8).split("\r\n").filter { it.isNotEmpty() }
                            val parts = lines.first().split(' ')
                            val headers = linkedMapOf<String, String>()
                            var contentLength = 0
                            for (line in lines.drop(1)) {
                                val idx = line.indexOf(':')
                                if (idx <= 0) continue
                                val k = line.substring(0, idx).trim().lowercase()
                                val v = line.substring(idx + 1).trim()
                                headers[k] = v
                                if (k == "content-length") contentLength = v.toIntOrNull() ?: 0
                            }
                            val bodyBytes = ByteArray(contentLength)
                            var offset = 0
                            while (offset < contentLength) {
                                val read = input.read(bodyBytes, offset, contentLength - offset)
                                if (read == -1) break
                                offset += read
                            }
                            val req = RecordedRequest(parts[0], parts[1], headers, bodyBytes.toString(Charsets.UTF_8))
                            requests.add(req)
                            val (status, resBody) = handler(req)
                            val resBytes = resBody.toByteArray(Charsets.UTF_8)
                            val head = buildString {
                                append("HTTP/1.1 $status OK\r\n")
                                append("Content-Type: application/json; charset=utf-8\r\n")
                                append("Content-Length: ${resBytes.size}\r\n")
                                append("Connection: close\r\n\r\n")
                            }.toByteArray(Charsets.US_ASCII)
                            s.getOutputStream().apply {
                                write(head)
                                write(resBytes)
                                flush()
                            }
                        }
                    }
                }
            }
        }

        override fun close() {
            runCatching { server.close() }
            pool.shutdownNow()
        }
    }

    private fun fakeJwt(sub: String): String {
        val enc = Base64.getUrlEncoder().withoutPadding()
        val header = enc.encodeToString("""{"alg":"none"}""".toByteArray(Charsets.UTF_8))
        val payload = enc.encodeToString(JSONObject().put("sub", sub).toString().toByteArray(Charsets.UTF_8))
        return "$header.$payload.sig"
    }

    private fun parseQuery(url: String): Map<String, String> {
        val rawQuery = url.substringAfter('?', "")
        if (rawQuery.isEmpty()) return emptyMap()
        return rawQuery.split('&').associate { pair ->
            val parts = pair.split('=', limit = 2)
            URLDecoder.decode(parts[0], "UTF-8") to URLDecoder.decode(parts.getOrElse(1) { "" }, "UTF-8")
        }
    }

    private fun parseForm(raw: String): Map<String, String> =
        parseQuery("?$raw")

    @Test
    fun `builds OIDC authorization URL with PKCE S256 and parses callbacks`() {
        val service = YunleAuthService()
        val pkce = YunleAuthService.makePkceChallenge()
        val expectedChallenge = Base64.getUrlEncoder().withoutPadding().encodeToString(
            MessageDigest.getInstance("SHA-256").digest(pkce.codeVerifier.toByteArray(Charsets.US_ASCII)),
        )
        assertEquals(expectedChallenge, pkce.codeChallenge)

        val authUrl = service.buildAuthorizationUrl(
            state = pkce.state,
            codeChallenge = pkce.codeChallenge,
            prompt = "login",
        )
        assertTrue(authUrl.startsWith("https://auth.yunle.fun/api/auth/oauth2/authorize?"))
        val query = parseQuery(authUrl)
        assertEquals("code", query["response_type"])
        assertEquals("apps-native", query["client_id"])
        assertEquals("yunlefun://auth/callback", query["redirect_uri"])
        assertEquals("openid profile email offline_access", query["scope"])
        assertEquals("https://api.yunle.fun", query["resource"])
        assertEquals(pkce.state, query["state"])
        assertEquals(pkce.codeChallenge, query["code_challenge"])
        assertEquals("S256", query["code_challenge_method"])
        assertEquals("login", query["prompt"])

        val ok = service.parseCallback(
            callbackUrl = "yunlefun://auth/callback?code=auth_code_1&state=${pkce.state}",
            expectedState = pkce.state,
            codeVerifier = pkce.codeVerifier,
        )
        assertEquals("auth_code_1", ok.code)
        assertEquals(pkce.codeVerifier, ok.codeVerifier)
        assertEquals("yunlefun://auth/callback", ok.redirectUri)

        val mismatched = runCatching {
            service.parseCallback("yunlefun://auth/callback?code=c&state=wrong", pkce.state, pkce.codeVerifier)
        }.exceptionOrNull() as? AccountException
        assertEquals(AccountError.INVALID_RESPONSE, mismatched?.error)

        val wrongHost = runCatching {
            service.parseCallback("yunlefun://other/callback?code=c&state=${pkce.state}", pkce.state, pkce.codeVerifier)
        }.exceptionOrNull() as? AccountException
        assertEquals(AccountError.INVALID_RESPONSE, wrongHost?.error)

        val denied = runCatching {
            service.parseCallback("yunlefun://auth/callback?error=access_denied&state=${pkce.state}", pkce.state, pkce.codeVerifier)
        }.exceptionOrNull() as? AccountException
        assertEquals(AccountError.CANCELLED, denied?.error)

        val urlNoPrompt = service.buildAuthorizationUrl(pkce.state, pkce.codeChallenge)
        assertNull(parseQuery(urlNoPrompt)["prompt"])
    }

    @Test
    fun `exchanges code refreshes token fetches userinfo and updates profile`() = runBlocking {
        LocalStubServer { req ->
            when {
                req.method == "POST" && req.path == "/api/auth/oauth2/token" -> {
                    val form = parseForm(req.body)
                    when (form["grant_type"]) {
                        "authorization_code" -> {
                            assertEquals("code_1", form["code"])
                            assertEquals("verifier_1", form["code_verifier"])
                            assertEquals("yunlefun://auth/callback", form["redirect_uri"])
                            assertEquals("apps-native", form["client_id"])
                            assertEquals("https://api.yunle.fun", form["resource"])
                            200 to JSONObject()
                                .put("access_token", "acc_1")
                                .put("refresh_token", "ref_1")
                                .put("expires_in", 3600)
                                .put("id_token", fakeJwt("uid_oidc_1"))
                                .toString()
                        }
                        "refresh_token" -> {
                            assertEquals("ref_1", form["refresh_token"])
                            200 to JSONObject()
                                .put("access_token", "acc_2")
                                .put("expires_in", 7200)
                                .toString()
                        }
                        else -> 400 to """{"error":"unsupported_grant_type"}"""
                    }
                }
                req.method == "GET" && req.path == "/api/auth/oauth2/userinfo" -> {
                    assertTrue(req.headers["authorization"]?.startsWith("Bearer acc_") == true)
                    200 to JSONObject()
                        .put("sub", "uid_oidc_1")
                        .put("preferred_username", "yunyou")
                        .put("nickname", "云游")
                        .put("description", "Builder")
                        .put("email", "yun@yunle.fun")
                        .put("phone_number", "+8613800138000")
                        .toString()
                }
                else -> 404 to """{"error":"not_found"}"""
            }
        }.use { server ->
            val service = YunleAuthService(authOrigin = server.origin, apiOrigin = server.origin)

            val tokens = service.exchangeAuthorizationCode(
                OidcSignInRequest(code = "code_1", codeVerifier = "verifier_1", redirectUri = YunleAuthService.REDIRECT_URI),
                deviceID = "dev-1",
            )
            assertEquals("acc_1", tokens.accessToken)
            assertEquals("ref_1", tokens.refreshToken)
            assertEquals("uid_oidc_1", tokens.subject)

            val refreshed = service.refresh("ref_1", deviceID = "dev-1")
            assertEquals("acc_2", refreshed.accessToken)
            assertEquals("ref_1", refreshed.refreshToken)
            assertEquals("uid_oidc_1", refreshed.subject)

            val user = service.user("acc_2", deviceID = "dev-1")
            assertEquals("uid_oidc_1", user.id)
            assertEquals("云游", user.name)
            assertEquals("yunyou", user.username)
            assertEquals("Builder", user.description)
        }

        // Verify PATCH /v1/account/profiles/me via transport abstraction (OpenJDK HttpURLConnection blocks PATCH on desktop JVM).
        var capturedPatchMethod: String? = null
        var capturedPatchUrl: String? = null
        var capturedPatchToken: String? = null
        var capturedPatchBody: String? = null
        val patchService = YunleAuthService().apply {
            transport = YunleAuthHttpTransport { urlString, method, body, contentType, accessToken, deviceID ->
                capturedPatchUrl = urlString
                capturedPatchMethod = method
                capturedPatchToken = accessToken
                capturedPatchBody = body?.toString(Charsets.UTF_8)
                assertEquals("application/json", contentType)
                assertEquals("dev-1", deviceID)
                200 to """{"userId":"uid_oidc_1","nickname":"新昵称","description":"新简介"}"""
            }
        }
        patchService.updateProfile("uid_oidc_1", "新昵称", "新简介", accessToken = "acc_2", deviceID = "dev-1")
        assertEquals("PATCH", capturedPatchMethod)
        assertEquals("https://api.yunle.fun/v1/account/profiles/me", capturedPatchUrl)
        assertEquals("acc_2", capturedPatchToken)
        val patchJson = JSONObject(capturedPatchBody!!)
        assertEquals("新昵称", patchJson.getString("nickname"))
        assertEquals("新简介", patchJson.getString("description"))
    }
}
