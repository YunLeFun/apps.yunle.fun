package `fun`.yunle.apps

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.os.Build
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import androidx.activity.ComponentActivity
import androidx.activity.compose.LocalActivityResultRegistryOwner
import androidx.activity.compose.setContent
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.ActivityResultRegistryOwner
import androidx.activity.result.contract.ActivityResultContract
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.core.app.ActivityOptionsCompat
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import `fun`.yunle.apps.account.AccountOverview
import `fun`.yunle.apps.account.AccountStore
import `fun`.yunle.apps.account.AccountUser
import `fun`.yunle.apps.ui.account.AccountAvatar
import `fun`.yunle.apps.ui.account.MeScreen
import `fun`.yunle.apps.ui.account.prepareAvatar
import `fun`.yunle.apps.ui.theme.YunleTheme
import java.io.File
import kotlinx.coroutines.CompletableDeferred
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class AccountAvatarTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val alice = AccountUser("alice", "云朵", "cloud")
    private val bob = AccountUser("bob", "小雨", "rain")

    @Test
    fun changingIdentityOrUrlClearsOldImageWhilePendingAndOnFailure() {
        val displayed = mutableStateOf(alice.copy(picture = "original"))
        val pending = CompletableDeferred<Bitmap?>()
        val original = Bitmap.createBitmap(48, 48, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.BLUE) }
        ActivityScenario.launch(ComponentActivity::class.java).use { scenario ->
            scenario.onActivity {
                it.setContent {
                    YunleTheme {
                        AccountAvatar(displayed.value, 56.dp) { url ->
                            if (url == "original") original else pending.await()
                        }
                    }
                }
            }
            await("云朵 头像")
            scenario.onActivity { displayed.value = bob.copy(picture = "slow") }
            await("小")
            scenario.onActivity { displayed.value = alice.copy(picture = "original") }
            await("云朵 头像")
            pending.complete(null)
            scenario.onActivity { displayed.value = alice.copy(picture = "missing") }
            await("云")
        }
    }

    @Test
    fun pickedPhotoCanBePreviewedAndUndoneBeforeSaving() {
        val file = File.createTempFile("avatar", ".png", File(context.cacheDir, "ShareExports").apply { mkdirs() })
        try {
            val source = Bitmap.createBitmap(2048, 1024, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(source)
            canvas.drawColor(Color.rgb(66, 128, 215))
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
            canvas.drawCircle(1024f, 400f, 164f, paint)
            canvas.drawCircle(1024f, 910f, 292f, paint)
            file.outputStream().use { source.compress(Bitmap.CompressFormat.PNG, 100, it) }
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
            val picked = prepareAvatar(context.contentResolver, uri)
            assertEquals(512, picked.preview.width)
            assertEquals(512, picked.preview.height)
            assertTrue(picked.jpeg.size in 1..2 * 1024 * 1024)
            val picker = object : ActivityResultRegistryOwner {
                override val activityResultRegistry = object : ActivityResultRegistry() {
                    override fun <I, O> onLaunch(
                        requestCode: Int, contract: ActivityResultContract<I, O>, input: I, options: ActivityOptionsCompat?,
                    ) {
                        dispatchResult(requestCode, Activity.RESULT_OK, Intent().setData(uri))
                    }
                }
            }
            val accounts = AccountStore()
            ActivityScenario.launch(ComponentActivity::class.java).use { scenario ->
                scenario.onActivity { activity ->
                    activity.setContent {
                        CompositionLocalProvider(LocalActivityResultRegistryOwner provides picker) {
                            YunleTheme {
                                MeScreen(
                                    overview = AccountOverview(users = listOf(alice), activeID = alice.id),
                                    isRestoring = false, notice = null, homeAppCount = 0, hasRecentApps = false,
                                    appearance = AppAppearance.SYSTEM, showRecent = false, dockVisible = true,
                                    screenshotFeedbackEnabled = false, appVersionName = "0.1.0", accounts = accounts,
                                    onAppearanceChange = {}, onShowRecentChange = {}, onDockVisibleChange = {},
                                    onScreenshotFeedbackChange = {}, onClearRecent = {}, onWithdrawPrivacyConsent = { false },
                                    blockedUserCount = 0, onClearCommunityBlocks = {}, onOpenUrl = {},
                                )
                            }
                        }
                    }
                }
                click("编辑资料")
                click("选择新头像")
                await("新头像预览")
                if (InstrumentationRegistry.getArguments().getString("avatarScreenshot") == "1") {
                    instrumentation.waitForIdleSync()
                    File(context.cacheDir, "avatar-preview.png").outputStream().use {
                        instrumentation.uiAutomation.takeScreenshot().compress(Bitmap.CompressFormat.PNG, 100, it)
                    }
                }
                click("取消更换")
                await("选择新头像")
                await("云")
            }
        } finally {
            file.delete()
        }
    }

    private fun click(label: String) {
        val node = generateSequence(await(label)) { it.parent }.first { it.isClickable }
        assertTrue(node.performAction(AccessibilityNodeInfo.ACTION_CLICK))
    }

    private fun await(label: String): AccessibilityNodeInfo {
        fun find(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (node.text?.toString() == label || node.contentDescription?.toString() == label) return node
            for (i in 0 until node.childCount) {
                node.getChild(i)?.let { find(it) }?.let { return it }
            }
            return null
        }
        val ui = instrumentation.uiAutomation
        val end = SystemClock.elapsedRealtime() + 20_000L
        while (SystemClock.elapsedRealtime() < end) {
            if (Build.VERSION.SDK_INT >= 34) ui.clearCache()
            ui.rootInActiveWindow?.let(::find)?.let { return it }
            SystemClock.sleep(100)
        }
        error("Missing avatar UI: $label")
    }
}
