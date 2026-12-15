package `fun`.yunle.apps.webruntime

import `fun`.yunle.apps.CatalogApp
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class WebProfileRepositoryTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private val cookApp = CatalogApp(
        id = "app_cook",
        key = "cook",
        name = "今天来做菜",
        description = "",
        author = "云乐坊",
        ownerLogin = "yunle",
        category = "生活",
        emoji = "🍳",
        launchUrl = "https://cook.yunle.fun/",
        logo = null,
        themeColor = null,
        trustedHosts = emptyList(),
        immersive = false,
    )

    @Test
    fun `isolates profiles across guest, accounts, and runtime scopes`() {
        val repo = WebProfileRepository(File(tempFolder.root, "ownership-v1.json"))

        val guestCook = repo.select(WebProfileRepository.Principal.Guest, cookApp)
        val aliceCook = repo.select(WebProfileRepository.Principal.Account("alice"), cookApp)
        val aliceCookWorkshop = repo.select(
            WebProfileRepository.Principal.Account("alice"),
            cookApp,
            runtimeScope = "workshop:w1",
        )

        assertNotEquals(guestCook.profileName, aliceCook.profileName)
        assertNotEquals(aliceCook.profileName, aliceCookWorkshop.profileName)
        assertEquals(guestCook.profileName, repo.select(WebProfileRepository.Principal.Guest, cookApp).profileName)
    }

    @Test
    fun `guest continuation adopts into empty account or retains when existing store exists`() {
        val repo = WebProfileRepository(File(tempFolder.root, "ownership-v1.json"))

        val guest1 = repo.select(WebProfileRepository.Principal.Guest, cookApp)
        val adopted = repo.bindGuestContinuation(guest1, accountID = "alice")
        assertTrue(adopted is WebProfileRepository.ContinuationDisposition.Adopted)
        assertEquals(
            guest1.identifier,
            repo.select(WebProfileRepository.Principal.Account("alice"), cookApp).identifier,
        )

        // Subsequent guest receives a brand-new profile
        val guest2 = repo.select(WebProfileRepository.Principal.Guest, cookApp)
        assertNotEquals(guest1.identifier, guest2.identifier)

        // Binding guest2 into Alice retains guest2 separately without overwriting Alice's active store
        val retained = repo.bindGuestContinuation(guest2, accountID = "alice")
        assertTrue(retained is WebProfileRepository.ContinuationDisposition.Retained)
        assertEquals(listOf(guest2.identifier), repo.retained(WebProfileRepository.Principal.Account("alice"), cookApp).map { it.identifier })

        // Retiring Alice moves active store to retained so re-login gets a clean store unless recovered
        repo.retire("alice")
        assertNull(repo.snapshot(WebProfileRepository.Principal.Account("alice"), cookApp).active)
        assertEquals(2, repo.retained(WebProfileRepository.Principal.Account("alice"), cookApp).size)
    }

}
