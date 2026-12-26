package `fun`.yunle.apps

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.widget.Toast
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.annotation.RequiresApi
import androidx.browser.customtabs.CustomTabsIntent
import `fun`.yunle.apps.home.BrowsingHistory
import `fun`.yunle.apps.ui.home.HomeLookup
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.core.content.ContextCompat
import androidx.core.content.pm.PackageInfoCompat
import androidx.core.net.toUri
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation3.runtime.NavBackStack
import androidx.navigation3.runtime.NavKey
import androidx.navigation3.runtime.entryProvider
import androidx.navigation3.runtime.rememberNavBackStack
import androidx.navigation3.ui.NavDisplay
import `fun`.yunle.apps.account.AccountUser
import `fun`.yunle.apps.home.HomeSyncPhase
import `fun`.yunle.apps.ui.AppRootScaffold
import `fun`.yunle.apps.ui.AppTab
import `fun`.yunle.apps.ui.account.MeScreen
import `fun`.yunle.apps.ui.assistant.AssistantModalSheet
import `fun`.yunle.apps.ui.catalog.ApplicationAcquisitionSheet
import `fun`.yunle.apps.ui.catalog.ApplicationShareCatalogSheet
import `fun`.yunle.apps.ui.catalog.ApplicationShareSheet
import `fun`.yunle.apps.ui.catalog.CatalogFeedState
import `fun`.yunle.apps.ui.catalog.CatalogPaneMetadata
import `fun`.yunle.apps.ui.catalog.CatalogRoute
import `fun`.yunle.apps.ui.catalog.CatalogScreen
import `fun`.yunle.apps.ui.catalog.CatalogUiState
import `fun`.yunle.apps.ui.catalog.CatalogViewModel
import `fun`.yunle.apps.ui.catalog.DetailRoute
import `fun`.yunle.apps.ui.catalog.DetailScreen
import `fun`.yunle.apps.ui.catalog.DeveloperApplicationsSheet
import `fun`.yunle.apps.ui.catalog.ListDetailSceneStrategy
import `fun`.yunle.apps.diagnostics.DiagnosticLogLevel
import `fun`.yunle.apps.games.LocalGameServer
import `fun`.yunle.apps.games.NativeGame
import `fun`.yunle.apps.games.NativeGameError
import `fun`.yunle.apps.games.NativeGameLaunchUrl
import `fun`.yunle.apps.games.NativeGameMode
import `fun`.yunle.apps.games.NativeGameRoomIntent
import `fun`.yunle.apps.games.NativePublicRoom
import `fun`.yunle.apps.games.NativeRecentRoom
import `fun`.yunle.apps.ui.cache.ApplicationCacheSettingsSheet
import `fun`.yunle.apps.ui.community.ApplicationReviewsSheet
import `fun`.yunle.apps.ui.community.MyReportsSheet
import `fun`.yunle.apps.ui.games.GamesScreen
import `fun`.yunle.apps.ui.games.JoinRoomByCodeDialog
import `fun`.yunle.apps.ui.games.NativeGameResourcesSheet
import `fun`.yunle.apps.ui.games.NativeRoomCreationSheet
import `fun`.yunle.apps.ui.games.RoomShareSheet
import `fun`.yunle.apps.support.SupportDestination
import `fun`.yunle.apps.support.SupportLink
import `fun`.yunle.apps.ui.social.FriendDirectorySheet
import `fun`.yunle.apps.ui.social.SocialProfileSheet
import `fun`.yunle.apps.ui.support.HelpAndDiagnosticsSheet
import `fun`.yunle.apps.ui.support.SupportCenterSheet
import `fun`.yunle.apps.ui.home.HomeBackupsSheet
import `fun`.yunle.apps.ui.home.LegacyMigrationSheet
import `fun`.yunle.apps.ui.home.HomeScreen
import `fun`.yunle.apps.ui.publishing.MyApplicationsSheet
import `fun`.yunle.apps.ui.scanner.QRScannerSheet
import `fun`.yunle.apps.ui.theme.YunleTheme
import `fun`.yunle.apps.ui.wallet.WalletModalSheet
import `fun`.yunle.apps.ui.webruntime.WebProfileRecoverySheet
import `fun`.yunle.apps.ui.workshop.HomeWorkspacePickerSheet
import `fun`.yunle.apps.ui.workshop.MyWorkshopsSheet
import `fun`.yunle.apps.ui.workshop.PublicWorkshopSheet
import `fun`.yunle.apps.ui.workshop.WorkshopLookupDialog
import `fun`.yunle.apps.wallet.OnlineWebBillingProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder
import java.util.UUID

/** Android renders its 4-tab Material 3 shell and cloud application runtime host. */
class MainActivity : ComponentActivity() {
    private var launchedFromApp by mutableStateOf(false)
    private var externalSearch by mutableStateOf(false)
    private var externalDetailRequest by mutableStateOf<String?>(null)
    private var pendingDestination by mutableStateOf<NativeDestination?>(null)
    private var showScreenshotBanner by mutableStateOf(false)
    private var screenCaptureCallback: Any? = null
    private var appStarted = false

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        if (AndroidPrivacyConsent.isAccepted(this)) {
            startApp(savedInstanceState)
        } else {
            showPrivacyConsent { startApp(null) }
        }
    }

    private fun startApp(savedInstanceState: Bundle?) {
        if (appStarted) return
        YunleContainer.ensureInitialized(applicationContext)
        YunleContainer.diagnosticLogStore.record(DiagnosticLogLevel.INFO, "app.launched")
        appStarted = true
        if (lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) {
            startScreenCaptureDetection()
        }

        val initialDetailKey = if (savedInstanceState == null) {
            intent.getStringExtra(EXTRA_KEY)?.takeIf(CatalogApp::validKey)
        } else {
            null
        }
        launchedFromApp = savedInstanceState?.getBoolean(KEY_LAUNCHED_FROM_APP)
            ?: (initialDetailKey != null)
        if (savedInstanceState == null && initialDetailKey == null) {
            handleIncomingIntent(intent)
        }

        val (appVersionName, appVersionCode) = runCatching {
            val info = packageManager.getPackageInfo(packageName, 0)
            (info.versionName ?: "1.0") to PackageInfoCompat.getLongVersionCode(info).toString()
        }.getOrDefault("1.0" to "1")

        setContent {
            val appearance by YunleContainer.preferences.appearance.collectAsStateWithLifecycle()
            val showRecent by YunleContainer.preferences.showRecent.collectAsStateWithLifecycle()
            val screenshotFeedbackEnabled by YunleContainer.preferences.screenshotFeedbackEnabled.collectAsStateWithLifecycle()
            val gameBackConfirmEnabled by YunleContainer.preferences.gameBackConfirmEnabled.collectAsStateWithLifecycle()

            val darkTheme = when (appearance) {
                AppAppearance.SYSTEM -> isSystemInDarkTheme()
                AppAppearance.LIGHT -> false
                AppAppearance.DARK -> true
            }

            YunleTheme(darkTheme = darkTheme) {
                val viewModel: CatalogViewModel = viewModel()
                val index = remember { `fun`.yunle.apps.catalog.PublicIndex(java.io.File(cacheDir, "public-index-v1.json")) }
                var cachedIndex by remember { mutableStateOf(emptyList<CatalogApp>()) }
                val unfilteredUiState by viewModel.uiState.collectAsStateWithLifecycle()
                val blockedUsers by YunleContainer.preferences.blockedCommunityUsers.collectAsStateWithLifecycle()
                fun appIsVisible(app: CatalogApp): Boolean = app.isOfficial || "developer:${app.ownerLogin}" !in blockedUsers
                val uiState = remember(unfilteredUiState, blockedUsers) {
                    val feed = unfilteredUiState.feed as? CatalogFeedState.Loaded
                    if (feed == null || blockedUsers.isEmpty()) unfilteredUiState
                    else unfilteredUiState.copy(feed = CatalogFeedState.Loaded(feed.apps.filter(::appIsVisible)))
                }
                val accountOverview by YunleContainer.accounts.overview.collectAsStateWithLifecycle()
                val isRestoringAccount by YunleContainer.accounts.isRestoring.collectAsStateWithLifecycle()
                val accountNotice by YunleContainer.accounts.notice.collectAsStateWithLifecycle()
                val homeSnapshot by YunleContainer.homeLibrary.snapshot.collectAsStateWithLifecycle()
                val canUndo by YunleContainer.homeLibrary.canUndo.collectAsStateWithLifecycle()
                val homeStorageError by YunleContainer.homeLibrary.storageError.collectAsStateWithLifecycle()
                val homeSyncPhase by YunleContainer.homeSync.phase.collectAsStateWithLifecycle()
                val runningSessions by HostSession.runningSessions.collectAsStateWithLifecycle()
                val nativeGames by YunleContainer.nativeGameCatalogStore.games.collectAsStateWithLifecycle()
                val recentGameHistory by YunleContainer.nativeGameHistoryStore.entries.collectAsStateWithLifecycle()
                val offlineReadyGameIds by YunleContainer.gameResourceCache.offlineReadyGameIds.collectAsStateWithLifecycle()
                val scope = rememberCoroutineScope()

                var selectedTab by rememberSaveable {
                    mutableStateOf(if (initialDetailKey != null) AppTab.WORKSHOP else AppTab.HOME)
                }
                var openSyncSettingsInMe by rememberSaveable { mutableStateOf(false) }
                var showHomeBackups by rememberSaveable { mutableStateOf(false) }
                var showLegacyMigration by rememberSaveable { mutableStateOf(false) }
                var showMyWorkshops by rememberSaveable { mutableStateOf(false) }
                var showWorkshopLookup by rememberSaveable { mutableStateOf(false) }
                var showWorkspacePicker by rememberSaveable { mutableStateOf(false) }
                var showMyReports by rememberSaveable { mutableStateOf(false) }
                var showScanOrLink by rememberSaveable { mutableStateOf(false) }
                var showShareCatalog by remember { mutableStateOf(false) }
                var showCreateRoom by rememberSaveable { mutableStateOf(false) }
                var createRoomInitialGameId by rememberSaveable { mutableStateOf<String?>(null) }
                var showJoinRoom by rememberSaveable { mutableStateOf(false) }
                var sharingRoom by remember { mutableStateOf<Pair<NativeGameRoomIntent, String>?>(null) }
                var showGameResources by rememberSaveable { mutableStateOf(false) }
                var showFriends by rememberSaveable { mutableStateOf(false) }
                var activeUserProfileId by rememberSaveable { mutableStateOf<String?>(null) }
                var showAppCacheSettings by rememberSaveable { mutableStateOf(false) }
                var showAssistant by rememberSaveable { mutableStateOf(false) }
                var showWallet by rememberSaveable { mutableStateOf(false) }
                var showMyApplications by rememberSaveable { mutableStateOf(false) }
                var showSupportCenter by rememberSaveable { mutableStateOf(false) }
                var supportInitialDestination by rememberSaveable { mutableStateOf(SupportDestination.COMPOSE) }
                var supportInitialProduct by rememberSaveable { mutableStateOf("www") }
                var supportInitialTicketId by rememberSaveable { mutableStateOf<String?>(null) }
                var supportDraft by rememberSaveable { mutableStateOf("") }
                var showHelpAndDiagnostics by rememberSaveable { mutableStateOf(false) }
                var publicRooms by remember { mutableStateOf<List<NativePublicRoom>>(emptyList()) }
                var isLoadingRooms by remember { mutableStateOf(false) }
                var roomsError by remember { mutableStateOf<String?>(null) }
                var recentRooms by remember { mutableStateOf<List<NativeRecentRoom>>(emptyList()) }
                var isLoadingRecentRooms by remember { mutableStateOf(false) }
                var recentRoomsError by remember { mutableStateOf<String?>(null) }
                var pendingGameLaunch by remember { mutableStateOf<Pair<NativeGame, NativeGameMode>?>(null) }
                var activePublicWorkshopId by rememberSaveable { mutableStateOf<String?>(null) }
                var activeDeveloperLogin by rememberSaveable { mutableStateOf<String?>(null) }
                var activeWorkspaceId by rememberSaveable { mutableStateOf<String?>(null) }
                var activeWorkspaceName by rememberSaveable { mutableStateOf<String?>(null) }
                var activeWorkshopApps by remember { mutableStateOf<List<CatalogApp>?>(null) }
                var recoveringApp by remember { mutableStateOf<CatalogApp?>(null) }
                var reviewsApp by remember { mutableStateOf<CatalogApp?>(null) }
                var acquiringApp by remember { mutableStateOf<CatalogApp?>(null) }
                var sharingApp by remember { mutableStateOf<CatalogApp?>(null) }
                var transientDetailApps by remember { mutableStateOf<Map<String, CatalogApp>>(emptyMap()) }
                var linkDialogDestination by remember { mutableStateOf<NativeDestination?>(null) }

                val startRoute: NavKey = remember {
                    if (initialDetailKey != null) DetailRoute(initialDetailKey) else CatalogRoute
                }
                val workshopBackStack = rememberNavBackStack(startRoute)
                val owner = accountOverview.activeID
                val visits = remember { getSharedPreferences("detail-visits", MODE_PRIVATE) }
                val visitKey = BrowsingHistory.key(owner)
                var history by remember(visitKey) { mutableStateOf(BrowsingHistory.decode(visits.getString(visitKey, null))) }
                var showHistory by rememberSaveable(visitKey) { mutableStateOf(false) }
                var showSearch by rememberSaveable(visitKey) { mutableStateOf(false) }
                fun updateVisits(next: BrowsingHistory) {
                    if (owner != YunleContainer.accounts.overview.value.activeID || history == next) return
                    history = next
                    visits.edit().putString(visitKey, next.encode()).apply()
                }
                LaunchedEffect(showSearch, showCreateRoom, showGameResources) {
                    if (showSearch || showCreateRoom || showGameResources) YunleContainer.nativeGameCatalogStore.load()
                }
                val detail = (workshopBackStack.lastOrNull() as? DetailRoute)?.appId
                val visited = detail?.let { uiState.findApp(it) ?: transientDetailApps[it] }
                LaunchedEffect(visited?.id, visited?.isPublic, selectedTab, isRestoringAccount) {
                    if (!isRestoringAccount && selectedTab == AppTab.WORKSHOP && visited != null && appIsVisible(visited)) {
                        updateVisits(history.visit(visited))
                    }
                }
                fun openSupportReport(description: String) {
                    supportInitialDestination = SupportDestination.COMPOSE
                    supportInitialProduct = "www"
                    supportInitialTicketId = null
                    supportDraft = description
                    showSupportCenter = true
                }

                fun openSupportLink(link: SupportLink) {
                    when (link) {
                        is SupportLink.Compose -> {
                            supportInitialDestination = SupportDestination.COMPOSE
                            supportInitialProduct = link.product ?: "www"
                            supportInitialTicketId = null
                            showSupportCenter = true
                        }
                        is SupportLink.Board -> {
                            supportInitialDestination = SupportDestination.BOARD
                            supportInitialProduct = link.product ?: "www"
                            supportInitialTicketId = null
                            showSupportCenter = true
                        }
                        is SupportLink.Tickets -> {
                            supportInitialDestination = SupportDestination.TICKETS
                            supportInitialProduct = "www"
                            supportInitialTicketId = link.ticketId
                            showSupportCenter = true
                        }
                        is SupportLink.Roadmap -> {
                            openInCustomTab(this@MainActivity, link.url.toUri())
                        }
                    }
                }

                LaunchedEffect(Unit) {
                    YunleContainer.accounts.prepareInitialRestore()
                    YunleContainer.accounts.consumeInitialRestore()
                }

                suspend fun refreshPublicRooms() {
                    isLoadingRooms = true
                    roomsError = null
                    val res = runCatching { YunleContainer.publicRoomService.rooms() }
                    isLoadingRooms = false
                    res.fold(
                        onSuccess = { publicRooms = it },
                        onFailure = { roomsError = NativeGameError.message(it) },
                    )
                }

                suspend fun refreshRecentRooms() {
                    val activeUser = YunleContainer.accounts.user?.takeIf { it.isUsable }
                    if (activeUser == null) {
                        recentRooms = emptyList()
                        recentRoomsError = null
                        return
                    }
                    val gen = YunleContainer.accounts.identityGeneration.value
                    val uid = activeUser.id
                    isLoadingRecentRooms = true
                    recentRoomsError = null
                    val res = runCatching {
                        val identity = YunleContainer.accounts.authorization(forceRefresh = false)
                        YunleContainer.recentRoomService.recentRooms(limit = 10, identity = identity)
                    }
                    if (YunleContainer.accounts.identityGeneration.value != gen || YunleContainer.accounts.user?.id != uid) {
                        isLoadingRecentRooms = false
                        return
                    }
                    isLoadingRecentRooms = false
                    res.fold(
                        onSuccess = { recentRooms = it },
                        onFailure = {
                            if (recentRooms.isEmpty()) recentRoomsError = NativeGameError.message(it)
                        },
                    )
                }

                fun isNetworkConnected(): Boolean {
                    val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return true
                    val active = cm.activeNetwork ?: return false
                    val caps = cm.getNetworkCapabilities(active) ?: return false
                    return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                }

                fun openNativeGame(game: NativeGame, mode: NativeGameMode, pathOverride: String? = null) {
                    if (mode.requiresLogin && accountOverview.activeUser?.isUsable != true) {
                        pendingGameLaunch = game to mode
                        selectedTab = AppTab.ME
                        return
                    }
                    val base = pathOverride?.let { "https://play.yunle.fun$it" }
                        ?: runCatching { game.launchUrl(mode) }.getOrNull()
                        ?: return
                    val canRunOffline = !mode.requiresNetwork &&
                        YunleContainer.gameResourceCache.hasOfflineBundle(game.gameId)
                    if (canRunOffline && !isNetworkConnected()) {
                        scope.launch {
                            val serverRes = withContext(Dispatchers.IO) {
                                runCatching {
                                    LocalGameServer.shared.startLoopback(
                                        gameId = game.gameId,
                                        store = YunleContainer.gameResourceCache.offlineStore,
                                    )
                                }
                            }
                            serverRes.fold(
                                onSuccess = { server ->
                                    val path = pathOverride
                                        ?: runCatching { Uri.parse(base).encodedPath }.getOrNull()
                                        ?: "/games/${game.gameId}/${mode.id}"
                                    val launchId = UUID.randomUUID()
                                    val url = "${server.loopbackOrigin}$path" +
                                        "?ylfLaunchId=$launchId&ylfGameId=${game.gameId}&ylfMode=${mode.id}"
                                    val options = JSONObject()
                                        .put("url", url)
                                        .put("title", game.name)
                                        .put("orientation", mode.orientation ?: "system")
                                        .put("displayMode", "immersive")
                                        .put("usesLocalGameServer", true)
                                        .put("trustedHosts", JSONArray().put("play.yunle.fun"))
                                        .put(
                                            "app",
                                            JSONObject()
                                                .put("id", game.appId)
                                                .put("slug", game.gameId)
                                                .put("name", game.name)
                                                .put("emoji", "🎮")
                                                .put("description", game.description),
                                        )
                                    HostSession.openRaw(this@MainActivity, game.appId, options.toString())
                                },
                                onFailure = { err ->
                                    Toast.makeText(
                                        this@MainActivity,
                                        err.message ?: "无法启动离线游戏服务",
                                        Toast.LENGTH_LONG,
                                    ).show()
                                },
                            )
                        }
                        return
                    }
                    val launchUrl = NativeGameLaunchUrl.addingContext(
                        raw = base,
                        launchId = UUID.randomUUID(),
                        gameId = game.gameId,
                        modeId = mode.id,
                    ) ?: return
                    val options = JSONObject()
                        .put("url", launchUrl)
                        .put("title", game.name)
                        .put("orientation", mode.orientation ?: "system")
                        .put("displayMode", "immersive")
                        .put("trustedHosts", JSONArray().put("play.yunle.fun"))
                        .put(
                            "app",
                            JSONObject()
                                .put("id", game.appId)
                                .put("slug", game.gameId)
                                .put("name", game.name)
                                .put("emoji", "🎮")
                                .put("description", game.description),
                        )
                    HostSession.openRaw(this@MainActivity, game.appId, options.toString())
                }

                fun openChaosParty(game: NativeGame) {
                    val localMode = game.mode("local") ?: return
                    openNativeGame(game, localMode, pathOverride = "/games/chaos-athletics/party")
                }

                fun openChaosLanHost(game: NativeGame) {
                    if (game.gameId != "chaos-athletics") return
                    if (!YunleContainer.gameResourceCache.hasOfflineBundle(game.gameId)) {
                        Toast.makeText(
                            this@MainActivity,
                            "请先下载《胡闹云动会》离线游戏包，即可开启局域网扫码大屏",
                            Toast.LENGTH_LONG,
                        ).show()
                        showGameResources = true
                        return
                    }
                    scope.launch {
                        val serverRes = withContext(Dispatchers.IO) {
                            runCatching {
                                LocalGameServer.shared.startLanParty(
                                    gameId = game.gameId,
                                    store = YunleContainer.gameResourceCache.offlineStore,
                                )
                            }
                        }
                        serverRes.fold(
                            onSuccess = { server ->
                                val joinUrl = server.controllerJoinUrl
                                val hostToken = server.hostToken
                                if (joinUrl == null || hostToken == null) {
                                    LocalGameServer.shared.stop()
                                    Toast.makeText(
                                        this@MainActivity,
                                        "未能生成局域网扫码地址，请检查 Wi-Fi 或个人热点。",
                                        Toast.LENGTH_LONG,
                                    ).show()
                                    return@launch
                                }
                                val launchId = UUID.randomUUID()
                                val encodedJoin = URLEncoder.encode(joinUrl, "UTF-8")
                                val encodedToken = URLEncoder.encode(hostToken, "UTF-8")
                                val url = "${server.loopbackOrigin}/games/chaos-athletics/lan" +
                                    "?ylfLaunchId=$launchId&ylfGameId=${game.gameId}&ylfMode=local" +
                                    "&lanJoin=$encodedJoin&lanToken=$encodedToken"
                                val options = JSONObject()
                                    .put("url", url)
                                    .put("title", "${game.name} · 局域网主机")
                                    .put("orientation", "landscape")
                                    .put("displayMode", "immersive")
                                    .put("usesLocalGameServer", true)
                                    .put("trustedHosts", JSONArray().put("play.yunle.fun"))
                                    .put(
                                        "app",
                                        JSONObject()
                                            .put("id", game.appId)
                                            .put("slug", game.gameId)
                                            .put("name", "${game.name} · 局域网主机")
                                            .put("emoji", "🎮")
                                            .put("description", game.description),
                                    )
                                HostSession.openRaw(this@MainActivity, game.appId, options.toString())
                            },
                            onFailure = { err ->
                                Toast.makeText(
                                    this@MainActivity,
                                    err.message ?: "无法启动局域网主机",
                                    Toast.LENGTH_LONG,
                                ).show()
                            },
                        )
                    }
                }

                fun openGameRoom(intent: NativeGameRoomIntent) {
                    val options = JSONObject()
                        .put("url", intent.url)
                        .put("title", "联机房间 #${intent.inviteCode}")
                        .put("displayMode", "titlebar")
                        .put("trustedHosts", JSONArray().put("play.yunle.fun"))
                        .put(
                            "app",
                            JSONObject()
                                .put("id", "play")
                                .put("slug", "play")
                                .put("name", "云乐坊游戏大厅")
                                .put("emoji", "🎮"),
                        )
                    HostSession.openRaw(this@MainActivity, "play-room-${intent.inviteCode}", options.toString())
                }

                LaunchedEffect(selectedTab, accountOverview.activeID) {
                    if (selectedTab == AppTab.GAMES) {
                        launch { YunleContainer.nativeGameCatalogStore.load() }
                        launch { refreshPublicRooms() }
                        launch { refreshRecentRooms() }
                    }
                }

                LaunchedEffect(accountOverview.activeID) {
                    if (accountOverview.activeID == null) {
                        recentRooms = emptyList()
                        recentRoomsError = null
                        isLoadingRecentRooms = false
                    } else {
                        recentRooms = emptyList()
                        recentRoomsError = null
                    }
                }

                LaunchedEffect(accountOverview.activeID, accountOverview.activeUser) {
                    val pending = pendingGameLaunch
                    if (pending != null && accountOverview.activeUser?.isUsable == true) {
                        pendingGameLaunch = null
                        openNativeGame(pending.first, pending.second)
                    }
                }

                LaunchedEffect(accountOverview.activeID) {
                    transientDetailApps = emptyMap()
                    sharingRoom = null
                    activeWorkspaceId = null
                    activeWorkspaceName = null
                    activeWorkshopApps = null
                }

                LaunchedEffect(unfilteredUiState.feed) {
                    val loaded = unfilteredUiState.feed as? CatalogFeedState.Loaded
                    if (loaded != null) {
                        YunleContainer.updateCatalogApps(loaded.apps)
                        cachedIndex = emptyList()
                        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                            runCatching { index.save(loaded.apps) }
                        }
                    } else if (unfilteredUiState.feed == CatalogFeedState.Error) {
                        cachedIndex = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { index.load() }
                    }
                }

                LaunchedEffect(externalSearch) {
                    if (externalSearch) {
                        showHistory = false
                        showSearch = true
                        externalSearch = false
                    }
                }
                LaunchedEffect(Unit) {
                    kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                        SearchWidget.register(applicationContext)
                    }
                }
                var pendingAppLink by rememberSaveable { mutableStateOf<String?>(null) }
                LaunchedEffect(pendingAppLink, uiState.feed, selectedTab) {
                    val key = pendingAppLink ?: return@LaunchedEffect
                    if (selectedTab != AppTab.WORKSHOP) {
                        pendingAppLink = null
                    } else if (uiState.feed is CatalogFeedState.Loaded) {
                        val app = uiState.resolvePublicLink(key)
                        if (app != null) {
                            pushDetailRoute(workshopBackStack, app.id)
                        } else {
                            Toast.makeText(this@MainActivity, "这个应用暂不可用。", Toast.LENGTH_SHORT).show()
                        }
                        pendingAppLink = null
                    }
                }
                val requestedKey = externalDetailRequest
                LaunchedEffect(requestedKey) {
                    if (requestedKey != null) {
                        selectedTab = AppTab.WORKSHOP
                        pendingAppLink = null
                        pushDetailRoute(workshopBackStack, requestedKey)
                        externalDetailRequest = null
                    }
                }

                fun handleNativeDestination(destination: NativeDestination) {
                    when (destination) {
                        is NativeDestination.Application -> {
                            selectedTab = AppTab.WORKSHOP
                            showSearch = false
                            showHistory = false
                            pendingAppLink = destination.key
                        }
                        is NativeDestination.Workshop -> {
                            activePublicWorkshopId = destination.id
                        }
                        is NativeDestination.Developer -> {
                            activeDeveloperLogin = destination.login
                        }
                        is NativeDestination.Support -> {
                            openSupportLink(destination.link)
                        }
                        is NativeDestination.UserProfile -> {
                            activeUserProfileId = destination.id
                        }
                        is NativeDestination.GameRoom -> {
                            selectedTab = AppTab.GAMES
                            openGameRoom(destination.intent)
                        }
                        is NativeDestination.Game -> {
                            selectedTab = AppTab.GAMES
                            val modeId = destination.modeId
                            if (modeId != null) {
                                scope.launch {
                                    var game = YunleContainer.nativeGameCatalogStore.game(destination.gameId)
                                    if (game == null) {
                                        YunleContainer.nativeGameCatalogStore.load()
                                        game = YunleContainer.nativeGameCatalogStore.game(destination.gameId)
                                    }
                                    val mode = game?.mode(modeId)?.takeIf { it.available }
                                    if (game != null && mode != null) {
                                        openNativeGame(game, mode)
                                    } else {
                                        Toast.makeText(
                                            this@MainActivity,
                                            "该玩法暂未开放，请在寻乐页查看当前可用玩法。",
                                            Toast.LENGTH_SHORT,
                                        ).show()
                                    }
                                }
                            }
                        }
                    }
                }

                val incomingDestination = pendingDestination
                LaunchedEffect(incomingDestination) {
                    if (incomingDestination != null) {
                        handleNativeDestination(incomingDestination)
                        pendingDestination = null
                    }
                }

                BackHandler(
                    enabled = !launchedFromApp && selectedTab != AppTab.HOME &&
                        !(selectedTab == AppTab.WORKSHOP && workshopBackStack.size > 1),
                ) {
                    selectedTab = AppTab.HOME
                }

                fun openApplication(app: CatalogApp) {
                    if (!appIsVisible(app)) return
                    YunleContainer.homeLibrary.recordUse(app)
                    HostSession.open(this@MainActivity, app)
                    if (launchedFromApp) finish()
                }

                fun openTransientAppDetail(app: CatalogApp) {
                    if (!appIsVisible(app)) return
                    transientDetailApps = transientDetailApps + (app.id to app)
                    selectedTab = AppTab.WORKSHOP
                    pushDetailRoute(workshopBackStack, app.id)
                }

                BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
                    // Measure once, before the rail consumes any of the window width.
                    val expanded = maxWidth >= 840.dp
                    AppRootScaffold(
                        selectedTab = selectedTab,
                        useNavigationRail = expanded,
                        onSelectTab = { selectedTab = it },
                    ) {
                        when (selectedTab) {
                            AppTab.HOME -> HomeScreen(
                                onSearch = { showSearch = true },
                                offline = uiState.feed == CatalogFeedState.Error,
                                onRetryCatalog = viewModel::retry,
                                canUndo = canUndo,
                                onUndo = { YunleContainer.homeLibrary.undoLayout() },
                                snapshot = homeSnapshot,
                                storageError = homeStorageError,
                                syncPhase = homeSyncPhase,
                                showRecent = showRecent,
                                minimizedAppName = uiState.minimizedAppName,
                                activeUser = accountOverview.activeUser,
                                onBrowseWorkshop = { selectedTab = AppTab.WORKSHOP },
                                onResumeSession = { HostSession.resume(this@MainActivity) },
                                onLaunchOrDetail = { app ->
                                    if (app.launchUrl != null) {
                                        openApplication(app)
                                    } else {
                                        openTransientAppDetail(app)
                                    }
                                },
                                onOpenDetail = { app ->
                                    openTransientAppDetail(app)
                                },
                                onAddApp = YunleContainer.homeLibrary::add,
                                onTogglePin = { app, pinned ->
                                    YunleContainer.homeLibrary.setPinned(app, pinned)
                                },
                                onSetPinnedBatch = YunleContainer.homeLibrary::setPinned,
                                onRemoveApp = { app ->
                                    YunleContainer.homeLibrary.remove(app)
                                },
                                onReorderDock = { keys ->
                                    YunleContainer.homeLibrary.reorder(keys, inDock = true)
                                },
                                onReorderItems = YunleContainer.homeLibrary::reorderItems,
                                onCreateFolder = { name, keys, anchor ->
                                    YunleContainer.homeLibrary.createFolder(name, keys, anchor)
                                },
                                onAddToFolder = YunleContainer.homeLibrary::addToFolder,
                                onRemoveFromFolder = YunleContainer.homeLibrary::removeFromFolder,
                                onRenameFolder = YunleContainer.homeLibrary::renameFolder,
                                onReorderFolder = YunleContainer.homeLibrary::reorderFolder,
                                onDissolveFolder = YunleContainer.homeLibrary::dissolveFolder,
                                onRetryStorage = {
                                    YunleContainer.homeLibrary.activateAccount(accountOverview.activeID)
                                    val loaded = unfilteredUiState.feed as? CatalogFeedState.Loaded
                                    if (loaded != null) {
                                        YunleContainer.updateCatalogApps(loaded.apps)
                                    }
                                    YunleContainer.homeSync.recheck()
                                },
                                onSyncNow = { YunleContainer.homeSync.synchronize() },
                                onResolveSyncConflict = { resolution ->
                                    YunleContainer.homeSync.resolve(resolution, homeSyncPhase)
                                },
                                onOpenSyncSettings = {
                                    openSyncSettingsInMe = true
                                    selectedTab = AppTab.ME
                                },
                                runningSessions = runningSessions,
                                onResumeRunningSession = { sessionKey ->
                                    if (!HostSession.resumeSession(this@MainActivity, sessionKey)) {
                                        android.widget.Toast.makeText(this@MainActivity, "会话已结束，请重新打开应用", android.widget.Toast.LENGTH_SHORT).show()
                                    }
                                },
                                onCloseRunningSession = { sessionKey ->
                                    HostSession.closeSession(sessionKey)
                                },
                                activeWorkspaceName = activeWorkspaceName,
                                onOpenWorkspacePicker = { showWorkspacePicker = true },
                                workshopApps = activeWorkshopApps?.filter(::appIsVisible),
                                onExitWorkspace = {
                                    activeWorkspaceId = null
                                    activeWorkspaceName = null
                                    activeWorkshopApps = null
                                },
                            )

                            AppTab.GAMES -> GamesScreen(
                                uiState = uiState,
                                onResumeSession = { HostSession.resume(this@MainActivity) },
                                onLaunchGame = { app -> openApplication(app) },
                                onSelectAppDetail = { app ->
                                    selectedTab = AppTab.WORKSHOP
                                    pushDetailRoute(workshopBackStack, app.id)
                                },
                                onRetry = viewModel::retry,
                                nativeGames = nativeGames,
                                recentHistory = recentGameHistory,
                                publicRooms = publicRooms,
                                isLoadingRooms = isLoadingRooms,
                                roomsError = roomsError,
                                recentRooms = recentRooms,
                                isLoadingRecentRooms = isLoadingRecentRooms,
                                recentRoomsError = recentRoomsError,
                                onLaunchNativeGame = ::openNativeGame,
                                onJoinPublicRoom = ::openGameRoom,
                                onShareRoom = { intent, name -> sharingRoom = intent to name },
                                onRefreshRooms = { scope.launch { refreshPublicRooms() } },
                                onRefreshRecentRooms = { scope.launch { refreshRecentRooms() } },
                                onCreateRoom = {
                                    createRoomInitialGameId = null
                                    showCreateRoom = true
                                },
                                onJoinByCode = { showJoinRoom = true },
                                onManageGameResources = { showGameResources = true },
                                offlineReadyGameIds = offlineReadyGameIds,
                                onScanJoin = { showScanOrLink = true },
                                onOpenFriends = { showFriends = true },
                                onOpenChaosParty = ::openChaosParty,
                                onStartChaosLanHost = ::openChaosLanHost,
                            )

                            AppTab.WORKSHOP -> WorkshopTabContent(
                                backStack = workshopBackStack,
                                showTwoPane = expanded,
                                uiState = uiState,
                                homeInstalledIds = remember(homeSnapshot, uiState.feed) {
                                    val raw = homeSnapshot.installedIds.toSet() + homeSnapshot.dockIds.toSet()
                                    val loaded = (uiState.feed as? CatalogFeedState.Loaded)?.apps.orEmpty()
                                    raw + loaded.filter { homeSnapshot.contains(it) }.map { it.id }
                                },
                                activeUser = accountOverview.activeUser,
                                transientApps = transientDetailApps.filterValues(::appIsVisible),
                                viewModel = viewModel,
                                onOpenAccount = { selectedTab = AppTab.ME },
                                onResumeSession = { HostSession.resume(this@MainActivity) },
                                onLaunchApp = ::openApplication,
                                onToggleHome = { app ->
                                    if (YunleContainer.homeLibrary.contains(app)) {
                                        YunleContainer.homeLibrary.remove(app)
                                    } else {
                                        YunleContainer.homeLibrary.add(app)
                                    }
                                },
                                onOpenWebDetails = { app ->
                                    openInCustomTab(
                                        this@MainActivity,
                                        Uri.Builder()
                                            .scheme("https")
                                            .authority("apps.yunle.fun")
                                            .appendPath("app")
                                            .appendPath(app.key)
                                            .build(),
                                    )
                                },
                                onOpenAppData = if (accountOverview.activeUser?.isUsable == true) {
                                    { app -> recoveringApp = app }
                                } else {
                                    null
                                },
                                onOpenMyWorkshops = { showMyWorkshops = true },
                                onOpenWorkshopLookup = { showWorkshopLookup = true },
                                onOpenScanOrLink = { showScanOrLink = true },
                                onOpenShareCatalog = { showShareCatalog = true },
                                onOpenAssistant = { showAssistant = true },
                                onOpenReviews = { app -> reviewsApp = app },
                                onOpenDeveloper = { login -> activeDeveloperLogin = login },
                                onAcquireApp = { app -> acquiringApp = app },
                                onShareApp = { app -> sharingApp = app },
                                onFinishActivity = ::finish,
                            )

                            AppTab.ME -> MeScreen(
                                onOpenHistory = { showHistory = true },
                                overview = accountOverview,
                                isRestoring = isRestoringAccount,
                                notice = accountNotice,
                                homeAppCount = homeSnapshot.applications.size,
                                hasRecentApps = homeSnapshot.recentEntries.isNotEmpty(),
                                homeSnapshot = homeSnapshot,
                                homeSyncPhase = homeSyncPhase,
                                initialShowSettings = openSyncSettingsInMe,
                                onInitialSettingsConsumed = { openSyncSettingsInMe = false },
                                appearance = appearance,
                                showRecent = showRecent,
                                dockVisible = homeSnapshot.dockVisible,
                                screenshotFeedbackEnabled = screenshotFeedbackEnabled,
                                appVersionName = appVersionName,
                                accounts = YunleContainer.accounts,
                                onAppearanceChange = YunleContainer.preferences::setAppearance,
                                onShowRecentChange = YunleContainer.preferences::setShowRecent,
                                onDockVisibleChange = YunleContainer.homeLibrary::setDockVisible,
                                onScreenshotFeedbackChange = YunleContainer.preferences::setScreenshotFeedbackEnabled,
                                onSyncNow = { YunleContainer.homeSync.synchronize() },
                                onSyncEnabledChange = YunleContainer.homeLibrary::setSyncEnabled,
                                onAutoSyncEnabledChange = YunleContainer.homeLibrary::setAutoSyncEnabled,
                                onResolveSyncConflict = { resolution ->
                                    YunleContainer.homeSync.resolve(resolution, homeSyncPhase)
                                },
                                onOpenHomeBackups = { showHomeBackups = true },
                                onOpenLegacyMigration = { showLegacyMigration = true },
                                onOpenMyWorkshops = { showMyWorkshops = true },
                                onOpenWorkshopLookup = { showWorkshopLookup = true },
                                onOpenWallet = { showWallet = true },
                                onOpenMyApplications = { showMyApplications = true },
                                onOpenAssistant = { showAssistant = true },
                                onOpenFriends = { showFriends = true },
                                gameBackConfirmEnabled = gameBackConfirmEnabled,
                                onGameBackConfirmChange = YunleContainer.preferences::setGameBackConfirmEnabled,
                                onOpenAppCache = { showAppCacheSettings = true },
                                onOpenSupportCenter = { showSupportCenter = true },
                                onOpenHelpAndDiagnostics = { showHelpAndDiagnostics = true },
                                onClearRecent = YunleContainer.homeLibrary::clearRecent,
                                onWithdrawPrivacyConsent = ::withdrawPrivacyConsent,
                                blockedUserCount = blockedUsers.size,
                                onClearCommunityBlocks = YunleContainer.preferences::clearCommunityBlocks,
                                onOpenUrl = { url -> openInCustomTab(this@MainActivity, Uri.parse(url)) },
                            )
                        }
                    }

                    recoveringApp?.let { targetApp ->
                        WebProfileRecoverySheet(
                            app = targetApp,
                            accounts = YunleContainer.accounts,
                            webProfiles = YunleContainer.webProfiles,
                            onCloseRuntime = { HostSession.closeAll() },
                            onDismiss = { recoveringApp = null },
                        )
                    }

                    if (showHomeBackups) {
                        HomeBackupsSheet(
                            accounts = YunleContainer.accounts,
                            homeLibrary = YunleContainer.homeLibrary,
                            onDismiss = { showHomeBackups = false },
                        )
                    }

                    if (showLegacyMigration) {
                        LegacyMigrationSheet(
                            store = YunleContainer.legacyImportStore,
                            accounts = YunleContainer.accounts,
                            library = YunleContainer.homeLibrary,
                            onDismiss = { showLegacyMigration = false },
                        )
                    }

                    if (showMyWorkshops) {
                        MyWorkshopsSheet(
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.workshopService,
                            onOpenWorkshop = { workshopId ->
                                showMyWorkshops = false
                                activePublicWorkshopId = workshopId
                            },
                            onDismiss = { showMyWorkshops = false },
                        )
                    }

                    if (showWorkshopLookup) {
                        WorkshopLookupDialog(
                            onOpenWorkshop = { workshopId ->
                                showWorkshopLookup = false
                                activePublicWorkshopId = workshopId
                            },
                            onDismiss = { showWorkshopLookup = false },
                        )
                    }

                    if (showWorkspacePicker) {
                        HomeWorkspacePickerSheet(
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.workshopService,
                            activeWorkshopId = activeWorkspaceId,
                            onSelectPersonal = {
                                activeWorkspaceId = null
                                activeWorkspaceName = null
                                activeWorkshopApps = null
                                showWorkspacePicker = false
                            },
                            onSelectWorkshop = { workshop, page ->
                                activeWorkspaceId = workshop.id
                                activeWorkspaceName = workshop.name
                                activeWorkshopApps = page.apps
                                showWorkspacePicker = false
                            },
                            onDismiss = { showWorkspacePicker = false },
                        )
                    }

                    if (showScanOrLink) {
                        QRScannerSheet(
                            onDestination = ::handleNativeDestination,
                            onWorkshopCode = { code -> activePublicWorkshopId = code },
                            onOpenWebUrl = { url -> openInCustomTab(this@MainActivity, url.toUri()) },
                            onDismiss = { showScanOrLink = false },
                        )
                    }

                    activePublicWorkshopId?.let { workshopId ->
                        PublicWorkshopSheet(
                            workshopId = workshopId,
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.workshopService,
                            isBlocked = "workshop:$workshopId" in blockedUsers,
                            appIsVisible = ::appIsVisible,
                            onBlockWorkshop = { YunleContainer.preferences.blockCommunityUser("workshop:$workshopId") },
                            onReportWorkshop = { description ->
                                activePublicWorkshopId = null
                                openSupportReport(description)
                            },
                            onLaunchApp = ::openApplication,
                            onSelectAppDetail = ::openTransientAppDetail,
                            onNavigateToMe = {
                                activePublicWorkshopId = null
                                selectedTab = AppTab.ME
                            },
                            onDismiss = { activePublicWorkshopId = null },
                        )
                    }

                    activeDeveloperLogin?.takeUnless { "developer:$it" in blockedUsers }?.let { login ->
                        DeveloperApplicationsSheet(
                            login = login,
                            service = YunleContainer.developerProfileService,
                            onLaunchApp = ::openApplication,
                            onSelectAppDetail = ::openTransientAppDetail,
                            onDismiss = { activeDeveloperLogin = null },
                        )
                    }

                    reviewsApp?.let { targetApp ->
                        ApplicationReviewsSheet(
                            app = targetApp,
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.communityService,
                            blockedUsers = blockedUsers,
                            onBlockUser = { key ->
                                YunleContainer.preferences.blockCommunityUser(key)
                                if (key.startsWith("developer:")) {
                                    (unfilteredUiState.feed as? CatalogFeedState.Loaded)?.apps.orEmpty()
                                        .filter { !it.isOfficial && "developer:${it.ownerLogin}" == key }
                                        .forEach { app -> HostSession.closeSession(app.id) }
                                    activeDeveloperLogin = null
                                }
                            },
                            onReportUser = { description ->
                                reviewsApp = null
                                openSupportReport(description)
                            },
                            onNavigateToMe = {
                                reviewsApp = null
                                selectedTab = AppTab.ME
                            },
                            onOpenMyReports = {
                                reviewsApp = null
                                showMyReports = true
                            },
                            onDismiss = { reviewsApp = null },
                        )
                    }

                    if (showMyReports) {
                        MyReportsSheet(
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.communityService,
                            onNavigateToMe = {
                                showMyReports = false
                                selectedTab = AppTab.ME
                            },
                            onDismiss = { showMyReports = false },
                        )
                    }

                    acquiringApp?.let { targetApp ->
                        ApplicationAcquisitionSheet(
                            app = targetApp,
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.acquisitionService,
                            onLaunchAuthorized = ::openApplication,
                            onNavigateToMe = {
                                acquiringApp = null
                                selectedTab = AppTab.ME
                            },
                            onOpenWallet = {
                                acquiringApp = null
                                showWallet = true
                            },
                            onDismiss = { acquiringApp = null },
                        )
                    }

                    sharingApp?.let { targetApp ->
                        ApplicationShareSheet(
                            app = targetApp,
                            onDismiss = { sharingApp = null },
                        )
                    }

                    if (showShareCatalog) {
                        ApplicationShareCatalogSheet(
                            apps = (uiState.feed as? CatalogFeedState.Loaded)?.apps.orEmpty(),
                            onDismiss = { showShareCatalog = false },
                        )
                    }

                    if (showFriends) {
                        FriendDirectorySheet(
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.roomInviteService,
                            recentPlaymates = YunleContainer.recentPlaymatesStore,
                            nativeGames = nativeGames,
                            onJoinRoom = ::openGameRoom,
                            onOpenProfile = { id -> activeUserProfileId = id },
                            onNavigateToMe = {
                                showFriends = false
                                selectedTab = AppTab.ME
                            },
                            onDismiss = { showFriends = false },
                        )
                    }

                    activeUserProfileId?.let { targetUserId ->
                        SocialProfileSheet(
                            identifier = targetUserId,
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.roomInviteService,
                            onNavigateToMe = {
                                activeUserProfileId = null
                                selectedTab = AppTab.ME
                            },
                            onDismiss = { activeUserProfileId = null },
                        )
                    }

                    if (showCreateRoom) {
                        NativeRoomCreationSheet(
                            games = nativeGames,
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.roomCreationService,
                            initialGameId = createRoomInitialGameId,
                            onRoomCreated = { intent ->
                                openGameRoom(intent)
                                scope.launch { refreshRecentRooms() }
                            },
                            onNavigateToMe = {
                                showCreateRoom = false
                                createRoomInitialGameId = null
                                selectedTab = AppTab.ME
                            },
                            onDismiss = {
                                showCreateRoom = false
                                createRoomInitialGameId = null
                            },
                        )
                    }

                    if (showJoinRoom) {
                        JoinRoomByCodeDialog(
                            onJoinRoom = ::openGameRoom,
                            onDismiss = { showJoinRoom = false },
                        )
                    }

                    sharingRoom?.let { (room, gameName) ->
                        RoomShareSheet(
                            room = room,
                            gameName = gameName,
                            accounts = YunleContainer.accounts,
                            roomInviteService = YunleContainer.roomInviteService,
                            onDismiss = { sharingRoom = null },
                        )
                    }

                    if (showGameResources) {
                        val playProfileKey = remember(accountOverview.activeID) {
                            YunleContainer.selectWebProfile("play", "https://play.yunle.fun/").profileName
                        }
                        NativeGameResourcesSheet(
                            games = nativeGames,
                            profileKey = playProfileKey,
                            cacheStore = YunleContainer.gameResourceCache,
                            onStartLanHost = ::openChaosLanHost,
                            onDismiss = { showGameResources = false },
                        )
                    }

                    if (showAppCacheSettings) {
                        val loadedApps = (uiState.feed as? CatalogFeedState.Loaded)?.apps.orEmpty()
                        ApplicationCacheSettingsSheet(
                            catalogApps = loadedApps,
                            cacheStore = YunleContainer.applicationCacheStore,
                            onDismiss = { showAppCacheSettings = false },
                        )
                    }

                    if (showAssistant) {
                        val loadedApps = (uiState.feed as? CatalogFeedState.Loaded)?.apps.orEmpty()
                        val installedIds = remember(homeSnapshot, loadedApps) {
                            val raw = homeSnapshot.installedIds.toSet() + homeSnapshot.dockIds.toSet()
                            raw + loadedApps.filter { homeSnapshot.contains(it) }.map { it.id }
                        }
                        AssistantModalSheet(
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.assistantService,
                            historyStore = YunleContainer.assistantHistoryStore,
                            catalogApps = loadedApps,
                            homeInstalledIds = installedIds,
                            onLaunchApp = ::openApplication,
                            onToggleHome = { app ->
                                if (YunleContainer.homeLibrary.contains(app)) {
                                    YunleContainer.homeLibrary.remove(app)
                                } else {
                                    YunleContainer.homeLibrary.add(app)
                                }
                            },
                            onSelectAppDetail = ::openTransientAppDetail,
                            onOpenWallet = { showWallet = true },
                            onReportResponse = { description ->
                                showAssistant = false
                                openSupportReport(description)
                            },
                            onNavigateToMe = {
                                showAssistant = false
                                selectedTab = AppTab.ME
                            },
                            onDismiss = { showAssistant = false },
                        )
                    }

                    if (showWallet) {
                        val billingProvider = remember {
                            if (BuildConfig.EXTERNAL_DIGITAL_PURCHASES_ENABLED) {
                                OnlineWebBillingProvider(YunleContainer.purchaseJournal) { url ->
                                    openInCustomTab(this@MainActivity, Uri.parse(url))
                                }
                            } else {
                                null
                            }
                        }
                        WalletModalSheet(
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.walletService,
                            billingProvider = billingProvider,
                            onNavigateToMe = {
                                showWallet = false
                                selectedTab = AppTab.ME
                            },
                            onDismiss = { showWallet = false },
                        )
                    }

                    if (showMyApplications) {
                        MyApplicationsSheet(
                            accounts = YunleContainer.accounts,
                            service = YunleContainer.publishingService,
                            draftVault = YunleContainer.draftVault,
                            onLaunchPreview = ::openApplication,
                            onNavigateToMe = {
                                showMyApplications = false
                                selectedTab = AppTab.ME
                            },
                            onDismiss = { showMyApplications = false },
                        )
                    }

                    if (showSupportCenter) {
                        SupportCenterSheet(
                            accounts = YunleContainer.accounts,
                            supportService = YunleContainer.supportService,
                            communityService = YunleContainer.communityService,
                            ticketService = YunleContainer.supportTicketClient,
                            shareHistory = YunleContainer.sharedFeedbackHistory,
                            appVersionName = appVersionName,
                            appVersionCode = appVersionCode,
                            diagnosticLogs = YunleContainer.diagnosticLogStore,
                            initialDestination = supportInitialDestination,
                            initialProduct = supportInitialProduct,
                            initialTicketId = supportInitialTicketId,
                            initialDescription = supportDraft,
                            onOpenUrl = { url -> openInCustomTab(this@MainActivity, Uri.parse(url)) },
                            onNavigateToMe = {
                                showSupportCenter = false
                                supportDraft = ""
                                supportInitialTicketId = null
                                selectedTab = AppTab.ME
                            },
                            onDismiss = {
                                showSupportCenter = false
                                supportDraft = ""
                                supportInitialTicketId = null
                            },
                        )
                    }

                    if (showHistory || showSearch) {
                        fun closeLookup() {
                            showSearch = false
                            showHistory = false
                        }
                        val apps = (homeSnapshot.applications + homeSnapshot.dockApplications +
                            homeSnapshot.recentApplications + (uiState.feed as? CatalogFeedState.Loaded)?.apps.orEmpty() + cachedIndex)
                            .filter(::appIsVisible).distinctBy { it.id }
                        HomeLookup(
                            if (showHistory) history else null, ::updateVisits, apps, nativeGames,
                            offline = uiState.feed == CatalogFeedState.Error,
                            open = { closeLookup(); openTransientAppDetail(it) },
                            developer = { closeLookup(); activeDeveloperLogin = it },
                            settings = { closeLookup(); openSyncSettingsInMe = true; selectedTab = AppTab.ME },
                            play = { closeLookup(); openNativeGame(it, it.availableModes.first()) },
                            dismiss = ::closeLookup,
                        )
                    }

                    if (showHelpAndDiagnostics) {
                        HelpAndDiagnosticsSheet(
                            accounts = YunleContainer.accounts,
                            logs = YunleContainer.diagnosticLogStore,
                            uploadStore = YunleContainer.diagnosticUploadStore,
                            screenshotFeedbackEnabled = screenshotFeedbackEnabled,
                            onScreenshotFeedbackChange = YunleContainer.preferences::setScreenshotFeedbackEnabled,
                            appVersionName = appVersionName,
                            appVersionCode = appVersionCode,
                            onOpenSupportCenter = {
                                supportInitialDestination = SupportDestination.COMPOSE
                                supportInitialTicketId = null
                                showSupportCenter = true
                            },
                            onSelectTab = { key ->
                                selectedTab = when (key) {
                                    "games" -> AppTab.GAMES
                                    "workshop" -> AppTab.WORKSHOP
                                    "me" -> AppTab.ME
                                    else -> AppTab.HOME
                                }
                            },
                            onOpenSettings = {
                                openSyncSettingsInMe = true
                                selectedTab = AppTab.ME
                            },
                            onOpenUrl = { url -> openInCustomTab(this@MainActivity, Uri.parse(url)) },
                            onNavigateToMe = {
                                showHelpAndDiagnostics = false
                                selectedTab = AppTab.ME
                            },
                            onDismiss = { showHelpAndDiagnostics = false },
                        )
                    }

                    if (showScreenshotBanner) {
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .statusBarsPadding()
                                .padding(horizontal = 16.dp, vertical = 12.dp),
                            contentAlignment = Alignment.TopCenter,
                        ) {
                            Surface(
                                shape = RoundedCornerShape(16.dp),
                                tonalElevation = 6.dp,
                                shadowElevation = 6.dp,
                                color = MaterialTheme.colorScheme.inverseSurface,
                                contentColor = MaterialTheme.colorScheme.inverseOnSurface,
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Text(
                                        text = "检测到截屏，需要提交反馈吗？",
                                        style = MaterialTheme.typography.bodyMedium,
                                        modifier = Modifier.weight(1f),
                                    )
                                    TextButton(
                                        onClick = {
                                            showScreenshotBanner = false
                                            showSupportCenter = true
                                        },
                                    ) {
                                        Text(
                                            text = "去反馈",
                                            color = MaterialTheme.colorScheme.inversePrimary,
                                        )
                                    }
                                    TextButton(onClick = { showScreenshotBanner = false }) {
                                        Text(
                                            text = "忽略",
                                            color = MaterialTheme.colorScheme.inverseOnSurface,
                                        )
                                    }
                                }
                            }
                        }
                    }

                    linkDialogDestination?.let { destination ->
                        IncomingDestinationDialog(
                            destination = destination,
                            onOpenWeb = { url ->
                                linkDialogDestination = null
                                openInCustomTab(this@MainActivity, Uri.parse(url))
                            },
                            onDismiss = { linkDialogDestination = null },
                        )
                    }
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        if (appStarted) startScreenCaptureDetection()
    }

    private fun startScreenCaptureDetection() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            registerScreenCaptureDetection()
        }
    }

    override fun onStop() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            unregisterScreenCaptureDetection()
        }
        super.onStop()
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun registerScreenCaptureDetection() {
        if (screenCaptureCallback != null) return
        val callback = ScreenCaptureCallback {
            if (!YunleContainer.preferences.screenshotFeedbackEnabled.value) return@ScreenCaptureCallback
            YunleContainer.diagnosticLogStore.record(
                DiagnosticLogLevel.INFO,
                "feedback.screenshot.detected",
            )
            showScreenshotBanner = true
        }
        screenCaptureCallback = callback
        runCatching { registerScreenCaptureCallback(ContextCompat.getMainExecutor(this), callback) }
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun unregisterScreenCaptureDetection() {
        val callback = screenCaptureCallback as? ScreenCaptureCallback ?: return
        screenCaptureCallback = null
        runCatching { unregisterScreenCaptureCallback(callback) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (appStarted) handleIncomingIntent(intent)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        val detailKey = intent?.getStringExtra(EXTRA_KEY)?.takeIf(CatalogApp::validKey)
        if (detailKey != null) {
            launchedFromApp = true
            externalDetailRequest = detailKey
            return
        }
        val rawData = intent?.dataString ?: return
        if (rawData == SearchWidget.SEARCH) {
            externalSearch = true
            return
        }
        NativeDeepLinkRouter.parse(rawData)?.let { destination ->
            pendingDestination = destination
        }
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= android.content.ComponentCallbacks2.TRIM_MEMORY_BACKGROUND) {
            BoundedHttpsImageLoader.trimMemory()
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean(KEY_LAUNCHED_FROM_APP, launchedFromApp)
        super.onSaveInstanceState(outState)
    }

    private fun withdrawPrivacyConsent(): Boolean {
        if (!AndroidPrivacyConsent.setAccepted(this, false)) return false
        // Cloud operations and WebView sessions can outlive an activity.
        finishAffinity()
        android.os.Process.killProcess(android.os.Process.myPid())
        return true
    }

    companion object {
        private const val EXTRA_KEY = "fun.yunle.apps.detail"
        private const val KEY_LAUNCHED_FROM_APP = "fun.yunle.apps.launched_from_app"

        internal fun detailIntent(context: Context, key: String): Intent =
            Intent(context, MainActivity::class.java).putExtra(EXTRA_KEY, key)
    }
}

private fun pushDetailRoute(backStack: NavBackStack<NavKey>, appId: String) {
    val top = backStack.lastOrNull()
    if (top is DetailRoute) {
        backStack[backStack.lastIndex] = DetailRoute(appId)
    } else {
        backStack.add(DetailRoute(appId))
    }
}

@Composable
private fun WorkshopTabContent(
    backStack: NavBackStack<NavKey>,
    showTwoPane: Boolean,
    uiState: CatalogUiState,
    homeInstalledIds: Set<String>,
    activeUser: AccountUser?,
    transientApps: Map<String, CatalogApp> = emptyMap(),
    viewModel: CatalogViewModel,
    onOpenAccount: () -> Unit,
    onResumeSession: () -> Unit,
    onLaunchApp: (CatalogApp) -> Unit,
    onToggleHome: (CatalogApp) -> Unit,
    onOpenWebDetails: (CatalogApp) -> Unit,
    onOpenAppData: ((CatalogApp) -> Unit)? = null,
    onOpenMyWorkshops: (() -> Unit)? = null,
    onOpenWorkshopLookup: (() -> Unit)? = null,
    onOpenScanOrLink: (() -> Unit)? = null,
    onOpenShareCatalog: (() -> Unit)? = null,
    onOpenAssistant: (() -> Unit)? = null,
    onOpenReviews: ((CatalogApp) -> Unit)? = null,
    onOpenDeveloper: ((String) -> Unit)? = null,
    onAcquireApp: ((CatalogApp) -> Unit)? = null,
    onShareApp: ((CatalogApp) -> Unit)? = null,
    onFinishActivity: () -> Unit,
) {
    Box(modifier = Modifier.fillMaxSize()) {
        val currentShowTwoPane by rememberUpdatedState(showTwoPane)
        val sceneStrategy = remember(showTwoPane) {
            ListDetailSceneStrategy(showTwoPane = showTwoPane)
        }
        val activeDetailIdState = remember(backStack) {
            derivedStateOf { (backStack.lastOrNull() as? DetailRoute)?.appId }
        }
        val hasCatalogEntryState = remember(backStack) {
            derivedStateOf { backStack.any { it is CatalogRoute } }
        }

        NavDisplay(
            backStack = backStack,
            onBack = {
                if (backStack.size > 1) {
                    backStack.removeAt(backStack.lastIndex)
                } else {
                    onFinishActivity()
                }
            },
            sceneStrategies = listOf(sceneStrategy),
            entryProvider = entryProvider {
                entry<CatalogRoute>(
                    metadata = CatalogPaneMetadata.listPane(),
                ) {
                    CatalogScreen(
                        uiState = uiState,
                        selectedAppId = if (currentShowTwoPane) activeDetailIdState.value else null,
                        initialListIndex = viewModel.savedListIndex,
                        initialListOffset = viewModel.savedListOffset,
                        homeInstalledIds = homeInstalledIds,
                        activeUser = activeUser,
                        onQueryChange = viewModel::updateQuery,
                        onCategoryChange = viewModel::updateCategory,
                        onToggleOfficial = viewModel::toggleOfficial,
                        onToggleSort = viewModel::toggleSort,
                        onResetFilters = viewModel::resetFilters,
                        onSaveScrollPosition = viewModel::saveListPosition,
                        onRetry = viewModel::retry,
                        onCancelLoad = viewModel::cancelLoad,
                        onOpenAccount = onOpenAccount,
                        onResumeSession = onResumeSession,
                        onSelectApp = { app -> pushDetailRoute(backStack, app.id) },
                        onLaunchApp = onLaunchApp,
                        onToggleHome = onToggleHome,
                        onOpenMyWorkshops = onOpenMyWorkshops,
                        onOpenWorkshopLookup = onOpenWorkshopLookup,
                        onOpenScanOrLink = onOpenScanOrLink,
                        onOpenShareCatalog = onOpenShareCatalog,
                        onOpenAssistant = onOpenAssistant,
                    )
                }
                entry<DetailRoute>(
                    metadata = CatalogPaneMetadata.detailPane(),
                ) { route ->
                    val fallbackApp = transientApps[route.appId]?.takeUnless { it.isUnavailable && uiState.feed is CatalogFeedState.Loaded }
                    val resolvedApp = uiState.findApp(route.appId) ?: fallbackApp
                    val appInHome = resolvedApp?.id?.let { homeInstalledIds.contains(it) } == true
                    DetailScreen(
                        appId = route.appId,
                        uiState = uiState,
                        showBackNavigation = !currentShowTwoPane || !hasCatalogEntryState.value,
                        isInHome = appInHome,
                        fallbackApp = fallbackApp,
                        onBack = {
                            if (backStack.size > 1) {
                                backStack.removeAt(backStack.lastIndex)
                            } else {
                                onFinishActivity()
                            }
                        },
                        onRetry = viewModel::retry,
                        onCancelLoad = viewModel::cancelLoad,
                        onResumeSession = onResumeSession,
                        onLaunchApp = onLaunchApp,
                        onToggleHome = onToggleHome,
                        onOpenWebDetails = onOpenWebDetails,
                        onOpenAppData = onOpenAppData,
                        onOpenReviews = onOpenReviews,
                        onOpenDeveloper = onOpenDeveloper,
                        onAcquireApp = onAcquireApp,
                        onShareApp = onShareApp,
                    )
                }
            },
        )
    }
}

@Composable
private fun IncomingDestinationDialog(
    destination: NativeDestination,
    onOpenWeb: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    when (destination) {
        is NativeDestination.Application -> Unit

        is NativeDestination.Workshop -> {
            AlertDialog(
                onDismissRequest = onDismiss,
                title = { Text("个人工坊 #${destination.id}") },
                text = { Text("原生个人工坊视图正在完善中，可先在浏览器中打开查看此工坊页面。") },
                confirmButton = {
                    Button(onClick = { onOpenWeb("https://apps.yunle.fun/w/${destination.id}") }) {
                        Text("在浏览器中打开")
                    }
                },
                dismissButton = {
                    TextButton(onClick = onDismiss) {
                        Text("关闭")
                    }
                },
            )
        }

        is NativeDestination.Developer -> {
            AlertDialog(
                onDismissRequest = onDismiss,
                title = { Text("开发者 @${destination.login}") },
                text = { Text("原生开发者主页正在完善中，可先在浏览器中查看作者公开作品。") },
                confirmButton = {
                    Button(onClick = { onOpenWeb("https://apps.yunle.fun/developer/${destination.login}") }) {
                        Text("在浏览器中打开")
                    }
                },
                dismissButton = {
                    TextButton(onClick = onDismiss) {
                        Text("关闭")
                    }
                },
            )
        }

        is NativeDestination.Support -> Unit
        is NativeDestination.UserProfile -> Unit
        is NativeDestination.GameRoom, is NativeDestination.Game -> Unit

    }
}

internal fun openInCustomTab(context: Context, uri: Uri) {
    if (isPlayCheckoutUrl(uri)) return
    runCatching { CustomTabsIntent.Builder().setShowTitle(true).build().launchUrl(context, uri) }
        .recoverCatching { context.startActivity(Intent(Intent.ACTION_VIEW, uri)) }
        .onFailure {
            android.widget.Toast.makeText(context, "无法打开浏览器", android.widget.Toast.LENGTH_SHORT).show()
        }
}

internal fun isPlayCheckoutUrl(uri: Uri): Boolean {
    if (BuildConfig.EXTERNAL_DIGITAL_PURCHASES_ENABLED) return false
    val scheme = uri.scheme?.lowercase()
    if (scheme == "alipay" || scheme == "alipays" || scheme == "wxp") return true
    val host = uri.host?.trimEnd('.')?.lowercase()
    if (scheme == "weixin" && host == "wap" && uri.path?.startsWith("/pay") == true) return true
    if (host != "www.yunle.fun" && host != "yunle.fun") return false
    val path = uri.path.orEmpty()
    return path == "/wallet" || path.startsWith("/wallet/") ||
        path == "/pricing" || path.startsWith("/pricing/") ||
        path == "/test/pay" || path.startsWith("/test/pay/")
}
