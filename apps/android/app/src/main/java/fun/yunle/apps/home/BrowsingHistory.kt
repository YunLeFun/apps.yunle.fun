package `fun`.yunle.apps.home

import `fun`.yunle.apps.CatalogApp
import org.json.JSONArray
import org.json.JSONObject
import java.util.Base64

/** Device-only detail visits. Never serialize launch URLs, credentials or app metadata. */
internal data class BrowsingHistory(val paused: Boolean = false, val ids: List<String> = emptyList()) {
    fun visit(app: CatalogApp): BrowsingHistory {
        if (!app.isPublic || app.isUnavailable || app.accessOwnerId != null || app.accessWorkshopId != null ||
            app.personalMarketOwnerLogin != null || app.audience != "public") return this
        return visit(app.id)
    }

    fun visit(id: String) = if (paused || id.isBlank()) this else copy(ids = (listOf(id) + (ids - id)).take(100))
    fun remove(id: String) = copy(ids = ids - id)
    fun clear() = copy(ids = emptyList())
    fun encode(): String = JSONObject().put("paused", paused).put("ids", JSONArray(ids)).toString()

    companion object {
        fun key(owner: String?) = owner?.let {
            "user." + Base64.getUrlEncoder().withoutPadding().encodeToString(it.toByteArray())
        } ?: "guest"

        fun decode(value: String?): BrowsingHistory = runCatching {
            val json = JSONObject(value ?: "{}")
            val ids = json.optJSONArray("ids") ?: JSONArray()
            BrowsingHistory(json.optBoolean("paused"), List(minOf(ids.length(), 100)) { ids.getString(it) }.distinct())
        }.getOrElse { BrowsingHistory(paused = true) }
    }
}
