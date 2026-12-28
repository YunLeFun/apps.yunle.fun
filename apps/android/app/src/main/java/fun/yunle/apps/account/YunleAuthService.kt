package `fun`.yunle.apps.account

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

interface AccountAuthenticating {
    suspend fun exchangeAuthorizationCode(request: OidcSignInRequest, deviceID: String): AuthTokenResponse
    suspend fun refresh(refreshToken: String, deviceID: String): AuthTokenResponse
    suspend fun user(accessToken: String, deviceID: String): AccountUser
    suspend fun profile(userID: String, deviceID: String): AccountProfile? = null
    suspend fun signOut(accessToken: String, deviceID: String)
    suspend fun uploadAvatar(jpeg: ByteArray, accessToken: String, deviceID: String): String =
        throw AccountException(AccountError.INVALID_RESPONSE)

    suspend fun updateProfile(
        userID: String,
        name: String,
        description: String,
        avatar: String? = null,
        accessToken: String,
        deviceID: String,
    ): AccountProfile
}

data class PkceChallenge(
    val state: String,
    val codeVerifier: String,
    val codeChallenge: String,
)

internal fun interface YunleAuthHttpTransport {
    suspend fun send(
        urlString: String,
        method: String,
        body: ByteArray?,
        contentType: String?,
        accessToken: String?,
        deviceID: String,
    ): Pair<Int, String>
}

class YunleAuthService(
    private val authOrigin: String = AUTH_ORIGIN,
    private val apiOrigin: String = PLATFORM_API_ORIGIN,
    private val clientId: String = CLIENT_ID,
    private val redirectUri: String = REDIRECT_URI,
) : AccountAuthenticating {
    internal var transport: YunleAuthHttpTransport? = null
    private val baseAuthOrigin = authOrigin.trimEnd('/')
    private val baseApiOrigin = apiOrigin.trimEnd('/')

    fun buildAuthorizationUrl(
        state: String,
        codeChallenge: String,
        prompt: String? = null,
    ): String {
        if (state.isEmpty() || codeChallenge.isEmpty()) {
            throw AccountException(AccountError.INVALID_RESPONSE)
        }
        val params = buildList {
            add("response_type" to "code")
            add("client_id" to clientId)
            add("redirect_uri" to redirectUri)
            add("scope" to DEFAULT_SCOPES)
            add("resource" to RESOURCE)
            add("state" to state)
            add("code_challenge" to codeChallenge)
            add("code_challenge_method" to "S256")
            prompt?.takeIf { it.isNotBlank() }?.let { add("prompt" to it) }
        }
        val query = params.joinToString("&") { (k, v) -> "${encodeForm(k)}=${encodeForm(v)}" }
        return "$baseAuthOrigin/api/auth/oauth2/authorize?$query"
    }

    fun parseCallback(
        callbackUrl: String,
        expectedState: String,
        codeVerifier: String,
    ): OidcSignInRequest {
        val queryItems = validatedCallbackQuery(callbackUrl, expectedState, redirectUri)
        val errorCode = queryItems["error"]
        if (errorCode != null) {
            if (errorCode == "access_denied") throw AccountException(AccountError.CANCELLED)
            throw AccountException(mapError(400, errorCode))
        }

        val code = queryItems["code"]?.takeIf { it.isNotEmpty() }
        if (code == null || codeVerifier.isEmpty()) {
            throw AccountException(AccountError.INVALID_RESPONSE)
        }
        return OidcSignInRequest(code = code, codeVerifier = codeVerifier, redirectUri = redirectUri)
    }

    override suspend fun exchangeAuthorizationCode(
        request: OidcSignInRequest,
        deviceID: String,
    ): AuthTokenResponse {
        if (request.code.isEmpty() || request.codeVerifier.isEmpty() || request.redirectUri.isEmpty()) {
            throw AccountException(AccountError.INVALID_RESPONSE)
        }
        return requestTokens(
            form = listOf(
                "grant_type" to "authorization_code",
                "client_id" to clientId,
                "code" to request.code,
                "redirect_uri" to request.redirectUri,
                "code_verifier" to request.codeVerifier,
                "resource" to RESOURCE,
            ),
            fallbackRefreshToken = null,
            deviceID = deviceID,
        )
    }

    override suspend fun refresh(refreshToken: String, deviceID: String): AuthTokenResponse {
        if (refreshToken.isEmpty()) throw AccountException(AccountError.EXPIRED_SESSION)
        return requestTokens(
            form = listOf(
                "grant_type" to "refresh_token",
                "client_id" to clientId,
                "refresh_token" to refreshToken,
                "resource" to RESOURCE,
            ),
            fallbackRefreshToken = refreshToken,
            deviceID = deviceID,
        )
    }

    override suspend fun user(accessToken: String, deviceID: String): AccountUser {
        val raw = requestRaw(
            urlString = "$baseAuthOrigin/api/auth/oauth2/userinfo",
            method = "GET",
            accessToken = accessToken,
            deviceID = deviceID,
        )
        return runCatching { AccountUser.fromJson(JSONObject(raw)) }
            .getOrElse { throw (it as? AccountException ?: AccountException(AccountError.INVALID_RESPONSE, it)) }
    }

    override suspend fun signOut(accessToken: String, deviceID: String) {
        // OIDC public tokens are cleared locally; auth.yunle.fun does not expose an oauth2 revocation endpoint.
    }

    private val managedAvatar = Regex("https://assets[.]yunle[.]fun/avatars/[a-z0-9_-]+[.](webp|png|jpe?g)", RegexOption.IGNORE_CASE)
    private val providerAvatar = Regex(
        """https://(avatars[.]githubusercontent[.]com|(thirdwx|wx|thirdqq|q[1-4])[.]qlogo[.]cn|lh[3-6][.]googleusercontent[.]com)/[^\s\\]+""",
        RegexOption.IGNORE_CASE,
    )

    private fun parseProfile(raw: String, userID: String): AccountProfile {
        val json = runCatching { JSONObject(raw) }.getOrNull()
        if (json == null || json.opt("userId") != userID) throw AccountException(AccountError.INVALID_RESPONSE)
        fun field(key: String) = (json.opt(key) as? String)?.trim()?.takeIf(String::isNotEmpty)
        return AccountProfile(
            userId = userID,
            nickname = field("nickname"),
            login = field("login"),
            avatar = field("avatar")?.takeIf { managedAvatar.matches(it) || providerAvatar.matches(it) },
            description = json.opt("description") as? String,
        )
    }

    override suspend fun profile(userID: String, deviceID: String): AccountProfile {
        val raw = requestRaw(
            urlString = "$baseApiOrigin/v1/account/profiles?userId=${encodeForm(userID)}",
            method = "GET",
            deviceID = deviceID,
            timeoutMillis = 2_000,
        )
        return parseProfile(raw, userID)
    }

    override suspend fun uploadAvatar(jpeg: ByteArray, accessToken: String, deviceID: String): String {
        if (jpeg.isEmpty() || jpeg.size > 2 * 1024 * 1024) throw AccountException(AccountError.INVALID_RESPONSE)
        val data = "data:image/jpeg;base64," + java.util.Base64.getEncoder().encodeToString(jpeg)
        val payload = JSONObject().put("contentType", "image/jpeg").put("data", data)
        val raw = requestRaw("$baseApiOrigin/v1/avatars", "POST", payload.toString().toByteArray(),
            "application/json", accessToken, deviceID)
        return runCatching { JSONObject(raw).getString("fileID") }.getOrNull()?.takeIf(managedAvatar::matches)
            ?: throw AccountException(AccountError.INVALID_RESPONSE)
    }

    override suspend fun updateProfile(
        userID: String,
        name: String,
        description: String,
        avatar: String?,
        accessToken: String,
        deviceID: String,
    ): AccountProfile {
        val body = JSONObject()
            .apply {
                if (avatar != null) {
                    if (!managedAvatar.matches(avatar)) throw AccountException(AccountError.INVALID_RESPONSE)
                    put("avatar", avatar)
                }
            }
            .put("nickname", name)
            .put("description", description)
            .toString()
            .toByteArray(Charsets.UTF_8)
        val raw = requestRaw(
            urlString = "$baseApiOrigin/v1/account/profiles/me",
            method = "PATCH",
            body = body,
            contentType = "application/json",
            accessToken = accessToken,
            deviceID = deviceID,
        )
        return parseProfile(raw, userID)
    }

    private suspend fun requestTokens(
        form: List<Pair<String, String>>,
        fallbackRefreshToken: String?,
        deviceID: String,
    ): AuthTokenResponse {
        val body = form.joinToString("&") { (k, v) -> "${encodeForm(k)}=${encodeForm(v)}" }
            .toByteArray(Charsets.UTF_8)
        val raw = requestRaw(
            urlString = "$baseAuthOrigin/api/auth/oauth2/token",
            method = "POST",
            body = body,
            contentType = "application/x-www-form-urlencoded; charset=utf-8",
            deviceID = deviceID,
        )
        val json = runCatching { JSONObject(raw) }
            .getOrElse { throw AccountException(AccountError.INVALID_RESPONSE, it) }

        val accessToken = json.optString("access_token").takeIf { it.isNotEmpty() }
            ?: throw AccountException(AccountError.INVALID_RESPONSE)
        val refreshToken = json.optString("refresh_token").takeIf { it.isNotEmpty() }
            ?: fallbackRefreshToken?.takeIf { it.isNotEmpty() }
            ?: throw AccountException(AccountError.INVALID_RESPONSE)
        val expiresIn = json.optInt("expires_in", 0)
        if (expiresIn <= 0) throw AccountException(AccountError.INVALID_RESPONSE)

        val subject = json.optString("sub").takeIf { it.isNotEmpty() }
            ?: jwtSubject(json.optString("id_token").takeIf { it.isNotEmpty() })
            ?: jwtSubject(accessToken)
            ?: user(accessToken = accessToken, deviceID = deviceID).id
        if (subject.isEmpty()) throw AccountException(AccountError.INVALID_RESPONSE)

        return AuthTokenResponse(
            accessToken = accessToken,
            refreshToken = refreshToken,
            expiresIn = expiresIn,
            subject = subject,
        )
    }

    private suspend fun requestRaw(
        urlString: String,
        method: String,
        body: ByteArray? = null,
        contentType: String? = null,
        accessToken: String? = null,
        deviceID: String,
        timeoutMillis: Int? = null,
    ): String {
        val custom = transport
        if (custom != null) {
            val (code, text) = custom.send(urlString, method, body, contentType, accessToken, deviceID)
            if (code !in 200..299) {
                val parsed = runCatching { JSONObject(text) }.getOrNull()
                val errCode = parsed?.optString("error")?.takeIf { it.isNotEmpty() }
                    ?: parsed?.optString("code")?.takeIf { it.isNotEmpty() }
                throw AccountException(mapError(code, errCode))
            }
            return text
        }
        return withContext(Dispatchers.IO) {
        val conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            instanceFollowRedirects = false
            useCaches = false
            connectTimeout = timeoutMillis ?: 20_000
            readTimeout = timeoutMillis ?: 30_000
            setRequestProperty("Accept", "application/json")
            setRequestProperty("x-device-id", deviceID)
            if (accessToken != null) {
                setRequestProperty("Authorization", "Bearer $accessToken")
            }
            if (body != null) {
                doOutput = true
                if (contentType != null) {
                    setRequestProperty("Content-Type", contentType)
                }
            }
        }
        try {
            if (body != null) {
                conn.outputStream.use { it.write(body) }
            }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val bytes = stream?.use { input ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(8192)
                var total = 0
                while (true) {
                    val count = input.read(buf)
                    if (count == -1) break
                    total += count
                    if (total > MAX_BODY_BYTES) throw AccountException(AccountError.INVALID_RESPONSE)
                    out.write(buf, 0, count)
                }
                out.toByteArray()
            } ?: ByteArray(0)
            val text = String(bytes, Charsets.UTF_8)
            if (code !in 200..299) {
                val parsed = runCatching { JSONObject(text) }.getOrNull()
                val errCode = parsed?.optString("error")?.takeIf { it.isNotEmpty() }
                    ?: parsed?.optString("code")?.takeIf { it.isNotEmpty() }
                throw AccountException(mapError(code, errCode))
            }
            text
        } catch (e: AccountException) {
            throw e
        } catch (e: IOException) {
            throw e
        } catch (e: Throwable) {
            throw AccountException(AccountError.UNAVAILABLE, e)
        } finally {
            conn.disconnect()
        }
        }
    }

    companion object {
        internal fun validatedCallbackQuery(
            callbackUrl: String,
            expectedState: String,
            redirectUri: String = REDIRECT_URI,
        ): Map<String, String> {
            val expected = runCatching { URI(redirectUri) }.getOrNull()
                ?: throw AccountException(AccountError.INVALID_RESPONSE)
            val incoming = runCatching { URI(callbackUrl) }.getOrNull()
                ?: throw AccountException(AccountError.INVALID_RESPONSE)
            if (!incoming.scheme.equals(expected.scheme, ignoreCase = true) ||
                !(incoming.host ?: "").equals(expected.host ?: "", ignoreCase = true) ||
                (incoming.path ?: "") != (expected.path ?: "")
            ) {
                throw AccountException(AccountError.INVALID_RESPONSE)
            }

            val queryItems = linkedMapOf<String, String>()
            val rawQuery = incoming.rawQuery.orEmpty()
            if (rawQuery.isNotEmpty()) {
                for (pair in rawQuery.split('&')) {
                    if (pair.isEmpty()) continue
                    val parts = pair.split('=', limit = 2)
                    val key = URLDecoder.decode(parts[0], Charsets.UTF_8.name())
                    val value = if (parts.size == 2) URLDecoder.decode(parts[1], Charsets.UTF_8.name()) else ""
                    if (key == "state" && key in queryItems) throw AccountException(AccountError.INVALID_RESPONSE)
                    queryItems[key] = value
                }
            }

            if (expectedState.isEmpty() || queryItems["state"] != expectedState) {
                throw AccountException(AccountError.INVALID_RESPONSE)
            }
            return queryItems
        }

        const val AUTH_ORIGIN = "https://auth.yunle.fun"
        const val PLATFORM_API_ORIGIN = "https://api.yunle.fun"
        const val PROFILE_NAMESPACE = "https://auth.yunle.fun/api/auth"
        const val CLIENT_ID = "apps-native"
        const val REDIRECT_URI = "yunlefun://auth/callback"
        const val DEFAULT_SCOPES = "openid profile email offline_access"
        const val RESOURCE = "https://api.yunle.fun"
        private const val MAX_BODY_BYTES = 1024 * 1024
        private val rng = SecureRandom()

        fun makePkceChallenge(): PkceChallenge {
            val encoder = Base64.getUrlEncoder().withoutPadding()
            val verifierBytes = ByteArray(32)
            rng.nextBytes(verifierBytes)
            val codeVerifier = encoder.encodeToString(verifierBytes)
            val digest = MessageDigest.getInstance("SHA-256")
                .digest(codeVerifier.toByteArray(Charsets.US_ASCII))
            val codeChallenge = encoder.encodeToString(digest)
            val stateBytes = ByteArray(24)
            rng.nextBytes(stateBytes)
            val state = encoder.encodeToString(stateBytes)
            return PkceChallenge(
                state = state,
                codeVerifier = codeVerifier,
                codeChallenge = codeChallenge,
            )
        }

        fun jwtSubject(token: String?): String? {
            if (token.isNullOrEmpty()) return null
            val parts = token.split('.')
            if (parts.size != 3) return null
            return runCatching {
                val payloadBytes = Base64.getUrlDecoder().decode(parts[1])
                val sub = JSONObject(String(payloadBytes, Charsets.UTF_8)).optString("sub")
                sub.takeIf { it.isNotEmpty() }
            }.getOrNull()
        }

        fun mapError(status: Int, code: String?): AccountError = when (code) {
            "invalid_grant", "invalid_token", "unauthenticated", "access_token_expired" ->
                AccountError.EXPIRED_SESSION
            "invalid_status", "user_disabled", "account_restricted" ->
                AccountError.BLOCKED_ACCOUNT
            "access_denied" ->
                AccountError.CANCELLED
            else -> when (status) {
                429 -> AccountError.RATE_LIMITED
                401 -> AccountError.EXPIRED_SESSION
                else -> AccountError.UNAVAILABLE
            }
        }

        fun contactCenter(userId: String, phone: Boolean): String? {
            if (userId.isBlank() || userId.length > 256) return null
            val channel = if (phone) "phone" else "email"
            return "$AUTH_ORIGIN/account/contacts#uid=${encodeForm(userId)}&channel=$channel"
        }

        private fun encodeForm(value: String): String =
            URLEncoder.encode(value, Charsets.UTF_8.name()).replace("+", "%20")
    }
}
