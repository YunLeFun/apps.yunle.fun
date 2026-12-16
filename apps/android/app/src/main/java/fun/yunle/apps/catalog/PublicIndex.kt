package `fun`.yunle.apps.catalog

import `fun`.yunle.apps.CatalogApp
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** A search index, never an authorization or a launch manifest. */
internal class PublicIndex(private val file: File) {
    fun save(apps: List<CatalogApp>) {
        val items = JSONArray()
        apps.filter { it.isPublic && it.audience == "public" && !it.isUnavailable &&
            it.accessOwnerId == null && it.accessWorkshopId == null && it.personalMarketOwnerLogin == null
        }.take(1000).forEach {
            items.put(JSONObject().put("id", it.id).put("key", it.key).put("name", it.name)
                .put("author", it.author).put("login", it.ownerLogin).put("category", it.category))
        }
        val temp = File(file.parentFile, file.name + ".tmp")
        try {
            temp.writeText(items.toString())
            check(temp.renameTo(file))
        } finally {
            temp.delete()
        }
    }

    fun load(): List<CatalogApp> = runCatching {
        if (file.length() !in 1L..2_097_152L) return emptyList()
        val items = JSONArray(file.readText())
        List(minOf(items.length(), 1000)) { index ->
            val app = items.getJSONObject(index)
            CatalogApp(
                id = app.getString("id"), key = app.getString("key"), name = app.getString("name"),
                author = app.getString("author"), ownerLogin = app.optString("login").ifBlank { null },
                category = app.optString("category"), description = "", emoji = "☁️", launchUrl = null,
                logo = null, themeColor = null, trustedHosts = emptyList(), immersive = false, isUnavailable = true,
            )
        }.filter { CatalogApp.validKey(it.key) && CatalogApp.validKey(it.id) }
    }.getOrDefault(emptyList())
}
