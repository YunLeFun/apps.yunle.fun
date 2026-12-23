package `fun`.yunle.apps

import `fun`.yunle.apps.games.NativeGame
import `fun`.yunle.apps.games.NativeGameRoomIntent
import `fun`.yunle.apps.social.UserLink
import `fun`.yunle.apps.support.SupportLink
import java.net.URI
import java.util.Locale

internal object WorkshopLink {
    private val CODE_RE = Regex("^[2-9A-HJKMNP-Z]{6}$")

    fun normalize(input: String): String? {
        val value = input.trim().uppercase(Locale.ROOT)
        return value.takeIf(CODE_RE::matches)
    }

    fun parse(input: String): String? {
        val value = input.trim()
        normalize(value)?.let { return it }
        val uri = runCatching { URI(value) }.getOrNull() ?: return null
        if (uri.scheme?.lowercase(Locale.ROOT) != "https" ||
            uri.host?.lowercase(Locale.ROOT) != "apps.yunle.fun" ||
            uri.port !in listOf(-1, 443) ||
            uri.rawUserInfo != null ||
            uri.rawQuery != null ||
            uri.rawFragment != null
        ) {
            return null
        }
        val segments = (uri.rawPath ?: "").trimEnd('/').split('/')
        if (segments.size != 3 || segments[0].isNotEmpty() || segments[1] != "w") return null
        return normalize(segments[2])
    }
}

internal sealed class NativeDestination {
    data class Application(val key: String) : NativeDestination()
    data class Workshop(val id: String) : NativeDestination()
    data class Developer(val login: String) : NativeDestination()
    data class Support(val link: SupportLink) : NativeDestination()
    data class UserProfile(val id: String) : NativeDestination()
    data class GameRoom(val intent: NativeGameRoomIntent) : NativeDestination()
    data class Game(val gameId: String, val modeId: String?) : NativeDestination()
}

internal object NativeDeepLinkRouter {
    private val APP_KEY_RE = Regex("^[A-Za-z0-9_-]+$")
    private val DEVELOPER_RE = Regex("^[A-Za-z0-9](?:[A-Za-z0-9-]{0,62}[A-Za-z0-9])?$")

    fun parse(rawUrl: String?): NativeDestination? {
        val value = rawUrl?.trim()?.takeIf(String::isNotEmpty) ?: return null
        SupportLink.parse(value)?.let { return NativeDestination.Support(it) }
        UserLink.parseProfileUrl(value)?.let { return NativeDestination.UserProfile(it) }
        NativeGameRoomIntent.parseUrl(value)?.let { return NativeDestination.GameRoom(it) }
        val uri = runCatching { URI(value) }.getOrNull() ?: return null
        if (uri.rawUserInfo != null || uri.rawQuery != null || uri.rawFragment != null) return null

        val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
        val host = uri.host?.lowercase(Locale.ROOT) ?: return null
        val rawPath = uri.rawPath.orEmpty()

        if (scheme == "https" && host == "play.yunle.fun" && uri.port in listOf(-1, 443)) {
            val segments = rawPath.removeSuffix("/").split('/')
            return if (segments.size in 3..4 && segments[0].isEmpty() && segments[1] == "games" &&
                segments.drop(2).all(NativeGame::validIdentifier)
            ) {
                NativeDestination.Game(gameId = segments[2], modeId = segments.getOrNull(3))
            } else {
                null
            }
        }

        val normalizedPath = when {
            scheme == "https" && host == "apps.yunle.fun" && uri.port in listOf(-1, 443) -> rawPath
            scheme == "yunlefun" && uri.port == -1 && host in setOf("app", "w", "workshop", "developer") -> {
                val typeSegment = if (host == "workshop") "w" else host
                "/$typeSegment$rawPath"
            }
            else -> return null
        }

        val trimmedPath = normalizedPath.removeSuffix("/")
        val segments = trimmedPath.split('/')
        if (segments.size != 3 || segments[0].isNotEmpty()) return null
        val kind = segments[1]
        val key = segments[2]

        return when (kind) {
            "app" -> key.takeIf { it.toByteArray(Charsets.UTF_8).size <= 256 && APP_KEY_RE.matches(it) }
                ?.let(NativeDestination::Application)
            "w" -> WorkshopLink.normalize(key)?.let(NativeDestination::Workshop)
            "developer" -> key.takeIf { it.length in 1..64 && DEVELOPER_RE.matches(it) }
                ?.let(NativeDestination::Developer)
            else -> null
        }
    }
}
