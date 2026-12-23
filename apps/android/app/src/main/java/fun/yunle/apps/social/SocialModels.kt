package `fun`.yunle.apps.social

import `fun`.yunle.apps.account.AccountUser
import `fun`.yunle.apps.games.NativeGame
import `fun`.yunle.apps.games.NativeGameRoomIntent
import `fun`.yunle.apps.readString
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.util.Locale

internal object UserLink {
    private val ID_RE = Regex("^[A-Za-z0-9_-]{1,128}$")
    private val LOGIN_RE = Regex("^[A-Za-z][A-Za-z0-9_-]{2,24}$")
    private val ALLOWED_HOSTS = setOf("yunle.fun", "www.yunle.fun", "apps.yunle.fun")

    fun valid(value: String?): Boolean = !value.isNullOrEmpty() && ID_RE.matches(value)

    fun canBeLogin(value: String): Boolean = LOGIN_RE.matches(value)

    fun parseProfileUrl(rawUrl: String?): String? {
        val value = rawUrl?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val uri = runCatching { URI(value) }.getOrNull() ?: return null
        if (uri.rawUserInfo != null || uri.rawQuery != null || uri.rawFragment != null) return null
        val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
        val host = uri.host?.lowercase(Locale.ROOT) ?: return null
        val rawPath = uri.rawPath.orEmpty().removeSuffix("/")
        val key = when {
            scheme == "https" && host in ALLOWED_HOSTS && uri.port in listOf(-1, 443) -> {
                val segments = rawPath.split('/')
                if (segments.size == 3 && segments[0].isEmpty() && segments[1] == "u") segments[2] else null
            }
            scheme == "yunlefun" && host == "u" && uri.port == -1 -> {
                val segments = rawPath.split('/')
                if (segments.size == 2 && segments[0].isEmpty()) segments[1] else null
            }
            else -> null
        }
        return key?.takeIf(::valid)
    }

    fun identifier(input: String): String? {
        val term = input.trim()
        val bare = if (term.startsWith("@")) term.drop(1) else term
        if (valid(bare)) return bare
        return parseProfileUrl(term)
    }

    fun url(key: String): String = "https://yunle.fun/u/$key"
}

internal data class PublicCloudAchievement(
    val id: String,
    val name: String,
    val description: String? = null,
    val effect: String? = null,
    val condition: String? = null,
    val goal: Int? = null,
    val progress: Int? = null,
    val unlockedAt: Double? = null,
) {
    val isUnlocked: Boolean
        get() = unlockedAt != null || (goal != null && goal > 0 && progress != null && progress >= goal)

    companion object {
        fun fromJson(json: JSONObject): PublicCloudAchievement? {
            val id = json.readString("id") ?: return null
            val name = json.readString("name") ?: return null
            val goal = if (json.has("goal") && !json.isNull("goal")) json.optInt("goal") else null
            val progress = if (json.has("progress") && !json.isNull("progress")) json.optInt("progress") else null
            val unlockedAt = if (json.has("unlockedAt") && !json.isNull("unlockedAt")) {
                json.optDouble("unlockedAt").takeIf { it.isFinite() }
            } else {
                null
            }
            return PublicCloudAchievement(
                id = id,
                name = name,
                description = json.readString("description"),
                effect = json.readString("effect"),
                condition = json.readString("condition"),
                goal = goal,
                progress = progress,
                unlockedAt = unlockedAt,
            )
        }
    }
}

internal data class PublicCloudAchievements(
    val items: List<PublicCloudAchievement> = emptyList(),
    val equippedId: String? = null,
) {
    val unlockedItems: List<PublicCloudAchievement>
        get() {
            val unlocked = items.filter { it.isUnlocked }
            val equippedKey = equippedId ?: return unlocked
            val idx = unlocked.indexOfFirst { it.id == equippedKey }
            if (idx <= 0) return unlocked
            return buildList {
                add(unlocked[idx])
                unlocked.forEachIndexed { i, item -> if (i != idx) add(item) }
            }
        }

    val equipped: PublicCloudAchievement?
        get() = equippedId?.let { id -> unlockedItems.firstOrNull { it.id == id } }

    companion object {
        fun fromJson(json: JSONObject): PublicCloudAchievements {
            val arr = json.optJSONArray("items")
            val items = if (arr != null) {
                (0 until arr.length()).mapNotNull { i ->
                    arr.optJSONObject(i)?.let(PublicCloudAchievement::fromJson)
                }
            } else {
                emptyList()
            }
            return PublicCloudAchievements(
                items = items,
                equippedId = json.readString("equippedId"),
            )
        }
    }
}

internal data class PublicAccountProfile(
    val userId: String,
    val nickname: String? = null,
    val login: String? = null,
    val avatar: String? = null,
    val description: String? = null,
    val followersCount: Int? = null,
    val followingCount: Int? = null,
    val hideFollowers: Boolean? = null,
    val hideFollowing: Boolean? = null,
    val isMember: Boolean? = null,
    val cloudAchievements: PublicCloudAchievements? = null,
) {
    val displayName: String
        get() = nickname?.trim()?.takeIf { it.isNotEmpty() }
            ?: login?.trim()?.takeIf { it.isNotEmpty() }
            ?: "云乐坊用户"

    val profileLink: String
        get() = UserLink.url(login?.trim()?.takeIf { it.isNotEmpty() } ?: userId)

    fun toAccountUser(): AccountUser = AccountUser(
        id = userId,
        name = displayName,
        username = login?.trim()?.takeIf { it.isNotEmpty() },
        picture = avatar?.trim()?.takeIf { it.isNotEmpty() },
        description = description,
    )

    companion object {
        fun fromJson(json: JSONObject): PublicAccountProfile? {
            val userId = json.readString("userId") ?: return null
            if (!UserLink.valid(userId)) return null
            return PublicAccountProfile(
                userId = userId,
                nickname = json.readString("nickname"),
                login = json.readString("login"),
                avatar = json.readString("avatar"),
                description = json.readString("description"),
                followersCount = if (json.has("followersCount") && !json.isNull("followersCount")) {
                    json.optInt("followersCount")
                } else {
                    null
                },
                followingCount = if (json.has("followingCount") && !json.isNull("followingCount")) {
                    json.optInt("followingCount")
                } else {
                    null
                },
                hideFollowers = if (json.has("hideFollowers") && !json.isNull("hideFollowers")) {
                    json.optBoolean("hideFollowers")
                } else {
                    null
                },
                hideFollowing = if (json.has("hideFollowing") && !json.isNull("hideFollowing")) {
                    json.optBoolean("hideFollowing")
                } else {
                    null
                },
                isMember = if (json.has("isMember") && !json.isNull("isMember")) {
                    json.optBoolean("isMember")
                } else {
                    null
                },
                cloudAchievements = json.optJSONObject("cloudAchievements")?.let(PublicCloudAchievements::fromJson),
            )
        }
    }
}

internal data class RoomInviteFriend(
    val userId: String,
    val login: String? = null,
    val nickname: String,
    val avatar: String? = null,
    val playing: Boolean? = null,
    val inviteCode: String? = null,
    val isMember: Boolean? = null,
    val isFollowing: Boolean? = null,
) {
    val id: String get() = userId

    val displayName: String
        get() = nickname.trim().takeIf { it.isNotEmpty() }
            ?: login?.trim()?.takeIf { it.isNotEmpty() }
            ?: "云乐坊用户"

    fun toAccountUser(): AccountUser = AccountUser(
        id = userId,
        name = displayName,
        username = login?.trim()?.takeIf { it.isNotEmpty() },
        picture = avatar?.trim()?.takeIf { it.isNotEmpty() },
    )

    companion object {
        fun fromJson(json: JSONObject): RoomInviteFriend? {
            val userId = json.readString("userId") ?: return null
            if (!UserLink.valid(userId)) return null
            return RoomInviteFriend(
                userId = userId,
                login = json.readString("login"),
                nickname = json.readString("nickname").orEmpty(),
                avatar = json.readString("avatar"),
                playing = if (json.has("playing") && !json.isNull("playing")) json.optBoolean("playing") else null,
                inviteCode = json.readString("inviteCode"),
                isMember = if (json.has("isMember") && !json.isNull("isMember")) json.optBoolean("isMember") else null,
                isFollowing = if (json.has("isFollowing") && !json.isNull("isFollowing")) json.optBoolean("isFollowing") else null,
            )
        }
    }
}

internal data class RoomInviteMessage(
    val id: String,
    val read: Boolean? = null,
    val actorNickname: String,
    val type: String? = null,
    val roomInviteCode: String? = null,
    val roomInviteGameId: String? = null,
    val roomInviteReply: String? = null,
) {
    val intent: NativeGameRoomIntent?
        get() {
            val code = roomInviteCode ?: return null
            if (!NativeGameRoomIntent.validCode(code)) return null
            return runCatching { NativeGameRoomIntent.parseInput(code) }.getOrNull()
        }

    val isLaterReply: Boolean get() = type == "room_invite_reply" && roomInviteReply == "later"
    val hasRepliedLater: Boolean get() = roomInviteReply == "later"

    companion object {
        fun fromJson(json: JSONObject): RoomInviteMessage? {
            val id = json.readString("id") ?: return null
            val actorNickname = json.optJSONObject("actor")?.readString("nickname") ?: "好友"
            val roomObj = json.optJSONObject("roomInvite")
            return RoomInviteMessage(
                id = id,
                read = if (json.has("read") && !json.isNull("read")) json.optBoolean("read") else null,
                actorNickname = actorNickname,
                type = json.readString("type"),
                roomInviteCode = roomObj?.readString("inviteCode"),
                roomInviteGameId = roomObj?.readString("gameId") ?: json.readString("roomInviteGameId"),
                roomInviteReply = json.readString("roomInviteReply"),
            )
        }
    }
}

internal data class RoomInvitePage<Item>(
    val items: List<Item>,
    val nextSkip: Int? = null,
    val repliesEnabled: Boolean? = null,
)

internal data class FriendRelation(
    val isFollowing: Boolean,
    val isFollowedBy: Boolean,
) {
    val isFriend: Boolean get() = isFollowing && isFollowedBy

    companion object {
        fun fromJson(json: JSONObject): FriendRelation? {
            if (!json.has("isFollowing") || !json.has("isFollowedBy")) return null
            return FriendRelation(
                isFollowing = json.optBoolean("isFollowing"),
                isFollowedBy = json.optBoolean("isFollowedBy"),
            )
        }
    }
}

internal data class Playmate(
    val userId: String,
    val nickname: String,
    val gameId: String,
    val avatar: String? = null,
) {
    val id: String get() = userId

    val displayName: String
        get() = nickname.trim().takeIf { it.isNotEmpty() } ?: "云乐坊用户"

    fun toAccountUser(): AccountUser = AccountUser(
        id = userId,
        name = displayName,
        picture = avatar?.trim()?.takeIf { it.isNotEmpty() },
    )

    fun toJson(): JSONObject = JSONObject()
        .put("userId", userId)
        .put("nickname", nickname)
        .put("gameId", gameId)
        .apply {
            if (avatar != null) put("avatar", avatar)
        }

    companion object {
        fun fromJson(json: JSONObject): Playmate? {
            val userId = json.readString("userId") ?: return null
            val nickname = json.readString("nickname") ?: return null
            val gameId = json.readString("gameId") ?: return null
            if (!UserLink.valid(userId) || nickname.length > 128 || !NativeGame.validIdentifier(gameId)) {
                return null
            }
            return Playmate(
                userId = userId,
                nickname = nickname,
                gameId = gameId,
                avatar = json.readString("avatar"),
            )
        }

        fun listFromJsonArray(arr: JSONArray): List<Playmate> =
            (0 until arr.length()).mapNotNull { i -> arr.optJSONObject(i)?.let(::fromJson) }
    }
}

internal enum class RoomInviteError(val defaultMessage: String) {
    UNAUTHORIZED("请确认当前账号后重试。"),
    IDENTITY_CHANGED("账号状态已变更，请重新操作。"),
    UNAVAILABLE("暂时无法处理游戏邀请，请稍后重试。"),
    ROOM_UNAVAILABLE("这个房间已不可邀请，请返回房间后重试。"),
    INVITE_UNAVAILABLE("这条邀请已无法回复。"),
    NOT_MUTUAL("互相关注后才能发送邀请或回复。"),
    RECIPIENT_UNAVAILABLE("对方暂时无法接收邀请或回复。");

    val isUnauthorized: Boolean get() = this == UNAUTHORIZED
}

internal class RoomInviteException(
    val error: RoomInviteError,
    cause: Throwable? = null,
) : Exception(error.defaultMessage, cause)
