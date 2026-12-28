package `fun`.yunle.apps.account

import java.io.IOException
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

data class AccountUser(
    val id: String,
    val name: String? = null,
    val username: String? = null,
    val email: String? = null,
    val phoneNumber: String? = null,
    val picture: String? = null,
    val description: String? = null,
    val status: String? = null,
    val isAnonymous: Boolean? = null,
) {
    val displayName: String
        get() = name?.takeIf { it.isNotBlank() }
            ?: username?.takeIf { it.isNotBlank() }
            ?: "云乐坊用户"

    val detail: String
        get() {
            username?.takeIf { it.isNotBlank() }?.let { return "@$it" }
            phoneNumber?.takeIf { it.isNotBlank() }?.let { phone ->
                val digits = phone.filter { it.isDigit() }
                return if (digits.length >= 7) {
                    "${digits.take(3)}••••${digits.takeLast(4)}"
                } else {
                    "手机号账号"
                }
            }
            email?.takeIf { it.isNotBlank() }?.let { rawEmail ->
                val at = rawEmail.indexOf('@')
                if (at > 0) {
                    return "${rawEmail.take(1)}•••${rawEmail.substring(at)}"
                }
            }
            return "云乐坊账号"
        }

    val isUsable: Boolean
        get() = id.isNotEmpty() && isAnonymous != true && status != "BLOCKED"

    fun toJson(): JSONObject = JSONObject().apply {
        put("sub", id)
        name?.let { put("name", it) }
        username?.let { put("username", it) }
        email?.let { put("email", it) }
        phoneNumber?.let { put("phone_number", it) }
        picture?.let { put("picture", it) }
        description?.let { put("user_desc", it) }
        status?.let { put("status", it) }
        isAnonymous?.let { put("is_anonymous", it) }
    }

    companion object {
        fun fromJson(json: JSONObject): AccountUser {
            fun nonEmpty(key: String): String? =
                if (!json.has(key) || json.isNull(key)) null
                else json.optString(key).trim().takeIf { it.isNotEmpty() && !it.equals("null", ignoreCase = true) }

            val id = json.optString("sub").trim()
            if (id.isEmpty()) throw AccountException(AccountError.INVALID_RESPONSE)
            return AccountUser(
                id = id,
                name = nonEmpty("name") ?: nonEmpty("nickname"),
                username = nonEmpty("username") ?: nonEmpty("preferred_username"),
                email = nonEmpty("email"),
                phoneNumber = nonEmpty("phone_number"),
                picture = resolvePicture(json),
                description = nonEmpty("user_desc") ?: nonEmpty("description"),
                status = nonEmpty("status"),
                isAnonymous = if (json.has("is_anonymous") && !json.isNull("is_anonymous")) {
                    json.optBoolean("is_anonymous")
                } else {
                    null
                },
            )
        }

        private fun resolvePicture(json: JSONObject): String? {
            fun JSONObject.nonEmptyString(key: String): String? =
                if (!has(key) || isNull(key)) null
                else optString(key).trim().takeIf { it.isNotEmpty() && !it.equals("null", ignoreCase = true) }

            val metadata = json.optJSONObject("user_metadata")
            return json.nonEmptyString("picture")
                ?: metadata?.nonEmptyString("avatarUrl")
                ?: metadata?.nonEmptyString("picture")
                ?: json.nonEmptyString("avatarUrl")
                ?: json.nonEmptyString("avatar")
        }
    }
}

/** The public profile can update display fields only, never the authenticated identity. */
data class AccountProfile(
    val userId: String,
    val nickname: String?,
    val login: String? = null,
    val avatar: String? = null,
    val description: String? = null,
) {
    fun applyingTo(user: AccountUser): AccountUser {
        if (userId != user.id) throw AccountException(AccountError.INVALID_RESPONSE)
        return user.copy(
            name = nickname ?: user.name,
            username = login ?: user.username,
            picture = avatar ?: user.picture,
            description = description ?: user.description,
        )
    }
}

data class AuthTokenResponse(
    val accessToken: String,
    val refreshToken: String,
    val expiresIn: Int,
    val subject: String,
) {
    fun credential(nowMillis: Long): AccountCredential {
        if (accessToken.isEmpty() || refreshToken.isEmpty() || subject.isEmpty() || expiresIn <= 0) {
            throw AccountException(AccountError.INVALID_RESPONSE)
        }
        return AccountCredential(
            accessToken = accessToken,
            refreshToken = refreshToken,
            expiresAtMillis = nowMillis + expiresIn * 1000L,
        )
    }

    companion object {
        fun fromJson(json: JSONObject): AuthTokenResponse = AuthTokenResponse(
            accessToken = json.optString("access_token"),
            refreshToken = json.optString("refresh_token"),
            expiresIn = json.optInt("expires_in", 0),
            subject = json.optString("sub"),
        )
    }
}

data class AccountCredential(
    val accessToken: String,
    val refreshToken: String,
    val expiresAtMillis: Long,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("accessToken", accessToken)
        .put("refreshToken", refreshToken)
        .put("expiresAtMillis", expiresAtMillis)

    companion object {
        fun fromJson(json: JSONObject): AccountCredential = AccountCredential(
            accessToken = json.optString("accessToken"),
            refreshToken = json.optString("refreshToken"),
            expiresAtMillis = json.optLong("expiresAtMillis", 0L),
        )
    }
}

data class SavedAccount(
    val user: AccountUser,
    val credential: AccountCredential,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("user", user.toJson())
        .put("credential", credential.toJson())

    companion object {
        fun fromJson(json: JSONObject): SavedAccount = SavedAccount(
            user = AccountUser.fromJson(json.getJSONObject("user")),
            credential = AccountCredential.fromJson(json.getJSONObject("credential")),
        )
    }
}

data class AccountVaultState(
    val version: Int = 1,
    val deviceID: String = UUID.randomUUID().toString(),
    val accounts: List<SavedAccount> = emptyList(),
    val activeID: String? = null,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("version", version)
        put("deviceID", deviceID)
        put("accounts", JSONArray().apply { accounts.forEach { put(it.toJson()) } })
        activeID?.let { put("activeID", it) }
    }

    companion object {
        fun fromJson(json: JSONObject): AccountVaultState {
            val version = json.optInt("version", 1)
            if (version != 1) throw AccountException(AccountError.UNSUPPORTED_VAULT)
            val deviceID = json.optString("deviceID").takeIf { it.isNotBlank() } ?: UUID.randomUUID().toString()
            val array = json.optJSONArray("accounts") ?: JSONArray()
            val accounts = buildList {
                for (i in 0 until array.length()) {
                    add(SavedAccount.fromJson(array.getJSONObject(i)))
                }
            }
            val activeID = json.optString("activeID").takeIf { it.isNotBlank() && !json.isNull("activeID") }
            return AccountVaultState(
                version = version,
                deviceID = deviceID,
                accounts = accounts,
                activeID = activeID,
            )
        }
    }
}

data class AccountOverview(
    val revision: Int = 0,
    val users: List<AccountUser> = emptyList(),
    val activeID: String? = null,
) {
    val activeUser: AccountUser?
        get() = users.firstOrNull { it.id == activeID }
}

data class AuthorizedAccount(
    val userID: String,
    val accessToken: String,
)

data class OidcSignInRequest(
    val code: String,
    val codeVerifier: String,
    val redirectUri: String,
)

enum class AccountError(val message: String) {
    INVALID_RESPONSE("账号服务暂时无法使用，请稍后重试。"),
    SESSION_CHANGED("账号已发生变化，请重新操作。"),
    SIGNED_OUT("请先登录云乐坊账号。"),
    EXPIRED_SESSION("登录已过期，请重新登录。"),
    BLOCKED_ACCOUNT("当前账号暂时无法登录，请联系支持。"),
    RATE_LIMITED("操作有些频繁，请稍后再试。"),
    UNAVAILABLE("暂时无法连接账号服务，请稍后重试。"),
    CANCELLED("已取消登录。"),
    STORAGE("无法安全保存账号，请解锁设备后重试。"),
    UNSUPPORTED_VAULT("本机账号数据暂时无法读取，原有数据已保留。");

    companion object {
        fun messageFor(throwable: Throwable): String = when (throwable) {
            is AccountException -> throwable.error.message
            is IOException -> "网络暂时无法连接，请检查网络后重试。"
            else -> "操作未能完成，请稍后重试。"
        }
    }
}

class AccountException(val error: AccountError, cause: Throwable? = null) : Exception(error.message, cause)

data class AccountRequestBoundary(
    val uid: String?,
    val generation: UUID,
)

data class AccountSignInCommit(
    val attemptID: UUID,
    val userID: String,
    val selectionGeneration: Int,
)

data class AccountSignInContinuation(
    val requestID: UUID,
    val origin: AccountRequestBoundary,
)

data class AccountSignInSuccess(
    val requestID: UUID,
    val attemptID: UUID,
    val origin: AccountRequestBoundary,
    val target: AccountRequestBoundary,
)
