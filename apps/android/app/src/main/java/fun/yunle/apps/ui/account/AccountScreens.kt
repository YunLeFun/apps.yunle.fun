package `fun`.yunle.apps.ui.account

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.Settings
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLocale
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import `fun`.yunle.apps.AndroidPrivacyConsent
import `fun`.yunle.apps.AppAppearance
import `fun`.yunle.apps.BoundedHttpsImageLoader
import `fun`.yunle.apps.account.AccountError
import `fun`.yunle.apps.account.AccountException
import `fun`.yunle.apps.account.AccountOverview
import `fun`.yunle.apps.account.AccountStore
import `fun`.yunle.apps.account.AccountUser
import `fun`.yunle.apps.account.YunleAuthService
import `fun`.yunle.apps.account.YunleOidcAuthBroker
import `fun`.yunle.apps.home.HomeLibrarySnapshot
import `fun`.yunle.apps.home.HomeSyncPhase
import `fun`.yunle.apps.home.HomeSyncResolution
import java.text.SimpleDateFormat
import java.util.Date
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun MeScreen(
    onOpenHistory: () -> Unit = {},
    overview: AccountOverview,
    isRestoring: Boolean,
    notice: String?,
    homeAppCount: Int,
    hasRecentApps: Boolean,
    homeSnapshot: HomeLibrarySnapshot = HomeLibrarySnapshot(),
    homeSyncPhase: HomeSyncPhase = HomeSyncPhase.Idle,
    initialShowSettings: Boolean = false,
    onInitialSettingsConsumed: () -> Unit = {},
    appearance: AppAppearance,
    showRecent: Boolean,
    dockVisible: Boolean,
    screenshotFeedbackEnabled: Boolean,
    appVersionName: String,
    accounts: AccountStore,
    onAppearanceChange: (AppAppearance) -> Unit,
    onShowRecentChange: (Boolean) -> Unit,
    onDockVisibleChange: (Boolean) -> Unit,
    onScreenshotFeedbackChange: (Boolean) -> Unit,
    onSyncNow: () -> Unit = {},
    onSyncEnabledChange: (Boolean) -> Unit = {},
    onAutoSyncEnabledChange: (Boolean) -> Unit = {},
    onResolveSyncConflict: (HomeSyncResolution) -> Unit = {},
    onOpenHomeBackups: () -> Unit = {},
    onOpenLegacyMigration: () -> Unit = {},
    onOpenMyWorkshops: () -> Unit = {},
    onOpenWorkshopLookup: () -> Unit = {},
    onOpenWallet: () -> Unit = {},
    onOpenMyApplications: () -> Unit = {},
    onOpenAssistant: () -> Unit = {},
    onOpenFriends: () -> Unit = {},
    gameBackConfirmEnabled: Boolean = true,
    onGameBackConfirmChange: (Boolean) -> Unit = {},
    onOpenAppCache: () -> Unit = {},
    onOpenSupportCenter: () -> Unit = {},
    onOpenHelpAndDiagnostics: () -> Unit = {},
    onClearRecent: () -> Unit,
    onWithdrawPrivacyConsent: () -> Boolean,
    blockedUserCount: Int,
    onClearCommunityBlocks: () -> Unit,
    onOpenUrl: (String) -> Unit,
) {
    val scope = rememberCoroutineScope()
    var showLoginSheet by rememberSaveable { mutableStateOf(false) }
    var showAccountManagement by rememberSaveable { mutableStateOf(false) }
    var showSecurity by rememberSaveable(overview.activeID) { mutableStateOf(false) }
    var showProfileEdit by rememberSaveable(overview.activeID) { mutableStateOf(false) }
    var showSettings by rememberSaveable { mutableStateOf(false) }
    var showAbout by rememberSaveable { mutableStateOf(false) }
    var showPrivacySettings by rememberSaveable { mutableStateOf(false) }

    LaunchedEffect(initialShowSettings) {
        if (initialShowSettings) {
            showSettings = true
            onInitialSettingsConsumed()
        }
    }

    val activeUser = overview.activeUser

    Scaffold(
        contentWindowInsets = WindowInsets.safeDrawing,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "我",
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.semantics { heading() },
                    )
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.surface,
                    titleContentColor = MaterialTheme.colorScheme.onSurface,
                ),
            )
        },
        containerColor = MaterialTheme.colorScheme.surface,
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item(key = "identity_card") {
                Surface(
                    onClick = {
                        if (activeUser != null) {
                            showProfileEdit = true
                        } else {
                            showLoginSheet = true
                        }
                    },
                    shape = MaterialTheme.shapes.extraLarge,
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(18.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        if (activeUser != null) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(14.dp),
                            ) {
                                AccountAvatar(user = activeUser, size = 52.dp)
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = activeUser.displayName,
                                        style = MaterialTheme.typography.titleMedium,
                                        fontWeight = FontWeight.Bold,
                                        color = MaterialTheme.colorScheme.onSurface,
                                    )
                                    Text(
                                        text = activeUser.detail,
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                    if (!activeUser.description.isNullOrBlank()) {
                                        Text(
                                            text = activeUser.description,
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                }
                                TextButton(onClick = { showProfileEdit = true }) {
                                    Text("编辑资料")
                                }
                            }
                        } else {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(14.dp),
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(52.dp)
                                        .clip(CircleShape)
                                        .background(MaterialTheme.colorScheme.secondaryContainer),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        text = "云",
                                        style = MaterialTheme.typography.titleLarge,
                                        fontWeight = FontWeight.Bold,
                                        color = MaterialTheme.colorScheme.onSecondaryContainer,
                                    )
                                }
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = "登录云乐坊",
                                        style = MaterialTheme.typography.titleMedium,
                                        fontWeight = FontWeight.Bold,
                                        color = MaterialTheme.colorScheme.onSurface,
                                    )
                                    Text(
                                        text = "继续你的应用生活",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                                Button(onClick = { showLoginSheet = true }) {
                                    Text("登录")
                                }
                            }
                        }

                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = "云居中的应用",
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Text(
                                text = homeAppCount.toString(),
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                        }
                    }
                }
            }

            if (isRestoring) {
                item(key = "restoring_row") {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 8.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                        Text(
                            text = "正在检查登录状态…",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }

            if (!notice.isNullOrBlank()) {
                item(key = "notice_card") {
                    Surface(
                        shape = MaterialTheme.shapes.medium,
                        color = MaterialTheme.colorScheme.surfaceContainerHigh,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(
                                text = notice,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.weight(1f),
                            )
                            TextButton(onClick = { scope.launch { accounts.restore() } }) {
                                Text("重试")
                            }
                        }
                    }
                }
            }

            item(key = "section_primary") {
                MeSectionCard {
                    MeMenuRow(
                        title = "账号管理",
                        subtitle = if (overview.users.isEmpty()) "添加或切换本机保存的云乐坊账号" else "已保存 ${overview.users.size} 个账号",
                        onClick = { showAccountManagement = true },
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    MeMenuRow("浏览历史", "管理本机看过的应用详情", onClick = onOpenHistory)
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    if (activeUser != null) {
                        MeMenuRow("账号与安全", "手机号、邮箱、密码与通行密钥", onClick = { showSecurity = true })
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    }
                    MeMenuRow(
                        title = "设置",
                        subtitle = "外观模式（${appearance.label}）、云居常用栏与最近使用",
                        onClick = { showSettings = true },
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    MeMenuRow(
                        title = "隐私与权限",
                        subtitle = "隐私政策、系统权限与撤回同意",
                        onClick = { showPrivacySettings = true },
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    MeMenuRow(
                        title = "关于云乐坊",
                        subtitle = "版本 $appVersionName · 隐私政策与服务条款",
                        onClick = { showAbout = true },
                    )
                }
            }

            item(key = "section_services") {
                MeSectionCard {
                    MeMenuRow(
                        title = "好友与游戏邀请",
                        subtitle = "查看互关好友、最近同玩伙伴与房间邀请",
                        onClick = onOpenFriends,
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    MeMenuRow(
                        title = "钱包与云乐坊会员",
                        subtitle = "查看云币余额、收支明细与会员权益",
                        onClick = onOpenWallet,
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    MeMenuRow(
                        title = "AI 助手",
                        subtitle = "对话检索并发现适合你的云乐坊应用",
                        onClick = onOpenAssistant,
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    MeMenuRow(
                        title = "个人工坊",
                        subtitle = "创建与管理我的工坊、审批访客及已加入工坊",
                        onClick = onOpenMyWorkshops,
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    MeMenuRow(
                        title = "按编号打开工坊",
                        subtitle = "输入 6 位编号或工坊链接直达",
                        onClick = onOpenWorkshopLookup,
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    MeMenuRow(
                        title = "我的应用发布",
                        subtitle = "新建、编辑、投稿审核与管理云应用",
                        onClick = onOpenMyApplications,
                    )
                }
            }

            item(key = "section_support") {
                Text(
                    text = "支持",
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier
                        .padding(start = 4.dp, top = 4.dp)
                        .semantics { heading() },
                )
                Spacer(modifier = Modifier.height(6.dp))
                MeSectionCard {
                    MeMenuRow(
                        title = "帮助与诊断日志",
                        subtitle = "查看使用文档、截图反馈开关与上报脱敏日志",
                        onClick = onOpenHelpAndDiagnostics,
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    MeMenuRow(
                        title = "支持与反馈",
                        subtitle = "提交问题反馈、查看举报记录与需求墙",
                        onClick = onOpenSupportCenter,
                    )
                }
            }
        }
    }

    if (showLoginSheet) {
        LoginModalSheet(
            accounts = accounts,
            onDismiss = { showLoginSheet = false },
            onOpenUrl = onOpenUrl,
        )
    }

    if (showAccountManagement) {
        AccountManagementModalSheet(
            overview = overview,
            accounts = accounts,
            onAddAccount = {
                showAccountManagement = false
                showLoginSheet = true
            },
            onOpenDeletion = { onOpenUrl(AndroidPrivacyConsent.ACCOUNT_DELETION_URL) },
            onDismiss = { showAccountManagement = false },
        )
    }

    if (showSecurity && activeUser != null) {
        fun navigate(url: String?) {
            if (url != null && accounts.user?.id == activeUser.id) onOpenUrl(url)
        }
        AlertDialog(
            onDismissRequest = { showSecurity = false },
            title = { Text("账号与安全") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    Text("当前账号：${activeUser.displayName}。请在浏览器核对登录身份后再修改。")
                    TextButton({ navigate(YunleAuthService.contactCenter(activeUser.id, true)) }) { Text("管理手机号") }
                    TextButton({ navigate(YunleAuthService.contactCenter(activeUser.id, false)) }) { Text("管理邮箱") }
                    TextButton({ navigate("${YunleAuthService.AUTH_ORIGIN}/account/security") }) { Text("密码与通行密钥") }
                    TextButton({ navigate("https://www.yunle.fun/settings?tab=security") }) { Text("更多安全设置") }
                }
            },
            confirmButton = { TextButton({ showSecurity = false }) { Text("完成") } },
        )
    }
    if (showProfileEdit && activeUser != null) {
        ProfileEditDialog(
            user = activeUser,
            accounts = accounts,
            onDismiss = { showProfileEdit = false },
        )
    }

    if (showSettings) {
        SettingsModalSheet(
            signedIn = activeUser != null,
            appearance = appearance,
            showRecent = showRecent,
            dockVisible = dockVisible,
            screenshotFeedbackEnabled = screenshotFeedbackEnabled,
            hasRecentApps = hasRecentApps,
            homeSnapshot = homeSnapshot,
            homeSyncPhase = homeSyncPhase,
            onAppearanceChange = onAppearanceChange,
            onShowRecentChange = onShowRecentChange,
            onDockVisibleChange = onDockVisibleChange,
            onScreenshotFeedbackChange = onScreenshotFeedbackChange,
            onSyncNow = onSyncNow,
            onSyncEnabledChange = onSyncEnabledChange,
            onAutoSyncEnabledChange = onAutoSyncEnabledChange,
            onResolveSyncConflict = onResolveSyncConflict,
            onOpenHomeBackups = {
                showSettings = false
                onOpenHomeBackups()
            },
            onOpenLegacyMigration = {
                showSettings = false
                onOpenLegacyMigration()
            },
            gameBackConfirmEnabled = gameBackConfirmEnabled,
            onGameBackConfirmChange = onGameBackConfirmChange,
            onOpenAppCache = {
                showSettings = false
                onOpenAppCache()
            },
            onClearRecent = onClearRecent,
            onDismiss = { showSettings = false },
        )
    }

    if (showAbout) {
        AboutDialog(
            appVersionName = appVersionName,
            onOpenUrl = onOpenUrl,
            onDismiss = { showAbout = false },
        )
    }

    if (showPrivacySettings) {
        PrivacySettingsDialog(
            onOpenUrl = onOpenUrl,
            onWithdraw = onWithdrawPrivacyConsent,
            blockedUserCount = blockedUserCount,
            onClearCommunityBlocks = onClearCommunityBlocks,
            onDismiss = { showPrivacySettings = false },
        )
    }
}

@Composable
private fun MeSectionCard(content: @Composable () -> Unit) {
    Surface(
        shape = MaterialTheme.shapes.large,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            content()
        }
    }
}

@Composable
private fun MeMenuRow(
    title: String,
    subtitle: String,
    onClick: () -> Unit,
) {
    Surface(
        onClick = onClick,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 56.dp),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Text(
                text = subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun LoginModalSheet(
    accounts: AccountStore,
    onDismiss: () -> Unit,
    onOpenUrl: (String) -> Unit,
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()
    val authService = remember { YunleAuthService() }
    var isBusy by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var awaitingCallback by remember { mutableStateOf<CompletableDeferred<String>?>(null) }
    var pausedDuringSignIn by remember { mutableStateOf(false) }

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_PAUSE -> {
                    if (awaitingCallback != null) {
                        pausedDuringSignIn = true
                    }
                }
                Lifecycle.Event.ON_RESUME -> {
                    val pending = awaitingCallback
                    if (pending != null && pausedDuringSignIn) {
                        scope.launch {
                            delay(350)
                            if (awaitingCallback === pending && !pending.isCompleted) {
                                YunleOidcAuthBroker.cancel(pending)
                            }
                        }
                    }
                }
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            awaitingCallback?.let { YunleOidcAuthBroker.cancel(it) }
        }
    }

    fun startOidcSignIn() {
        if (isBusy) return
        isBusy = true
        errorText = null
        scope.launch {
            try {
                val prompt = if (accounts.user != null) "login" else null
                accounts.signInWithOidc {
                    val pkce = YunleAuthService.makePkceChallenge()
                    val authUrl = authService.buildAuthorizationUrl(
                        state = pkce.state,
                        codeChallenge = pkce.codeChallenge,
                        prompt = prompt,
                    )
                    val deferred = YunleOidcAuthBroker.begin(pkce.state)
                    awaitingCallback = deferred
                    pausedDuringSignIn = false
                    try {
                        CustomTabsIntent.Builder()
                            .setShowTitle(true)
                            .build()
                            .launchUrl(context, Uri.parse(authUrl))
                        val callbackUrl = deferred.await()
                        authService.parseCallback(
                            callbackUrl = callbackUrl,
                            expectedState = pkce.state,
                            codeVerifier = pkce.codeVerifier,
                        )
                    } finally {
                        if (awaitingCallback === deferred) {
                            awaitingCallback = null
                        }
                        pausedDuringSignIn = false
                        YunleOidcAuthBroker.cancel(deferred)
                    }
                }
                onDismiss()
            } catch (e: AccountException) {
                if (e.error != AccountError.CANCELLED) {
                    errorText = e.error.message
                }
            } catch (t: Throwable) {
                errorText = AccountError.messageFor(t)
            } finally {
                isBusy = false
            }
        }
    }

    ModalBottomSheet(onDismissRequest = { if (!isBusy) onDismiss() }) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text(
                text = "登录云乐坊",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.semantics { heading() },
            )
            Text(
                text = "将通过云乐坊统一账号中心完成登录或注册，支持手机号、邮箱与密码。",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            if (!errorText.isNullOrBlank()) {
                Surface(
                    shape = MaterialTheme.shapes.small,
                    color = MaterialTheme.colorScheme.errorContainer,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = errorText!!,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        modifier = Modifier.padding(12.dp),
                    )
                }
            }

            Button(
                onClick = { startOidcSignIn() },
                enabled = !isBusy,
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp),
            ) {
                if (isBusy) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(18.dp),
                        strokeWidth = 2.dp,
                        color = MaterialTheme.colorScheme.onPrimary,
                    )
                    Spacer(modifier = Modifier.width(8.dp))
                }
                Text("通过云乐坊统一登录")
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 16.dp),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(onClick = { onOpenUrl(AndroidPrivacyConsent.TERMS_URL) }) {
                    Text("服务条款")
                }
                Text("·", color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton(onClick = { onOpenUrl(AndroidPrivacyConsent.POLICY_URL) }) {
                    Text("隐私政策")
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AccountManagementModalSheet(
    overview: AccountOverview,
    accounts: AccountStore,
    onAddAccount: () -> Unit,
    onOpenDeletion: () -> Unit,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var confirmRemoveUser by remember { mutableStateOf<AccountUser?>(null) }

    ModalBottomSheet(onDismissRequest = { if (!busy) onDismiss() }) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = "账号管理",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.semantics { heading() },
            )
            Text(
                text = "切换账号会结束正在运行的云应用。每个账号的云居与 Web 存储分别独立保存。",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            overview.users.forEach { user ->
                val isCurrent = user.id == overview.activeID
                Surface(
                    onClick = {
                        if (!busy && !isCurrent) {
                            busy = true
                            error = null
                            scope.launch {
                                try {
                                    accounts.select(user.id)
                                } catch (t: Throwable) {
                                    error = AccountError.messageFor(t)
                                } finally {
                                    busy = false
                                }
                            }
                        }
                    },
                    shape = MaterialTheme.shapes.large,
                    color = if (isCurrent) {
                        MaterialTheme.colorScheme.secondaryContainer
                    } else {
                        MaterialTheme.colorScheme.surfaceContainerLow
                    },
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        AccountAvatar(user = user, size = 40.dp)
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = user.displayName + if (isCurrent) "（当前账号）" else "",
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Text(
                                text = user.detail,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        TextButton(
                            onClick = { confirmRemoveUser = user },
                            enabled = !busy,
                        ) {
                            Text("移除", color = MaterialTheme.colorScheme.error)
                        }
                    }
                }
            }

            FilledTonalButton(
                onClick = onAddAccount,
                enabled = !busy,
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp),
            ) {
                Text("添加账号")
            }

            if (overview.activeUser != null) {
                OutlinedButton(
                    onClick = { confirmRemoveUser = overview.activeUser },
                    enabled = !busy,
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                    modifier = Modifier
                        .fillMaxWidth()
                        .defaultMinSize(minHeight = 48.dp),
                ) {
                    Text("退出当前账号")
                }
            }

            OutlinedButton(
                onClick = onOpenDeletion,
                enabled = !busy,
                modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp),
            ) {
                Text("申请注销云乐坊账号")
            }
            Text(
                text = "在官网登录要注销的账号并提交申请。提交后进入 30 天冷静期。",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            if (!error.isNullOrBlank()) {
                Text(
                    text = error!!,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error,
                )
            }
        }
    }

    val targetRemove = confirmRemoveUser
    if (targetRemove != null) {
        AlertDialog(
            onDismissRequest = { confirmRemoveUser = null },
            title = { Text("从此设备移除账号？") },
            text = {
                Text("将退出 ${targetRemove.displayName}，并结束正在运行的云应用。已保存的云居会保留。")
            },
            confirmButton = {
                Button(
                    onClick = {
                        confirmRemoveUser = null
                        busy = true
                        error = null
                        scope.launch {
                            try {
                                accounts.remove(targetRemove.id)
                            } catch (t: Throwable) {
                                error = AccountError.messageFor(t)
                            } finally {
                                busy = false
                            }
                        }
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
                ) {
                    Text("退出并移除")
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmRemoveUser = null }) {
                    Text("取消")
                }
            },
        )
    }
}

@Composable
private fun ProfileEditDialog(
    user: AccountUser,
    accounts: AccountStore,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var name by rememberSaveable(user.id) { mutableStateOf(user.name ?: user.displayName) }
    var description by rememberSaveable(user.id) { mutableStateOf(user.description.orEmpty()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    val context = LocalContext.current
    var selection by remember(user.id) { mutableStateOf<AvatarSelection?>(null) }
    val picker = androidx.activity.compose.rememberLauncherForActivityResult(
        androidx.activity.result.contract.ActivityResultContracts.GetContent(),
    ) { uri ->
        if (uri != null && uri.scheme == "content") {
            busy = true
            error = null
            scope.launch {
                try {
                    selection = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                        prepareAvatar(context.contentResolver, uri)
                    }
                } catch (_: Exception) {
                    error = "无法读取这张图片，请换一张重试。"
                } finally {
                    busy = false
                }
            }
        }
    }

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text("编辑个人资料") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    val preview = selection?.preview
                    if (preview == null) {
                        AccountAvatar(user = user, size = 56.dp)
                    } else {
                        Image(
                            bitmap = preview.asImageBitmap(),
                            contentDescription = "新头像预览",
                            modifier = Modifier.size(56.dp).clip(CircleShape),
                        )
                    }
                    Column {
                        Text(
                            text = user.displayName,
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = user.detail,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                Row {
                    TextButton({ picker.launch("image/*") }, enabled = !busy) {
                        Text(if (selection == null) "选择新头像" else "重新选择")
                    }
                    if (selection != null) TextButton({ selection = null }, enabled = !busy) { Text("取消更换") }
                }
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("昵称") },
                    singleLine = true,
                    enabled = !busy,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = description,
                    onValueChange = { description = it },
                    label = { Text("个人简介") },
                    minLines = 2,
                    maxLines = 5,
                    enabled = !busy,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (!error.isNullOrBlank()) {
                    Text(
                        text = error!!,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error,
                    )
                }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    busy = true
                    error = null
                    scope.launch {
                        try {
                            accounts.updateProfile(name.trim(), description.trim(), selection?.jpeg, user.id)
                            onDismiss()
                        } catch (t: Throwable) {
                            error = AccountError.messageFor(t)
                        } finally {
                            busy = false
                        }
                    }
                },
                enabled = !busy && name.trim().isNotEmpty(),
            ) {
                Text("保存")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !busy) {
                Text("取消")
            }
        },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SettingsModalSheet(
    signedIn: Boolean,
    appearance: AppAppearance,
    showRecent: Boolean,
    dockVisible: Boolean,
    screenshotFeedbackEnabled: Boolean,
    hasRecentApps: Boolean,
    homeSnapshot: HomeLibrarySnapshot,
    homeSyncPhase: HomeSyncPhase,
    onAppearanceChange: (AppAppearance) -> Unit,
    onShowRecentChange: (Boolean) -> Unit,
    onDockVisibleChange: (Boolean) -> Unit,
    onScreenshotFeedbackChange: (Boolean) -> Unit,
    onSyncNow: () -> Unit,
    onSyncEnabledChange: (Boolean) -> Unit,
    onAutoSyncEnabledChange: (Boolean) -> Unit,
    onResolveSyncConflict: (HomeSyncResolution) -> Unit,
    onOpenHomeBackups: () -> Unit = {},
    onOpenLegacyMigration: () -> Unit = {},
    gameBackConfirmEnabled: Boolean = true,
    onGameBackConfirmChange: (Boolean) -> Unit = {},
    onOpenAppCache: () -> Unit = {},
    onClearRecent: () -> Unit,
    onDismiss: () -> Unit,
) {
    var confirmClearRecent by remember { mutableStateOf(false) }

    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text(
                text = "设置",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.semantics { heading() },
            )

            Text(
                text = "显示模式",
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                AppAppearance.entries.forEach { mode ->
                    FilterChip(
                        selected = appearance == mode,
                        onClick = { onAppearanceChange(mode) },
                        label = { Text(mode.label) },
                    )
                }
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            val iconContext = LocalContext.current
            val launcher = remember(iconContext) { LauncherIcon(iconContext) }
            var nightIcon by remember(launcher) { mutableStateOf(launcher.usesNight) }
            SettingsToggleRow(
                title = "夜空图标",
                subtitle = "关闭后恢复默认桌面图标",
                checked = nightIcon,
                onCheckedChange = { enabled ->
                    runCatching { launcher.change(enabled) }.onFailure {
                        android.widget.Toast.makeText(iconContext, "更换图标失败", android.widget.Toast.LENGTH_SHORT).show()
                    }
                    nightIcon = launcher.usesNight
                },
            )
            SettingsToggleRow(
                title = "显示最近使用",
                subtitle = "在云居底部显示最近打开过的应用",
                checked = showRecent,
                onCheckedChange = onShowRecentChange,
            )
            SettingsToggleRow(
                title = "显示常用应用",
                subtitle = "在云居顶部固定最多 4 个常用应用",
                checked = dockVisible,
                onCheckedChange = onDockVisibleChange,
            )
            SettingsToggleRow(
                title = "截屏后显示反馈入口",
                subtitle = "截屏后短暂显示反馈按钮，不会读取或上传截图",
                checked = screenshotFeedbackEnabled,
                onCheckedChange = onScreenshotFeedbackChange,
            )
            SettingsToggleRow(
                title = "游戏返回防误触",
                subtitle = "对局内无法网页后退时，需连续按两次返回才会退出",
                checked = gameBackConfirmEnabled,
                onCheckedChange = onGameBackConfirmChange,
            )

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            Text(
                text = "云居同步",
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
            )

            val syncStatusText = when {
                !signedIn -> "登录云乐坊账号后可跨设备同步云居应用"
                !homeSnapshot.syncEnabled -> "当前账号已关闭云居云同步"
                homeSyncPhase is HomeSyncPhase.Syncing -> "正在同步云居…"
                homeSyncPhase is HomeSyncPhase.Conflict -> "云端与本地的云居版本存在冲突"
                homeSyncPhase is HomeSyncPhase.Failed -> homeSyncPhase.message
                homeSnapshot.hasPendingChanges -> "有本地变更等待同步"
                homeSnapshot.lastSyncedAtMillis != null -> {
                    val formatted = SimpleDateFormat("MM-dd HH:mm", LocalLocale.current.platformLocale)
                        .format(Date(homeSnapshot.lastSyncedAtMillis))
                    "已同步（$formatted）"
                }
                else -> "准备同步"
            }
            Text(
                text = syncStatusText,
                style = MaterialTheme.typography.bodySmall,
                color = when (homeSyncPhase) {
                    is HomeSyncPhase.Failed -> MaterialTheme.colorScheme.error
                    is HomeSyncPhase.Conflict -> MaterialTheme.colorScheme.primary
                    else -> MaterialTheme.colorScheme.onSurfaceVariant
                },
            )

            if (signedIn) {
                SettingsToggleRow(
                    title = "云居云同步",
                    subtitle = "在已登录此账号的设备间同步云居应用和常用栏",
                    checked = homeSnapshot.syncEnabled,
                    onCheckedChange = onSyncEnabledChange,
                )
                if (homeSnapshot.syncEnabled) {
                    SettingsToggleRow(
                        title = "自动同步",
                        subtitle = "调整云居内容后自动与云端同步",
                        checked = homeSnapshot.autoSyncEnabled,
                        onCheckedChange = onAutoSyncEnabledChange,
                    )
                    if (homeSyncPhase is HomeSyncPhase.Conflict) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            OutlinedButton(
                                onClick = { onResolveSyncConflict(HomeSyncResolution.DEVICE) },
                                modifier = Modifier
                                    .weight(1f)
                                    .defaultMinSize(minHeight = 48.dp),
                            ) {
                                Text("保留此设备版本")
                            }
                            Button(
                                onClick = { onResolveSyncConflict(HomeSyncResolution.CLOUD) },
                                modifier = Modifier
                                    .weight(1f)
                                    .defaultMinSize(minHeight = 48.dp),
                            ) {
                                Text("使用云端版本")
                            }
                        }
                    } else {
                        FilledTonalButton(
                            onClick = onSyncNow,
                            enabled = homeSyncPhase !is HomeSyncPhase.Syncing,
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = 48.dp),
                        ) {
                            Text(if (homeSyncPhase is HomeSyncPhase.Syncing) "同步中…" else "立即同步云居")
                        }
                    }
                }
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            FilledTonalButton(
                onClick = onOpenAppCache,
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp),
            ) {
                Text("离线缓存管理")
            }

            FilledTonalButton(
                onClick = onOpenHomeBackups,
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp),
            ) {
                Text("云居备份与恢复")
            }

            FilledTonalButton(
                onClick = onOpenLegacyMigration,
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp),
            ) {
                Text("旧版数据导入")
            }

            OutlinedButton(
                onClick = { confirmClearRecent = true },
                enabled = hasRecentApps,
                colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp),
            ) {
                Text("清空最近使用记录")
            }
        }
    }

    if (confirmClearRecent) {
        AlertDialog(
            onDismissRequest = { confirmClearRecent = false },
            title = { Text("清空最近使用记录？") },
            text = { Text("云居里的应用会继续保留。") },
            confirmButton = {
                Button(
                    onClick = {
                        confirmClearRecent = false
                        onClearRecent()
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
                ) {
                    Text("清空记录")
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmClearRecent = false }) {
                    Text("取消")
                }
            },
        )
    }
}

@Composable
private fun SettingsToggleRow(
    title: String,
    subtitle: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Medium,
            )
            Text(
                text = subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Spacer(modifier = Modifier.width(12.dp))
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}

@Composable
internal fun AccountAvatar(
    user: AccountUser,
    size: Dp,
    modifier: Modifier = Modifier,
    loadBitmap: suspend (String) -> Bitmap? = BoundedHttpsImageLoader::loadBitmap,
) {
    val picture = user.picture?.trim()?.takeIf { it.isNotEmpty() }
    // Restarting a producer alone keeps the previous value until the next image arrives.
    val bitmap by key(user.id, picture) {
        produceState<Bitmap?>(initialValue = null) {
            if (picture != null) value = loadBitmap(picture)
        }
    }
    Box(
        modifier = modifier
            .size(size)
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.primaryContainer),
        contentAlignment = Alignment.Center,
    ) {
        val loaded = bitmap
        if (loaded != null) {
            Image(
                bitmap = loaded.asImageBitmap(),
                contentDescription = "${user.displayName} 头像",
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            Text(
                text = user.displayName.take(1).ifEmpty { "云" },
                style = if (size >= 48.dp) MaterialTheme.typography.titleLarge else MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onPrimaryContainer,
            )
        }
    }
}

@Composable
private fun PrivacySettingsDialog(
    onOpenUrl: (String) -> Unit,
    onWithdraw: () -> Boolean,
    blockedUserCount: Int,
    onClearCommunityBlocks: () -> Unit,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    var confirming by rememberSaveable { mutableStateOf(false) }
    var saveFailed by remember { mutableStateOf(false) }
    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text("撤回隐私同意？") },
            text = {
                Text(if (saveFailed) "暂时无法保存撤回记录，请重试。" else "云乐坊将停止运行并退出，下次打开时会重新询问。")
            },
            confirmButton = {
                Button(onClick = { saveFailed = !onWithdraw() }) { Text("撤回并退出") }
            },
            dismissButton = { TextButton(onClick = { confirming = false }) { Text("取消") } },
        )
        return
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("隐私与权限") },
        text = {
            Column(modifier = Modifier.verticalScroll(rememberScrollState())) {
                TextButton(onClick = { onOpenUrl(AndroidPrivacyConsent.POLICY_URL) }) { Text("阅读隐私政策") }
                TextButton(onClick = {
                    context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, "package:${context.packageName}".toUri()))
                }) { Text("在系统设置中管理相机权限") }
                TextButton(onClick = { confirming = true }) { Text("撤回隐私同意") }
                if (blockedUserCount > 0) {
                    TextButton(onClick = onClearCommunityBlocks) { Text("解除本机的 ${blockedUserCount} 项用户屏蔽") }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("关闭") } },
    )
}

@Composable
private fun AboutDialog(
    appVersionName: String,
    onOpenUrl: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("关于云乐坊") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("本版更新：云居支持搜索与撤销，浏览历史可暂停和删除。公开应用可添加到系统桌面。")
                Text(
                    text = "版本：$appVersionName",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    TextButton(onClick = { onOpenUrl(AndroidPrivacyConsent.POLICY_URL) }) {
                        Text("隐私政策")
                    }
                    TextButton(onClick = { onOpenUrl(AndroidPrivacyConsent.TERMS_URL) }) {
                        Text("服务条款")
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text("好")
            }
        },
    )
}
