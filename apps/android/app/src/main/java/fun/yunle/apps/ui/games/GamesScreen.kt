package `fun`.yunle.apps.ui.games

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import `fun`.yunle.apps.CatalogApp
import `fun`.yunle.apps.games.NativeGame
import `fun`.yunle.apps.games.NativeGameHistoryEntry
import `fun`.yunle.apps.games.NativeGameMode
import `fun`.yunle.apps.games.NativeGameRoomIntent
import `fun`.yunle.apps.games.NativePublicRoom
import `fun`.yunle.apps.games.NativeRecentRoom
import `fun`.yunle.apps.ui.catalog.AppIconBadge
import `fun`.yunle.apps.ui.catalog.CatalogFeedState
import `fun`.yunle.apps.ui.catalog.CatalogUiState
import `fun`.yunle.apps.ui.catalog.ResumeSessionBanner

private val DEFAULT_PLAY_HALL_APP = CatalogApp(
    id = "play",
    key = "play",
    name = "云乐坊游戏大厅",
    description = "与好友随时开局联机桌游、休闲对战与聚会小游戏。",
    author = "云乐坊",
    ownerLogin = "yunle",
    category = "游戏",
    emoji = "🎮",
    launchUrl = "https://play.yunle.fun",
    logo = null,
    themeColor = "#1F2937",
    trustedHosts = listOf("play.yunle.fun"),
    immersive = false,
)

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
internal fun GamesScreen(
    uiState: CatalogUiState,
    onResumeSession: () -> Unit,
    onLaunchGame: (CatalogApp) -> Unit,
    onSelectAppDetail: (CatalogApp) -> Unit,
    onRetry: () -> Unit,
    nativeGames: List<NativeGame> = emptyList(),
    recentHistory: List<NativeGameHistoryEntry> = emptyList(),
    publicRooms: List<NativePublicRoom> = emptyList(),
    isLoadingRooms: Boolean = false,
    roomsError: String? = null,
    recentRooms: List<NativeRecentRoom> = emptyList(),
    isLoadingRecentRooms: Boolean = false,
    recentRoomsError: String? = null,
    onLaunchNativeGame: (NativeGame, NativeGameMode) -> Unit = { _, _ -> },
    onJoinPublicRoom: (NativeGameRoomIntent) -> Unit = {},
    onShareRoom: (NativeGameRoomIntent, String) -> Unit = { _, _ -> },
    onRefreshRooms: () -> Unit = {},
    onRefreshRecentRooms: () -> Unit = {},
    onCreateRoom: () -> Unit = {},
    onJoinByCode: () -> Unit = {},
    onManageGameResources: () -> Unit = {},
    offlineReadyGameIds: Set<String> = emptySet(),
    onScanJoin: () -> Unit = {},
    onOpenFriends: () -> Unit = {},
    onOpenChaosParty: (NativeGame) -> Unit = {},
    onStartChaosLanHost: (NativeGame) -> Unit = {},
) {
    Scaffold(
        contentWindowInsets = WindowInsets.safeDrawing,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "寻乐",
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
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
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            uiState.minimizedAppName?.let { minimized ->
                ResumeSessionBanner(
                    appName = minimized,
                    onResume = onResumeSession,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                )
            }

            val loadedFeed = uiState.feed as? CatalogFeedState.Loaded
            val loadedApps = loadedFeed?.apps.orEmpty()
            val playApp = loadedApps.firstOrNull { it.key == "play" || it.id == "play" }
                ?: DEFAULT_PLAY_HALL_APP
            val gameApps = loadedApps.filter { app ->
                app.id != playApp.id && (
                    app.category.contains("游戏") ||
                        app.category.contains("娱乐") ||
                        app.name.contains("棋") ||
                        app.name.contains("游") ||
                        app.name.contains("杀") ||
                        app.name.contains("牌")
                    )
            }

            if (uiState.feed is CatalogFeedState.Loading && nativeGames.isEmpty()) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f),
                    contentAlignment = Alignment.Center,
                ) {
                    CircularProgressIndicator()
                }
            } else {
                LazyColumn(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    item(key = "play_hall_hero") {
                        Surface(
                            shape = MaterialTheme.shapes.extraLarge,
                            color = MaterialTheme.colorScheme.primaryContainer,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(20.dp),
                                verticalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                                ) {
                                    AppIconBadge(app = playApp, size = 56.dp)
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = playApp.name,
                                            style = MaterialTheme.typography.titleLarge,
                                            fontWeight = FontWeight.Bold,
                                            color = MaterialTheme.colorScheme.onPrimaryContainer,
                                            modifier = Modifier.semantics { heading() },
                                        )
                                        Text(
                                            text = "公开房间 · 联机创建房间 · 单机快速开局",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onPrimaryContainer.copy(alpha = 0.8f),
                                        )
                                    }
                                }
                                Text(
                                    text = playApp.description.ifBlank { DEFAULT_PLAY_HALL_APP.description },
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onPrimaryContainer,
                                )
                                Button(
                                    onClick = { onLaunchGame(playApp) },
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .defaultMinSize(minHeight = 48.dp),
                                ) {
                                    Text("进入游戏大厅")
                                }
                            }
                        }
                    }

                    item(key = "room_actions_bar") {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            FilledTonalButton(onClick = onScanJoin) {
                                Text("扫码入房")
                            }
                            FilledTonalButton(onClick = onCreateRoom) {
                                Text("创建房间")
                            }
                            OutlinedButton(onClick = onOpenFriends) {
                                Text("好友")
                            }
                            OutlinedButton(onClick = onJoinByCode) {
                                Text("房间号加入")
                            }
                            OutlinedButton(onClick = onManageGameResources) {
                                Text("资源包")
                            }
                        }
                    }

                    if (recentRooms.isNotEmpty() || isLoadingRecentRooms) {
                        item(key = "recent_rooms_header") {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    text = "最近一起玩",
                                    style = MaterialTheme.typography.titleMedium,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.semantics { heading() },
                                )
                                TextButton(
                                    onClick = onRefreshRecentRooms,
                                    enabled = !isLoadingRecentRooms,
                                ) {
                                    Text(if (isLoadingRecentRooms) "同步中…" else "刷新")
                                }
                            }
                        }

                        if (recentRooms.isEmpty() && isLoadingRecentRooms) {
                            item(key = "recent_rooms_loading") {
                                Text(
                                    text = "正在同步最近房间与战绩…",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        } else {
                            items(items = recentRooms, key = { "recent_room:${it.roomId}" }) { room ->
                                RecentRoomCard(
                                    room = room,
                                    nativeGames = nativeGames,
                                    onRejoin = onJoinPublicRoom,
                                    onShare = onShareRoom,
                                )
                            }
                        }
                    } else if (recentRoomsError != null) {
                        item(key = "recent_rooms_error") {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    text = recentRoomsError,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.weight(1f),
                                )
                                TextButton(onClick = onRefreshRecentRooms) {
                                    Text("重试")
                                }
                            }
                        }
                    }

                    val recentPairs = recentHistory.mapNotNull { entry ->
                        val g = nativeGames.firstOrNull { it.gameId == entry.gameId } ?: return@mapNotNull null
                        val m = g.mode(entry.modeId)?.takeIf { g.isPlayable && it.available } ?: return@mapNotNull null
                        g to m
                    }
                    if (recentPairs.isNotEmpty()) {
                        item(key = "recent_games_section") {
                            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text(
                                    text = "最近游玩",
                                    style = MaterialTheme.typography.titleMedium,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.semantics { heading() },
                                )
                                FlowRow(
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    recentPairs.forEach { (g, m) ->
                                        FilledTonalButton(onClick = { onLaunchNativeGame(g, m) }) {
                                            Text("${g.name} · ${m.title}")
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if (nativeGames.isNotEmpty()) {
                        item(key = "native_games_header") {
                            Spacer(modifier = Modifier.height(2.dp))
                            Text(
                                text = "原生直玩游戏 · ${nativeGames.size}",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.semantics { heading() },
                            )
                        }
                        items(items = nativeGames, key = { "native:${it.gameId}" }) { game ->
                            Surface(
                                shape = MaterialTheme.shapes.large,
                                color = MaterialTheme.colorScheme.surfaceContainerLow,
                                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Column(
                                    modifier = Modifier.padding(14.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Row(
                                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            modifier = Modifier.weight(1f),
                                        ) {
                                            Text(
                                                text = game.name,
                                                style = MaterialTheme.typography.titleMedium,
                                                fontWeight = FontWeight.SemiBold,
                                            )
                                            if (game.gameId in offlineReadyGameIds) {
                                                Surface(
                                                    shape = CircleShape,
                                                    color = MaterialTheme.colorScheme.primaryContainer,
                                                ) {
                                                    Text(
                                                        text = "离线可玩",
                                                        style = MaterialTheme.typography.labelSmall,
                                                        color = MaterialTheme.colorScheme.onPrimaryContainer,
                                                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                                                    )
                                                }
                                            }
                                        }
                                        game.players?.let { players ->
                                            Text(
                                                text = players.label,
                                                style = MaterialTheme.typography.labelMedium,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            )
                                        }
                                    }
                                    if (game.description.isNotBlank()) {
                                        Text(
                                            text = game.description,
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                    FlowRow(
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        verticalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        if (game.gameId == "chaos-athletics" && game.isPlayable) {
                                            Button(onClick = { onStartChaosLanHost(game) }) {
                                                Text("扫码大屏")
                                            }
                                            FilledTonalButton(onClick = { onOpenChaosParty(game) }) {
                                                Text("同屏派对")
                                            }
                                        }
                                        game.availableModes.forEach { mode ->
                                            if (game.gameId == "chaos-athletics") {
                                                OutlinedButton(
                                                    onClick = { onLaunchNativeGame(game, mode) },
                                                ) {
                                                    Text(mode.title)
                                                }
                                            } else {
                                                FilledTonalButton(
                                                    onClick = { onLaunchNativeGame(game, mode) },
                                                ) {
                                                    Text(mode.title)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    item(key = "public_rooms_header") {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = "公开房间 (${publicRooms.size})",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.semantics { heading() },
                            )
                            TextButton(
                                onClick = onRefreshRooms,
                                enabled = !isLoadingRooms,
                            ) {
                                Text(if (isLoadingRooms) "刷新中…" else "刷新")
                            }
                        }
                    }

                    if (roomsError != null) {
                        item(key = "public_rooms_error") {
                            Surface(
                                shape = MaterialTheme.shapes.medium,
                                color = MaterialTheme.colorScheme.surfaceContainerLow,
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(12.dp),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        text = roomsError,
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.weight(1f),
                                    )
                                    TextButton(onClick = onRefreshRooms) {
                                        Text("重试")
                                    }
                                }
                            }
                        }
                    } else if (publicRooms.isEmpty() && !isLoadingRooms) {
                        item(key = "public_rooms_empty") {
                            Text(
                                text = "当前暂无等待中的公开房间，你可以自己创建一个房间或凭房间号加入。",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    } else {
                        items(items = publicRooms, key = { "room:${it.inviteCode}" }) { room ->
                            PublicRoomCard(
                                room = room,
                                nativeGames = nativeGames,
                                onJoin = { onJoinPublicRoom(room.intent()) },
                            )
                        }
                    }

                    if (uiState.feed is CatalogFeedState.Error) {
                        item(key = "catalog_games_retry") {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    text = "工坊游戏目录离线",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                TextButton(onClick = onRetry) { Text("重试目录") }
                            }
                        }
                    } else if (gameApps.isNotEmpty()) {
                        item(key = "games_section_header") {
                            Spacer(modifier = Modifier.height(4.dp))
                            Text(
                                text = "精选休闲与桌游 · ${gameApps.size}",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurface,
                                modifier = Modifier.semantics { heading() },
                            )
                        }
                        items(items = gameApps, key = CatalogApp::id) { app ->
                            Surface(
                                onClick = { onSelectAppDetail(app) },
                                shape = MaterialTheme.shapes.large,
                                color = MaterialTheme.colorScheme.surfaceContainerLow,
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
                                    AppIconBadge(app = app, size = 48.dp)
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = app.name,
                                            style = MaterialTheme.typography.titleMedium,
                                            fontWeight = FontWeight.SemiBold,
                                            color = MaterialTheme.colorScheme.onSurface,
                                        )
                                        Text(
                                            text = app.description.ifBlank { "${app.author} · ${app.category}" },
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                    if (app.launchUrl != null) {
                                        FilledTonalButton(
                                            onClick = { onLaunchGame(app) },
                                            modifier = Modifier.defaultMinSize(minHeight = 40.dp),
                                        ) {
                                            Text("开玩")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SeatOccupancyDots(
    occupied: Int,
    capacity: Int,
    activeColor: Color,
) {
    val total = capacity.coerceIn(1, 8)
    val filled = occupied.coerceIn(0, total)
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        repeat(total) { index ->
            Box(
                modifier = Modifier
                    .size(7.dp)
                    .clip(CircleShape)
                    .background(if (index < filled) activeColor else Color.Transparent)
                    .border(
                        width = 1.dp,
                        color = if (index < filled) activeColor else MaterialTheme.colorScheme.outline.copy(alpha = 0.55f),
                        shape = CircleShape,
                    ),
            )
        }
    }
}

@Composable
private fun RoomStatusPill(
    label: String,
    isPlaying: Boolean,
    isExpired: Boolean = false,
) {
    val container = when {
        isPlaying -> Color(0xFF16A34A).copy(alpha = 0.14f)
        isExpired -> MaterialTheme.colorScheme.surfaceContainerHighest
        else -> MaterialTheme.colorScheme.primary.copy(alpha = 0.12f)
    }
    val content = when {
        isPlaying -> Color(0xFF15803D)
        isExpired -> MaterialTheme.colorScheme.onSurfaceVariant
        else -> MaterialTheme.colorScheme.primary
    }
    Surface(shape = CircleShape, color = container) {
        Row(
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (isPlaying) {
                Box(
                    modifier = Modifier
                        .size(6.dp)
                        .clip(CircleShape)
                        .background(content),
                )
            }
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall,
                fontWeight = FontWeight.SemiBold,
                color = content,
            )
        }
    }
}

@Composable
private fun PublicRoomCard(
    room: NativePublicRoom,
    nativeGames: List<NativeGame>,
    onJoin: () -> Unit,
) {
    val isPlaying = room.isSpectating
    val accent = if (isPlaying) Color(0xFF16A34A) else MaterialTheme.colorScheme.primary
    Surface(
        shape = MaterialTheme.shapes.large,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = room.gameName(nativeGames),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    RoomStatusPill(label = room.status.label, isPlaying = isPlaying)
                }
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    SeatOccupancyDots(occupied = room.memberCount, capacity = room.capacity, activeColor = accent)
                    Text(
                        text = "${room.memberCount}/${room.capacity} 人 · #${room.inviteCode}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            FilledTonalButton(onClick = onJoin) {
                Text(room.actionTitle)
            }
        }
    }
}

@Composable
private fun RecentRoomCard(
    room: NativeRecentRoom,
    nativeGames: List<NativeGame>,
    onRejoin: (NativeGameRoomIntent) -> Unit,
    onShare: (NativeGameRoomIntent, String) -> Unit,
) {
    val intent = room.rejoinIntent()
    val isPlaying = room.status == NativeRecentRoom.Status.PLAYING
    val isExpired = room.status == NativeRecentRoom.Status.EXPIRED
    val accent = if (isPlaying) Color(0xFF16A34A) else MaterialTheme.colorScheme.primary
    val metaParts = buildList {
        val rel = room.relativeTimeText()
        if (rel.isNotEmpty()) add(rel)
        if (room.totalGames > 0) add("已玩 ${room.totalGames} 局")
        room.inviteCode?.let { add("#$it") }
    }.joinToString(" · ")

    Surface(
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.Top,
            ) {
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = room.gameName(nativeGames),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (metaParts.isNotEmpty()) {
                        Text(
                            text = metaParts,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                RoomStatusPill(label = room.status.label, isPlaying = isPlaying, isExpired = isExpired)
            }

            if (room.players.isNotEmpty()) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    val visible = room.players.take(4)
                    visible.forEach { player ->
                        Box(contentAlignment = Alignment.BottomEnd) {
                            Box(
                                modifier = Modifier
                                    .size(26.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(MaterialTheme.colorScheme.primaryContainer),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    text = player.displayName.trim().firstOrNull()?.toString() ?: "云",
                                    style = MaterialTheme.typography.labelSmall,
                                    fontWeight = FontWeight.Bold,
                                    color = MaterialTheme.colorScheme.onPrimaryContainer,
                                )
                            }
                            if (player.online) {
                                Box(
                                    modifier = Modifier
                                        .size(8.dp)
                                        .clip(CircleShape)
                                        .background(Color(0xFF16A34A))
                                        .border(1.dp, MaterialTheme.colorScheme.surfaceContainerLow, CircleShape),
                                )
                            }
                        }
                    }
                    val namesText = visible.joinToString("、") { it.displayName } +
                        if (room.players.size > visible.size) " 等 ${room.players.size} 人" else ""
                    Text(
                        text = namesText,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            room.latestResultSummary?.let { summary ->
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerHighest.copy(alpha = 0.65f),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = "🏆 $summary",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    SeatOccupancyDots(occupied = room.memberCount, capacity = room.capacity, activeColor = accent)
                    Text(
                        text = "${room.memberCount}/${room.capacity} 人",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (intent != null) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = { onShare(intent, room.gameName(nativeGames)) }) {
                            Text("邀请")
                        }
                        FilledTonalButton(onClick = { onRejoin(intent) }) {
                            Text(room.actionTitle)
                        }
                    }
                } else {
                    Text(
                        text = "已结束",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}
