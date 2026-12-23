package `fun`.yunle.apps.games

import `fun`.yunle.apps.account.AuthorizedAccount
import `fun`.yunle.apps.readString
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID

internal interface NativeGameCatalogServing {
    suspend fun catalog(): NativeGameCatalog
}

internal class NativeGameCatalogService(
    private val endpoint: String = "https://play.yunle.fun/native/catalog-v1.json",
) : NativeGameCatalogServing {
    override suspend fun catalog(): NativeGameCatalog = withContext(Dispatchers.IO) {
        val uri = runCatching { URI(endpoint) }.getOrNull()
        val isLocalLoopback = uri?.scheme == "http" && (uri.host == "127.0.0.1" || uri.host == "localhost")
        if (!NativeGame.isPublicHttps(endpoint) && !isLocalLoopback) {
            throw NativeGameException(NativeGameError.INVALID_CATALOG)
        }
        val conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            instanceFollowRedirects = false
            useCaches = false
            connectTimeout = 15_000
            readTimeout = 20_000
            setRequestProperty("Accept", "application/json")
        }
        try {
            val status = conn.responseCode
            if (status != 200) throw NativeGameException(NativeGameError.INVALID_CATALOG)
            val contentType = conn.contentType?.lowercase(Locale.ROOT).orEmpty()
            if (!contentType.startsWith("application/json")) {
                throw NativeGameException(NativeGameError.INVALID_CATALOG)
            }
            val bytes = readLimited(conn, 1_048_576)
                ?: throw NativeGameException(NativeGameError.INVALID_CATALOG)
            NativeGameCatalog.decode(bytes.toString(Charsets.UTF_8))
        } catch (e: NativeGameException) {
            throw e
        } catch (t: Throwable) {
            throw NativeGameException(NativeGameError.INVALID_CATALOG, t)
        } finally {
            conn.disconnect()
        }
    }
}

internal class NativeGameCatalogStore(
    private val cacheFile: File,
    private val bundledLoader: () -> String?,
    private val service: NativeGameCatalogServing = NativeGameCatalogService(),
) {
    enum class Source { BUNDLED, SAVED, ONLINE }

    private val _catalog = MutableStateFlow<NativeGameCatalog?>(null)
    val catalog: StateFlow<NativeGameCatalog?> = _catalog.asStateFlow()

    private val _games = MutableStateFlow<List<NativeGame>>(emptyList())
    val games: StateFlow<List<NativeGame>> = _games.asStateFlow()

    private val _source = MutableStateFlow<Source?>(null)
    val source: StateFlow<Source?> = _source.asStateFlow()

    private val _isLoading = MutableStateFlow(false)
    val isLoading: StateFlow<Boolean> = _isLoading.asStateFlow()

    private val _error = MutableStateFlow<String?>(null)
    val error: StateFlow<String?> = _error.asStateFlow()

    @Volatile
    private var didAttemptLoad = false

    private val snapshotLock = Mutex()
    private var restored = false

    // Opening the home tab should not touch the game catalog or parse its assets.
    suspend fun restoreSnapshot() = snapshotLock.withLock {
        if (restored) return@withLock
        val snapshot = withContext(Dispatchers.IO) {
            val saved = runCatching {
                if (cacheFile.length() in 1L..1_048_576L) NativeGameCatalog.decode(cacheFile.readText()) else null
            }.getOrNull()
            if (saved != null) saved to Source.SAVED
            else runCatching { bundledLoader()?.let(NativeGameCatalog::decode) }.getOrNull()?.let { it to Source.BUNDLED }
        }
        snapshot?.let { (catalog, source) ->
            _catalog.value = catalog
            _games.value = catalog.games.filter { it.matchesFirstRelease }
            _source.value = source
        }
        restored = true
    }

    fun game(id: String): NativeGame? = _games.value.firstOrNull { it.gameId == id }

    suspend fun load(force: Boolean = false) {
        restoreSnapshot()
        if ((!force && didAttemptLoad) || !_isLoading.compareAndSet(false, true)) return
        didAttemptLoad = true
        try {
            val next = service.catalog()
            val needsSave = _source.value != Source.SAVED || _catalog.value != next
            _catalog.value = next
            _games.value = next.games.filter { it.matchesFirstRelease }
            _source.value = Source.ONLINE
            _error.value = null
            if (needsSave) withContext(Dispatchers.IO) {
                runCatching { writeAtomicUtf8(cacheFile, next.toJsonString()) }
            }
        } catch (c: CancellationException) {
            didAttemptLoad = false
            throw c
        } catch (t: Throwable) {
            _error.value = NativeGameError.message(t)
        } finally {
            _isLoading.value = false
        }
    }
}

internal data class NativeGameHistoryEntry(
    val gameId: String,
    val modeId: String,
    val lastReadyAtMillis: Long,
) {
    val id: String get() = gameId
}

internal class NativeGameHistoryStore(
    private val directory: File,
) {
    private val lock = Any()
    private val _entries = MutableStateFlow<List<NativeGameHistoryEntry>>(emptyList())
    val entries: StateFlow<List<NativeGameHistoryEntry>> = _entries.asStateFlow()

    private val _error = MutableStateFlow<String?>(null)
    val error: StateFlow<String?> = _error.asStateFlow()

    @Volatile
    var generation: UUID = UUID.randomUUID()
        private set

    @Volatile
    var accountId: String? = null
        private set

    @Volatile
    private var activated = false

    fun activate(accountId: String?) {
        synchronized(lock) {
            if (activated && this.accountId == accountId) return
            activated = true
            this.accountId = accountId
            generation = UUID.randomUUID()
            _entries.value = emptyList()
            _error.value = null
            val target = fileFor(accountId)
            if (!target.isFile) return
            try {
                val raw = target.readBytes()
                if (raw.size > 65_536) throw NativeGameException(NativeGameError.INVALID_CATALOG)
                val arr = JSONArray(raw.toString(Charsets.UTF_8))
                val restored = ArrayList<NativeGameHistoryEntry>(arr.length())
                val seen = mutableSetOf<String>()
                for (i in 0 until arr.length()) {
                    val obj = arr.optJSONObject(i) ?: throw NativeGameException(NativeGameError.INVALID_CATALOG)
                    val gId = obj.readString("gameId") ?: throw NativeGameException(NativeGameError.INVALID_CATALOG)
                    val mId = obj.readString("modeId") ?: throw NativeGameException(NativeGameError.INVALID_CATALOG)
                    val ts = obj.optLong("lastReadyAtMillis", -1L)
                    if (!NativeGame.validIdentifier(gId) ||
                        mId !in NativeGameMode.SUPPORTED_IDS ||
                        ts <= 0L ||
                        !seen.add(gId)
                    ) {
                        throw NativeGameException(NativeGameError.INVALID_CATALOG)
                    }
                    restored.add(NativeGameHistoryEntry(gId, mId, ts))
                }
                if (restored.size > 12) throw NativeGameException(NativeGameError.INVALID_CATALOG)
                _entries.value = restored.sortedByDescending { it.lastReadyAtMillis }
            } catch (_: Throwable) {
                _error.value = "本机最近游玩记录暂时无法读取。"
            }
        }
    }

    fun recordReady(
        gameId: String,
        modeId: String,
        accountId: String?,
        expectedGeneration: UUID? = null,
        nowMillis: Long = System.currentTimeMillis(),
    ) {
        synchronized(lock) {
            if (!activated ||
                this.accountId != accountId ||
                (expectedGeneration != null && expectedGeneration != generation) ||
                !NativeGame.validIdentifier(gameId) ||
                modeId !in NativeGameMode.SUPPORTED_IDS
            ) {
                return
            }
            val updated = (listOf(NativeGameHistoryEntry(gameId, modeId, nowMillis)) +
                _entries.value.filterNot { it.gameId == gameId })
                .sortedByDescending { it.lastReadyAtMillis }
                .take(12)
            _entries.value = updated
            val json = JSONArray().apply {
                updated.forEach { entry ->
                    put(
                        JSONObject()
                            .put("gameId", entry.gameId)
                            .put("modeId", entry.modeId)
                            .put("lastReadyAtMillis", entry.lastReadyAtMillis),
                    )
                }
            }
            try {
                writeAtomicUtf8(fileFor(accountId), json.toString())
                _error.value = null
            } catch (_: Throwable) {
                _error.value = "最近游玩已更新，本机暂时无法保存记录。"
            }
        }
    }

    private fun fileFor(accountId: String?): File {
        val scope = if (accountId != null) {
            "account-" + sha256Hex(accountId.toByteArray(Charsets.UTF_8))
        } else {
            "guest"
        }
        return File(directory, "$scope.json")
    }
}

internal interface NativePublicRoomServing {
    suspend fun rooms(): List<NativePublicRoom>
}

internal class NativePublicRoomService(
    private val endpoint: String = "https://api.play.yunle.fun/v1/rooms/public",
) : NativePublicRoomServing {
    override suspend fun rooms(): List<NativePublicRoom> = withContext(Dispatchers.IO) {
        val uri = runCatching { URI(endpoint) }.getOrNull()
        val isLocalLoopback = uri?.scheme == "http" && (uri.host == "127.0.0.1" || uri.host == "localhost")
        if (!NativeGame.isPublicHttps(endpoint) && !isLocalLoopback) {
            throw NativePublicRoomException(NativePublicRoomError.INVALID_RESPONSE)
        }
        val conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            instanceFollowRedirects = false
            useCaches = false
            connectTimeout = 15_000
            readTimeout = 20_000
            setRequestProperty("Accept", "application/json")
        }
        try {
            val status = conn.responseCode
            if (status != 200) throw NativePublicRoomException(NativePublicRoomError.UNAVAILABLE)
            val contentType = conn.contentType?.lowercase(Locale.ROOT).orEmpty()
            if (!contentType.startsWith("application/json")) {
                throw NativePublicRoomException(NativePublicRoomError.INVALID_RESPONSE)
            }
            val bytes = readLimited(conn, 65_536)
                ?: throw NativePublicRoomException(NativePublicRoomError.INVALID_RESPONSE)
            NativePublicRoom.decodeList(bytes.toString(Charsets.UTF_8))
        } catch (e: NativePublicRoomException) {
            throw e
        } catch (t: Throwable) {
            throw NativePublicRoomException(NativePublicRoomError.UNAVAILABLE, t)
        } finally {
            conn.disconnect()
        }
    }
}

internal interface NativeRoomCreating {
    suspend fun create(
        draft: NativeRoomCreationDraft,
        idempotencyKey: UUID,
        identity: AuthorizedAccount,
        consent: Boolean,
        isCurrent: suspend () -> Boolean = { true },
    ): NativeGameRoomIntent

    suspend fun roomCapacityStatus(identity: AuthorizedAccount): NativeRoomCapacityStatus =
        NativeRoomCapacityStatus.STANDARD

    suspend fun playmates(
        inviteCode: String,
        identity: AuthorizedAccount,
    ): List<`fun`.yunle.apps.social.Playmate> = emptyList()
}

internal interface NativeRecentRoomServing {
    suspend fun recentRooms(limit: Int = 10, identity: AuthorizedAccount): List<NativeRecentRoom>
}

internal class NativeRoomCreationService(
    private val origin: String = "https://play.yunle.fun",
    private val apiOrigin: String = "https://api.play.yunle.fun",
) : NativeRoomCreating, NativeRecentRoomServing {
    // The WebView needs the full, validated Set-Cookie header. Native requests
    // use only the name/value pair and revoke their own session after creation.
    suspend fun exchangeSession(identity: AuthorizedAccount): String =
        exchangeSessionWithAccess(identity).first

    private suspend fun exchangeSessionWithAccess(
        identity: AuthorizedAccount,
    ): Pair<String, NativeRoomCapacityStatus> {
        val sessionExchangeBody = JSONObject()
            .put("accessToken", identity.accessToken)
            .toString()
        val (connectedJson, sessionHeaders) = sendJson(
            urlString = "${apiOrigin.trimEnd('/')}/v1/session/exchange",
            method = "POST",
            body = sessionExchangeBody,
        )
        val userObj = connectedJson.optJSONObject("user")
        val connectedUserId = userObj?.readString("userId")
        val sessionCookie = extractPlaySessionCookie(sessionHeaders)
        if (connectedJson.opt("ok") != true || connectedUserId != identity.userID || sessionCookie == null) {
            throw NativeRoomCreationException(NativeRoomCreationError.INVALID_RESPONSE)
        }
        val isUnavailable = connectedJson.optBoolean("roomCapacityUnavailable", false)
        val entitlements = userObj.optJSONArray("entitlements")
        var hasEightPlayer = false
        if (entitlements != null) {
            for (i in 0 until entitlements.length()) {
                if (entitlements.optString(i) == "room.capacity.8") {
                    hasEightPlayer = true
                    break
                }
            }
        }
        val status = NativeRoomCapacityStatus(
            maxCapacity = if (!isUnavailable && hasEightPlayer) 8 else 4,
            isUnavailable = isUnavailable,
        )
        return sessionCookie to status
    }

    override suspend fun roomCapacityStatus(identity: AuthorizedAccount): NativeRoomCapacityStatus {
        val (fullCookie, status) = exchangeSessionWithAccess(identity)
        val sessionCookie = fullCookie.substringBefore(';')
        try {
            return status
        } finally {
            withContext(NonCancellable) {
                runCatching {
                    sendJson(
                        urlString = "${apiOrigin.trimEnd('/')}/v1/session",
                        method = "DELETE",
                        body = null,
                        cookie = sessionCookie,
                    )
                }
            }
        }
    }

    override suspend fun recentRooms(limit: Int, identity: AuthorizedAccount): List<NativeRecentRoom> {
        val bounded = limit.coerceIn(1, 10)
        val sessionCookie = exchangeSession(identity).substringBefore(';')
        try {
            val (json, _) = sendJson(
                urlString = "${apiOrigin.trimEnd('/')}/v1/rooms/recent?limit=$bounded",
                method = "GET",
                body = null,
                cookie = sessionCookie,
            )
            return NativeRecentRoom.decodeList(json.toString())
        } catch (e: NativeRoomCreationException) {
            when (e.error) {
                NativeRoomCreationError.UNAUTHORIZED -> throw NativeRecentRoomException(NativeRecentRoomError.UNAUTHORIZED, e)
                NativeRoomCreationError.INVALID_RESPONSE -> throw NativeRecentRoomException(NativeRecentRoomError.INVALID_RESPONSE, e)
                else -> throw NativeRecentRoomException(NativeRecentRoomError.UNAVAILABLE, e)
            }
        } finally {
            withContext(NonCancellable) {
                runCatching {
                    sendJson(
                        urlString = "${apiOrigin.trimEnd('/')}/v1/session",
                        method = "DELETE",
                        body = null,
                        cookie = sessionCookie,
                    )
                }
            }
        }
    }

    override suspend fun create(
        draft: NativeRoomCreationDraft,
        idempotencyKey: UUID,
        identity: AuthorizedAccount,
        consent: Boolean,
        isCurrent: suspend () -> Boolean,
    ): NativeGameRoomIntent {
        val payload = draft.payloadJson()
        val sessionCookie = exchangeSession(identity).substringBefore(';')

        try {
            if (!isCurrent()) throw NativeRoomCreationException(NativeRoomCreationError.IDENTITY_CHANGED)
            val (createdJson, _) = sendJson(
                urlString = "${apiOrigin.trimEnd('/')}/v1/rooms",
                method = "POST",
                body = payload,
                cookie = sessionCookie,
                idempotencyKey = idempotencyKey.toString().lowercase(Locale.ROOT),
            )
            val roomObj = createdJson.optJSONObject("room")
            val inviteCode = roomObj?.readString("inviteCode")
            val capacity = roomObj?.optInt("roomCapacity", -1) ?: -1
            if (createdJson.opt("ok") != true || capacity != draft.roomCapacity || inviteCode == null) {
                throw NativeRoomCreationException(NativeRoomCreationError.INVALID_RESPONSE)
            }
            val intent = NativeGameRoomIntent.parseInput(inviteCode)
            if (intent.inviteCode != inviteCode) {
                throw NativeRoomCreationException(NativeRoomCreationError.INVALID_RESPONSE)
            }
            return intent
        } finally {
            withContext(NonCancellable) {
                runCatching {
                    sendJson(
                        urlString = "${apiOrigin.trimEnd('/')}/v1/session",
                        method = "DELETE",
                        body = null,
                        cookie = sessionCookie,
                    )
                }
            }
        }
    }

    override suspend fun playmates(
        inviteCode: String,
        identity: AuthorizedAccount,
    ): List<`fun`.yunle.apps.social.Playmate> {
        if (!NativeGameRoomIntent.validCode(inviteCode)) return emptyList()
        val sessionCookie = exchangeSession(identity)
        return try {
            val payload = JSONObject()
                .put("inviteCode", inviteCode)
                .put("includePlaymates", "true")
                .toString()
            val (json, _) = sendJson(
                urlString = "${apiOrigin.trimEnd('/')}/v1/rooms/availability",
                method = "POST",
                body = payload,
                cookie = sessionCookie,
            )
            if (json.opt("ok") != true || json.opt("available") != true) return emptyList()
            val arr = json.optJSONArray("playmates") ?: return emptyList()
            if (arr.length() > 7) return emptyList()
            `fun`.yunle.apps.social.Playmate.listFromJsonArray(arr)
        } finally {
            withContext(NonCancellable) {
                runCatching {
                    sendJson(
                        urlString = "${apiOrigin.trimEnd('/')}/v1/session",
                        method = "DELETE",
                        body = null,
                        cookie = sessionCookie,
                    )
                }
            }
        }
    }

    private suspend fun sendJson(
        urlString: String,
        method: String,
        body: String?,
        cookie: String? = null,
        idempotencyKey: String? = null,
    ): Pair<JSONObject, List<String>> = withContext(Dispatchers.IO) {
        val conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            instanceFollowRedirects = false
            useCaches = false
            connectTimeout = 20_000
            readTimeout = 30_000
            setRequestProperty("Accept", "application/json")
            setRequestProperty("Origin", origin)
            if (cookie != null) setRequestProperty("Cookie", cookie)
            if (idempotencyKey != null) setRequestProperty("Idempotency-Key", idempotencyKey)
            if (body != null) {
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }
        }
        try {
            if (body != null) {
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            }
            val status = conn.responseCode
            when (status) {
                401 -> throw NativeRoomCreationException(NativeRoomCreationError.UNAUTHORIZED)
                403 -> throw NativeRoomCreationException(NativeRoomCreationError.FORBIDDEN)
                in 200..299 -> Unit
                else -> throw NativeRoomCreationException(NativeRoomCreationError.UNAVAILABLE)
            }
            val contentType = conn.contentType?.lowercase(Locale.ROOT).orEmpty()
            if (!contentType.startsWith("application/json")) {
                throw NativeRoomCreationException(NativeRoomCreationError.INVALID_RESPONSE)
            }
            val bytes = readLimited(conn, 1_048_576)
                ?: throw NativeRoomCreationException(NativeRoomCreationError.INVALID_RESPONSE)
            val setCookies = conn.headerFields
                .entries
                .firstOrNull { it.key.equals("Set-Cookie", ignoreCase = true) }
                ?.value
                .orEmpty()
            JSONObject(bytes.toString(Charsets.UTF_8)) to setCookies
        } catch (e: NativeRoomCreationException) {
            throw e
        } catch (t: Throwable) {
            throw NativeRoomCreationException(NativeRoomCreationError.UNAVAILABLE, t)
        } finally {
            conn.disconnect()
        }
    }

    private fun extractPlaySessionCookie(setCookieHeaders: List<String>): String? {
        val matches = setCookieHeaders.mapNotNull { header ->
            val segments = header.split(';').map { it.trim() }
            val nv = segments.firstOrNull() ?: return@mapNotNull null
            val eqIdx = nv.indexOf('=')
            if (eqIdx <= 0) return@mapNotNull null
            val name = nv.substring(0, eqIdx).trim()
            val value = nv.substring(eqIdx + 1).trim()
            if (name != "__Host-ylf_play_session" || value.isEmpty()) return@mapNotNull null
            val attrs = segments.drop(1).map { it.lowercase(Locale.ROOT) }
            val hasSecure = attrs.contains("secure")
            val hasHttpOnly = attrs.contains("httponly")
            val hasRootPath = attrs.contains("path=/")
            val hasDomain = attrs.any { it.startsWith("domain=") }
            if (!hasSecure || !hasHttpOnly || !hasRootPath || hasDomain) return@mapNotNull null
            header
        }
        return matches.singleOrNull()
    }

}

private fun readLimited(conn: HttpURLConnection, limit: Int): ByteArray? {
    conn.inputStream.use { stream ->
        val buffer = ByteArray(8192)
        val out = ByteArrayOutputStream()
        while (true) {
            val count = stream.read(buffer)
            if (count == -1) break
            if (out.size() + count > limit) return null
            out.write(buffer, 0, count)
        }
        return out.toByteArray()
    }
}

internal fun writeAtomicUtf8(target: File, text: String) {
    target.parentFile?.mkdirs()
    val tmp = File(target.parentFile, ".${target.name}.${UUID.randomUUID()}.tmp")
    try {
        tmp.writeText(text, Charsets.UTF_8)
        Files.move(tmp.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING)
    } finally {
        if (tmp.exists()) tmp.delete()
    }
}

internal fun sha256Hex(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
