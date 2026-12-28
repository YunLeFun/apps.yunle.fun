package `fun`.yunle.apps

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CatalogTest {
    @Test
    fun detailHistoryRejectsPrivateAndScopedVisits() {
        val app = requireNotNull(CatalogApp.read(record()))
        val history = `fun`.yunle.apps.home.BrowsingHistory()
        assertEquals(listOf(app.id), history.visit(app).ids)
        assertEquals(history, history.visit(app.copy(isPublic = false)))
        assertEquals(history, history.visit(app.copy(accessWorkshopId = "private")))
        assertEquals(history, history.visit(app.copy(personalMarketOwnerLogin = "another")))
        assertEquals(history, history.visit(app.copy(isUnavailable = true)))
    }

    @Test
    fun offlineIndexExcludesScopedAppsAndLaunchData() {
        val file = java.io.File.createTempFile("index", "json")
        try {
            val index = `fun`.yunle.apps.catalog.PublicIndex(file)
            val app = requireNotNull(CatalogApp.read(record()))
            index.save(listOf(app, app.copy(id = "private", accessOwnerId = "me"), app.copy(id = "gone", isUnavailable = true)))
            assertEquals(listOf(app.id), index.load().map { it.id })
            assertNull(index.load().single().launchUrl)
            assertTrue(!file.readText().contains("https://"))
            file.writeText("corrupt")
            assertTrue(index.load().isEmpty())
        } finally {
            file.delete()
        }
    }

    private fun record() = JSONObject("""
        {"_id":"app_1","marketShortName":"cook","slug":"local-slug","name":"今天来做菜",
        "isPublic":true,"status":"approved","publicationStatus":"published","audience":"public",
        "accessMode":"public","websiteUrl":"https://cook.yunle.fun/home"}
    """.trimIndent())

    @Test
    fun approvedPublicApplicationCanOpenWithItsStableIdentity() {
        val app = requireNotNull(CatalogApp.read(record()))
        assertTrue(app.matches(" 做菜 "))
        assertEquals("cook", app.key)
        assertEquals("app_1", app.launchOptions()?.getJSONObject("app")?.getString("id"))
    }

    @Test
    fun searchesTaglineAndBothCategoryNamesWithoutRewritingPublishedMetadata() {
        val app = requireNotNull(CatalogApp.read(record()
            .put("description", "详细介绍")
            .put("tagline", "  Quick Lunch  ")
            .put("category", "  插件  ")))
        assertTrue(app.matches(" quick LUNCH "))
        assertTrue(app.matches("详细介绍"))
        assertTrue(app.matches("插件"))
        assertTrue(app.matches("开发"))
        assertEquals("  插件  ", app.category)
        assertEquals("开发", app.browseCategory)
        assertTrue(!requireNotNull(CatalogApp.read(record().put("tagline", JSONObject.NULL))).matches("null"))
    }

    @Test
    fun legacyCategoriesRespectPublisherLabelsAndMarketNameBeforeSlugAndId() {
        fun category(json: JSONObject) = requireNotNull(CatalogApp.read(json)).browseCategory
        val cook = record().put("category", "应用")
        assertEquals("生活方式", category(cook))
        assertEquals("开发", category(cook.put("category", "开发")))
        val painter = record().put("category", "工具").put("slug", "pixi-painter")
        assertEquals("效率工具", category(painter))
        painter.remove("marketShortName")
        assertEquals("创意设计", category(painter))
        painter.remove("slug")
        assertEquals("游戏", category(painter.put("_id", "fc").put("category", "整活")))
        assertEquals("趣味娱乐", category(painter.put("_id", "another")))
        for (raw in listOf("全部", "应用", "", JSONObject.NULL)) {
            assertEquals("其他", category(painter.put("category", raw)))
        }
    }

    @Test
    fun onlyGuestLaunchesAreTrialsEvenWhenAuthorizedUrlsAreAvailable() {
        val guest = requireNotNull(CatalogApp.read(record()))
        assertTrue(guest.canTryAsGuest)
        assertTrue(!guest.copy(accessWorkshopId = "2345AB").canTryAsGuest)
        val authorized = requireNotNull(CatalogApp.readScoped(
            record().put("requiresMembership", true), allowAuthorizedLaunch = true,
        ))
        assertTrue(authorized.launchUrl != null)
        assertTrue(!authorized.canTryAsGuest)
    }

    @Test
    fun privateAndUnpublishedRecordsNeverEnterTheCatalog() {
        assertNull(CatalogApp.read(record().put("audience", "workshop")))
        assertNull(CatalogApp.read(record().put("publicationStatus", "draft")))
    }

    @Test
    fun protectedOrInvalidLaunchTargetsCanOnlyOpenDetails() {
        val restricted = listOf(
            record().put("accessMode", "invite_only"),
            record().put("coinCost", 1),
            record().put("requiresMembership", true),
            record().put("isUnavailable", true),
            record().put("websiteUrl", "https://user:password@cook.yunle.fun"),
            record().put("websiteUrl", "http://cook.yunle.fun"),
            record().apply { remove("accessMode") },
        )
        for (item in restricted) assertNull(requireNotNull(CatalogApp.read(item)).launchOptions())
    }

    @Test
    fun canonicalAppDomainsNormalizeMigratedUrls() {
        val migrated = record()
            .put("_id", "gmm_id")
            .put("marketShortName", "give-me-money")
            .put("websiteUrl", "https://gmm.yunyoujun.cn")
        val app = requireNotNull(CatalogApp.read(migrated))
        assertEquals("https://gmm.yunle.fun/", app.launchUrl)
        assertEquals("https://gmm.yunle.fun/", app.launchOptions()?.getString("url"))

        val restrictedMigrated = migrated.put("requiresMembership", true)
        assertNull(requireNotNull(CatalogApp.read(restrictedMigrated)).launchUrl)
    }

    @Test
    fun parsesStoreMetadataRatingOfficialAndTags() {
        val enriched = record()
            .put("rating", 4.8)
            .put("isOfficial", true)
            .put("releaseStage", "stable")
            .put("tags", org.json.JSONArray(listOf("菜谱", "家常")))
        val app = requireNotNull(CatalogApp.read(enriched))
        assertEquals(4.8, app.rating ?: 0.0, 0.001)
        assertTrue(app.isOfficial)
        assertEquals("stable", app.releaseStage)
        assertEquals(listOf("菜谱", "家常"), app.tags)
        assertTrue(app.matches("家常"))
    }
}
