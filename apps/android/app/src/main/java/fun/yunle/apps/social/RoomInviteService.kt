package `fun`.yunle.apps.social

import `fun`.yunle.apps.account.AuthorizedAccount
import `fun`.yunle.apps.games.NativeGameRoomIntent
import `fun`.yunle.apps.readString
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.Locale

internal interface RoomInviteServing {
    suspend fun friends(skip: Int = 0, identity: AuthorizedAccount): RoomInvitePage<RoomInviteFriend>
    suspend fun messages(skip: Int = 0, identity: AuthorizedAccount): RoomInvitePage<RoomInviteMessage>
    suspend fun send(room: NativeGameRoomIntent, to: RoomInviteFriend, identity: AuthorizedAccount)
    suspend fun replyLater(inviteId: String, identity: AuthorizedAccount)
    suspend fun publicUser(identifier: String): PublicAccountProfile?
    suspend fun relation(toId: String, identity: AuthorizedAccount): FriendRelation
    suspend fun setFollowing(following: Boolean, id: String, identity: AuthorizedAccount)
}

internal class RoomInviteService(
    private val apiOrigin: String = DEFAULT_API_ORIGIN,
) : RoomInviteServing {
    private val baseOrigin = apiOrigin.trimEnd('/')

    init {
        val isLocalLoopback = baseOrigin.startsWith("http://127.0.0.1:") || baseOrigin.startsWith("http://localhost:")
        require(baseOrigin.startsWith("https://") || isLocalLoopback) {
            "RoomInviteService requires https origin or local loopback test origin"
        }
    }

    override suspend fun friends(skip: Int, identity: AuthorizedAccount): RoomInvitePage<RoomInviteFriend> =
        fetchPage(
            path = "v1/social/room-invites/friends",
            skip = skip,
            identity = identity,
            extraQuery = emptyMap(),
            parseItem = RoomInviteFriend::fromJson,
            idOf = { it.userId },
        )

    override suspend fun messages(skip: Int, identity: AuthorizedAccount): RoomInvitePage<RoomInviteMessage> =
        fetchPage(
            path = "v1/social/room-invites",
            skip = skip,
            identity = identity,
            extraQuery = mapOf("includeReplies" to "true"),
            parseItem = RoomInviteMessage::fromJson,
            idOf = { it.id },
        )

    override suspend fun send(room: NativeGameRoomIntent, to: RoomInviteFriend, identity: AuthorizedAccount) {
        val body = JSONObject()
            .put("targetId", to.userId)
            .put("inviteCode", room.inviteCode)
            .toString()
        val json = requestJson(
            path = "v1/social/room-invites",
            method = "POST",
            body = body,
            identity = identity,
        )
        requireSuccessReceipt(json)
    }

    override suspend fun replyLater(inviteId: String, identity: AuthorizedAccount) {
        if (inviteId.isEmpty() ||
            inviteId.contains('/') ||
            inviteId.contains('?') ||
            inviteId.contains('#') ||
            inviteId == "." ||
            inviteId == ".."
        ) {
            throw RoomInviteException(RoomInviteError.INVITE_UNAVAILABLE)
        }
        val encoded = URLEncoder.encode(inviteId, "UTF-8")
        val json = requestJson(
            path = "v1/social/room-invites/$encoded/defer",
            method = "POST",
            body = "{}",
            identity = identity,
        )
        requireSuccessReceipt(json)
    }

    /** Public profile lookup intentionally omits Authorization header, matching web /u behavior. */
    override suspend fun publicUser(identifier: String): PublicAccountProfile? {
        val key = identifier.trim()
        if (!UserLink.valid(key)) throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        val keys = if (UserLink.canBeLogin(key)) listOf("login", "userId") else listOf("userId")
        for (queryKey in keys) {
            val encoded = URLEncoder.encode(key, "UTF-8")
            val response = requestRaw(
                urlString = "$baseOrigin/v1/account/profiles?$queryKey=$encoded",
                method = "GET",
                body = null,
                identity = null,
            )
            if (response.status == 404) continue
            if (response.status != 200) throw RoomInviteException(RoomInviteError.UNAVAILABLE)
            val profile = runCatching {
                PublicAccountProfile.fromJson(JSONObject(response.body))
            }.getOrNull() ?: throw RoomInviteException(RoomInviteError.UNAVAILABLE)
            val matches = if (queryKey == "login") {
                profile.login.equals(key, ignoreCase = true)
            } else {
                profile.userId == key
            }
            if (!matches) throw RoomInviteException(RoomInviteError.UNAVAILABLE)
            return profile
        }
        return null
    }

    override suspend fun relation(toId: String, identity: AuthorizedAccount): FriendRelation {
        if (!UserLink.valid(toId) || toId == identity.userID) {
            throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        }
        val json = requestJson(
            path = "v1/social/relations/$toId",
            method = "GET",
            identity = identity,
        )
        return FriendRelation.fromJson(json) ?: throw RoomInviteException(RoomInviteError.UNAVAILABLE)
    }

    override suspend fun setFollowing(following: Boolean, id: String, identity: AuthorizedAccount) {
        if (!UserLink.valid(id) || id == identity.userID) {
            throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        }
        val json = requestJson(
            path = "v1/social/following/$id",
            method = if (following) "PUT" else "DELETE",
            identity = identity,
        )
        if (!json.has("following") || json.optBoolean("following") != following) {
            throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        }
    }

    private suspend fun <T> fetchPage(
        path: String,
        skip: Int,
        identity: AuthorizedAccount,
        extraQuery: Map<String, String>,
        parseItem: (JSONObject) -> T?,
        idOf: (T) -> String,
    ): RoomInvitePage<T> {
        if (skip !in 0..1_000_000) throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        val query = linkedMapOf("skip" to skip.toString(), "limit" to PAGE_SIZE.toString())
        query.putAll(extraQuery)
        val json = requestJson(path = path, method = "GET", query = query, identity = identity)
        val arr = json.optJSONArray("items") ?: throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        if (arr.length() > PAGE_SIZE) throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        val items = (0 until arr.length()).map { idx ->
            val obj = arr.optJSONObject(idx) ?: throw RoomInviteException(RoomInviteError.UNAVAILABLE)
            parseItem(obj) ?: throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        }
        if (items.map(idOf).toSet().size != items.size) {
            throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        }
        val nextSkip = if (json.has("nextSkip") && !json.isNull("nextSkip")) json.optInt("nextSkip") else null
        if (nextSkip != null && nextSkip != skip + PAGE_SIZE) {
            throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        }
        val repliesEnabled = if (json.has("repliesEnabled") && !json.isNull("repliesEnabled")) {
            json.optBoolean("repliesEnabled")
        } else {
            null
        }
        return RoomInvitePage(items = items, nextSkip = nextSkip, repliesEnabled = repliesEnabled)
    }

    private fun requireSuccessReceipt(json: JSONObject) {
        if (json.opt("ok") == true) return
        val error = when (json.readString("code")) {
            "room_unavailable", "invalid_room" -> RoomInviteError.ROOM_UNAVAILABLE
            "invite_unavailable" -> RoomInviteError.INVITE_UNAVAILABLE
            "not_mutual" -> RoomInviteError.NOT_MUTUAL
            "recipient_unavailable" -> RoomInviteError.RECIPIENT_UNAVAILABLE
            else -> RoomInviteError.UNAVAILABLE
        }
        throw RoomInviteException(error)
    }

    private data class RawResponse(val status: Int, val body: String)

    private suspend fun requestJson(
        path: String,
        method: String,
        query: Map<String, String> = emptyMap(),
        body: String? = null,
        identity: AuthorizedAccount?,
    ): JSONObject {
        val urlString = buildString {
            append(baseOrigin)
            append('/')
            append(path.trimStart('/'))
            if (query.isNotEmpty()) {
                append('?')
                append(
                    query.entries.joinToString("&") { (k, v) ->
                        "${URLEncoder.encode(k, "UTF-8")}=${URLEncoder.encode(v, "UTF-8")}"
                    },
                )
            }
        }
        val raw = requestRaw(urlString = urlString, method = method, body = body, identity = identity)
        if (raw.status == 401) throw RoomInviteException(RoomInviteError.UNAUTHORIZED)
        if (raw.status !in 200..299) throw RoomInviteException(RoomInviteError.UNAVAILABLE)
        return runCatching { JSONObject(raw.body) }.getOrNull()
            ?: throw RoomInviteException(RoomInviteError.UNAVAILABLE)
    }

    private suspend fun requestRaw(
        urlString: String,
        method: String,
        body: String?,
        identity: AuthorizedAccount?,
    ): RawResponse = withContext(Dispatchers.IO) {
        val conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            instanceFollowRedirects = false
            useCaches = false
            connectTimeout = 20_000
            readTimeout = 30_000
            setRequestProperty("Accept", "application/json")
            if (identity != null) {
                setRequestProperty("Authorization", "Bearer ${identity.accessToken}")
            }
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
            val stream = if (status in 200..299) conn.inputStream else conn.errorStream
            val bytes = stream?.use { input ->
                val buffer = ByteArray(8192)
                val out = ByteArrayOutputStream()
                while (true) {
                    val count = input.read(buffer)
                    if (count == -1) break
                    if (out.size() + count > MAX_RESPONSE_BYTES) {
                        throw RoomInviteException(RoomInviteError.UNAVAILABLE)
                    }
                    out.write(buffer, 0, count)
                }
                out.toByteArray()
            } ?: ByteArray(0)
            val contentType = conn.contentType?.lowercase(Locale.ROOT).orEmpty()
            if (status in 200..299 && contentType.isNotEmpty() && !contentType.startsWith("application/json")) {
                throw RoomInviteException(RoomInviteError.UNAVAILABLE)
            }
            RawResponse(status = status, body = bytes.toString(Charsets.UTF_8))
        } catch (e: RoomInviteException) {
            throw e
        } catch (t: Throwable) {
            throw RoomInviteException(RoomInviteError.UNAVAILABLE, t)
        } finally {
            conn.disconnect()
        }
    }

    companion object {
        const val DEFAULT_API_ORIGIN = "https://api.yunle.fun"
        const val PAGE_SIZE = 20
        private const val MAX_RESPONSE_BYTES = 512 * 1024
    }
}
