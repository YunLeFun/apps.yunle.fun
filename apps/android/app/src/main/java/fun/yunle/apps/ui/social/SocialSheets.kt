package `fun`.yunle.apps.ui.social

import android.content.Intent
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.PrimaryTabRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import `fun`.yunle.apps.account.AccountStore
import `fun`.yunle.apps.games.NativeGame
import `fun`.yunle.apps.games.NativeGameRoomIntent
import `fun`.yunle.apps.social.FriendRelation
import `fun`.yunle.apps.social.Playmate
import `fun`.yunle.apps.social.PublicAccountProfile
import `fun`.yunle.apps.social.RecentPlaymatesStore
import `fun`.yunle.apps.social.RoomInviteException
import `fun`.yunle.apps.social.RoomInviteFriend
import `fun`.yunle.apps.social.RoomInviteMessage
import `fun`.yunle.apps.social.RoomInviteServing
import `fun`.yunle.apps.ui.account.AccountAvatar
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
internal fun SocialProfileSheet(
    identifier: String,
    accounts: AccountStore,
    service: RoomInviteServing,
    onNavigateToMe: () -> Unit,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val overview by accounts.overview.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var profile by remember(identifier) { mutableStateOf<PublicAccountProfile?>(null) }
    var relation by remember(identifier, overview.activeID) { mutableStateOf<FriendRelation?>(null) }
    var isLoading by remember(identifier) { mutableStateOf(true) }
    var isTogglingFollow by remember { mutableStateOf(false) }
    var errorMessage by remember(identifier) { mutableStateOf<String?>(null) }

    LaunchedEffect(identifier, overview.activeID) {
        isLoading = true
        errorMessage = null
        val loaded = runCatching { service.publicUser(identifier) }
        loaded.fold(
            onSuccess = { fetched ->
                profile = fetched
                if (fetched == null) {
                    errorMessage = "未找到该用户主页。"
                } else if (overview.activeUser?.isUsable == true && fetched.userId != overview.activeID) {
                    val rel = runCatching {
                        val identity = accounts.authorization(forceRefresh = false)
                        service.relation(fetched.userId, identity)
                    }.getOrNull()
                    relation = rel
                } else {
                    relation = null
                }
            },
            onFailure = {
                errorMessage = (it as? RoomInviteException)?.message ?: "暂时无法加载用户主页。"
            },
        )
        isLoading = false
    }

    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text(
                text = "用户主页",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.semantics { heading() },
            )

            when {
                isLoading -> {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 32.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        CircularProgressIndicator()
                    }
                }
                profile == null -> {
                    Text(
                        text = errorMessage ?: "未找到该用户。",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                else -> {
                    val current = profile!!
                    Surface(
                        shape = MaterialTheme.shapes.extraLarge,
                        color = MaterialTheme.colorScheme.surfaceContainerLow,
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(
                            modifier = Modifier.padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(14.dp),
                            ) {
                                AccountAvatar(user = current.toAccountUser(), size = 60.dp)
                                Column(modifier = Modifier.weight(1f)) {
                                    Row(
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Text(
                                            text = current.displayName,
                                            style = MaterialTheme.typography.titleLarge,
                                            fontWeight = FontWeight.Bold,
                                        )
                                        if (current.isMember == true) {
                                            Surface(
                                                shape = CircleShape,
                                                color = MaterialTheme.colorScheme.primaryContainer,
                                            ) {
                                                Text(
                                                    text = "会员",
                                                    style = MaterialTheme.typography.labelSmall,
                                                    color = MaterialTheme.colorScheme.onPrimaryContainer,
                                                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                                                )
                                            }
                                        }
                                    }
                                    current.login?.takeIf { it.isNotBlank() }?.let { login ->
                                        Text(
                                            text = "@$login",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                }
                            }

                            if (!current.description.isNullOrBlank()) {
                                Text(
                                    text = current.description,
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurface,
                                )
                            }

                            val followersVisible = current.hideFollowers != true && current.followersCount != null
                            val followingVisible = current.hideFollowing != true && current.followingCount != null
                            if (followersVisible || followingVisible) {
                                Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                                    if (followingVisible) {
                                        Text(
                                            text = "关注 ${current.followingCount}",
                                            style = MaterialTheme.typography.labelLarge,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                    if (followersVisible) {
                                        Text(
                                            text = "粉丝 ${current.followersCount}",
                                            style = MaterialTheme.typography.labelLarge,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                    if (relation?.isFriend == true) {
                                        Text(
                                            text = "互相关注",
                                            style = MaterialTheme.typography.labelLarge,
                                            color = MaterialTheme.colorScheme.primary,
                                        )
                                    }
                                }
                            }

                            val equipped = current.cloudAchievements?.equipped
                            val unlocked = current.cloudAchievements?.unlockedItems.orEmpty()
                            if (unlocked.isNotEmpty()) {
                                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                                Text(
                                    text = if (equipped != null) "云上成就 · 佩戴「${equipped.name}」" else "云上成就",
                                    style = MaterialTheme.typography.labelLarge,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                FlowRow(
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    verticalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    unlocked.take(8).forEach { achievement ->
                                        Surface(
                                            shape = CircleShape,
                                            color = if (achievement.id == equipped?.id) {
                                                MaterialTheme.colorScheme.primaryContainer
                                            } else {
                                                MaterialTheme.colorScheme.surfaceContainerHighest
                                            },
                                        ) {
                                            Text(
                                                text = achievement.name,
                                                style = MaterialTheme.typography.labelSmall,
                                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    errorMessage?.let { msg ->
                        Text(
                            text = msg,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }

                    val isSelf = overview.activeID != null && current.userId == overview.activeID
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        if (!isSelf) {
                            val isFollowing = relation?.isFollowing == true
                            if (overview.activeUser?.isUsable == true) {
                                Button(
                                    onClick = {
                                        if (isTogglingFollow) return@Button
                                        scope.launch {
                                            isTogglingFollow = true
                                            errorMessage = null
                                            val next = !isFollowing
                                            val res = runCatching {
                                                val identity = accounts.authorization(forceRefresh = false)
                                                service.setFollowing(next, current.userId, identity)
                                                next
                                            }
                                            res.fold(
                                                onSuccess = { updated ->
                                                    relation = FriendRelation(
                                                        isFollowing = updated,
                                                        isFollowedBy = relation?.isFollowedBy == true,
                                                    )
                                                },
                                                onFailure = {
                                                    errorMessage = (it as? RoomInviteException)?.message
                                                        ?: "操作失败，请稍后重试。"
                                                },
                                            )
                                            isTogglingFollow = false
                                        }
                                    },
                                    enabled = !isTogglingFollow,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    Text(if (isFollowing) "取消关注" else "关注")
                                }
                            } else {
                                Button(
                                    onClick = {
                                        onDismiss()
                                        onNavigateToMe()
                                    },
                                    modifier = Modifier.weight(1f),
                                ) {
                                    Text("登录后关注")
                                }
                            }
                        }
                        OutlinedButton(
                            onClick = {
                                val send = Intent(Intent.ACTION_SEND)
                                    .setType("text/plain")
                                    .putExtra(Intent.EXTRA_SUBJECT, current.displayName)
                                    .putExtra(Intent.EXTRA_TEXT, "${current.displayName} 的云乐坊主页\n${current.profileLink}")
                                context.startActivity(Intent.createChooser(send, "分享主页链接"))
                            },
                            modifier = Modifier.weight(1f),
                        ) {
                            Text("分享主页")
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun FriendDirectorySheet(
    accounts: AccountStore,
    service: RoomInviteServing,
    recentPlaymates: RecentPlaymatesStore,
    nativeGames: List<NativeGame>,
    onJoinRoom: (NativeGameRoomIntent) -> Unit,
    onOpenProfile: (String) -> Unit,
    onNavigateToMe: () -> Unit,
    onDismiss: () -> Unit,
) {
    val overview by accounts.overview.collectAsStateWithLifecycle()
    val playmates by recentPlaymates.items.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()

    var tabIndex by rememberSaveable { mutableIntStateOf(0) }
    var searchQuery by rememberSaveable { mutableStateOf("") }
    var friends by remember(overview.activeID) { mutableStateOf<List<RoomInviteFriend>>(emptyList()) }
    var friendsNextSkip by remember(overview.activeID) { mutableStateOf<Int?>(null) }
    var messages by remember(overview.activeID) { mutableStateOf<List<RoomInviteMessage>>(emptyList()) }
    var messagesNextSkip by remember(overview.activeID) { mutableStateOf<Int?>(null) }
    var isLoading by remember { mutableStateOf(false) }
    var errorMessage by remember(overview.activeID) { mutableStateOf<String?>(null) }
    var replyingId by remember { mutableStateOf<String?>(null) }

    suspend fun loadFriends(reset: Boolean) {
        if (overview.activeUser?.isUsable != true) return
        val skip = if (reset) 0 else (friendsNextSkip ?: return)
        isLoading = true
        errorMessage = null
        runCatching {
            val identity = accounts.authorization(forceRefresh = false)
            service.friends(skip = skip, identity = identity)
        }.fold(
            onSuccess = { page ->
                friends = if (reset) page.items else (friends + page.items).distinctBy { it.userId }
                friendsNextSkip = page.nextSkip
            },
            onFailure = { errorMessage = (it as? RoomInviteException)?.message ?: "加载好友列表失败。" },
        )
        isLoading = false
    }

    suspend fun loadMessages(reset: Boolean) {
        if (overview.activeUser?.isUsable != true) return
        val skip = if (reset) 0 else (messagesNextSkip ?: return)
        isLoading = true
        errorMessage = null
        runCatching {
            val identity = accounts.authorization(forceRefresh = false)
            service.messages(skip = skip, identity = identity)
        }.fold(
            onSuccess = { page ->
                messages = if (reset) page.items else (messages + page.items).distinctBy { it.id }
                messagesNextSkip = page.nextSkip
            },
            onFailure = { errorMessage = (it as? RoomInviteException)?.message ?: "加载邀请消息失败。" },
        )
        isLoading = false
    }

    LaunchedEffect(tabIndex, overview.activeID) {
        if (overview.activeUser?.isUsable != true) return@LaunchedEffect
        when (tabIndex) {
            0 -> if (friends.isEmpty()) loadFriends(reset = true)
            1 -> if (messages.isEmpty()) loadMessages(reset = true)
        }
    }

    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 8.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = "好友与游戏邀请",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.semantics { heading() },
            )

            if (overview.activeUser?.isUsable != true) {
                Text(
                    text = "登录后即可查看互关好友、最近一起玩的伙伴和房间邀请消息。",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Button(
                    onClick = {
                        onDismiss()
                        onNavigateToMe()
                    },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text("前往登录")
                }
                return@Column
            }

            PrimaryTabRow(selectedTabIndex = tabIndex) {
                Tab(selected = tabIndex == 0, onClick = { tabIndex = 0 }, text = { Text("好友") })
                Tab(selected = tabIndex == 1, onClick = { tabIndex = 1 }, text = { Text("邀请消息") })
                Tab(selected = tabIndex == 2, onClick = { tabIndex = 2 }, text = { Text("最近同玩") })
            }

            if (tabIndex != 1) {
                OutlinedTextField(
                    value = searchQuery,
                    onValueChange = { searchQuery = it },
                    placeholder = { Text("搜索昵称或用户名") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            errorMessage?.let { msg ->
                Text(msg, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
            }

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                when (tabIndex) {
                    0 -> {
                        val trimmed = searchQuery.trim()
                        val filtered = if (trimmed.isEmpty()) {
                            friends
                        } else {
                            friends.filter {
                                it.displayName.contains(trimmed, ignoreCase = true) ||
                                    it.login.orEmpty().contains(trimmed, ignoreCase = true)
                            }
                        }
                        if (isLoading && friends.isEmpty()) {
                            Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator(modifier = Modifier.size(28.dp))
                            }
                        } else if (filtered.isEmpty()) {
                            Text(
                                text = if (trimmed.isEmpty()) "暂无互关好友，可在用户主页互相关注后快速约玩。" else "没有匹配的好友。",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(vertical = 12.dp),
                            )
                        } else {
                            filtered.forEach { friend ->
                                FriendRow(
                                    friend = friend,
                                    onOpenProfile = { onOpenProfile(friend.login ?: friend.userId) },
                                    onJoinRoom = { code ->
                                        runCatching { NativeGameRoomIntent.parseInput(code) }.getOrNull()?.let { intent ->
                                            onDismiss()
                                            onJoinRoom(intent)
                                        }
                                    },
                                )
                            }
                            if (friendsNextSkip != null) {
                                TextButton(
                                    onClick = { scope.launch { loadFriends(reset = false) } },
                                    enabled = !isLoading,
                                    modifier = Modifier.fillMaxWidth(),
                                ) {
                                    Text(if (isLoading) "加载中…" else "加载更多")
                                }
                            }
                        }
                    }

                    1 -> {
                        if (isLoading && messages.isEmpty()) {
                            Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator(modifier = Modifier.size(28.dp))
                            }
                        } else if (messages.isEmpty()) {
                            Text(
                                text = "暂时没有收到游戏邀请。",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(vertical = 12.dp),
                            )
                        } else {
                            messages.forEach { msg ->
                                val gameName = msg.roomInviteGameId?.let { gid ->
                                    nativeGames.firstOrNull { it.gameId == gid }?.name
                                }
                                Surface(
                                    shape = MaterialTheme.shapes.large,
                                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                                    modifier = Modifier.fillMaxWidth(),
                                ) {
                                    Column(
                                        modifier = Modifier.padding(12.dp),
                                        verticalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        Text(
                                            text = if (msg.isLaterReply) {
                                                "${msg.actorNickname} 回复：稍后再玩"
                                            } else {
                                                "${msg.actorNickname} 邀请你一起玩${gameName?.let { "《$it》" }.orEmpty()}"
                                            },
                                            style = MaterialTheme.typography.titleSmall,
                                            fontWeight = FontWeight.SemiBold,
                                        )
                                        val inviteIntent = msg.intent
                                        if (!msg.isLaterReply && inviteIntent != null) {
                                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                                FilledTonalButton(
                                                    onClick = {
                                                        onDismiss()
                                                        onJoinRoom(inviteIntent)
                                                    },
                                                ) {
                                                    Text("加入房间 ${inviteIntent.inviteCode}")
                                                }
                                                if (!msg.hasRepliedLater) {
                                                    OutlinedButton(
                                                        onClick = {
                                                            scope.launch {
                                                                replyingId = msg.id
                                                                runCatching {
                                                                    val identity = accounts.authorization(forceRefresh = false)
                                                                    service.replyLater(msg.id, identity)
                                                                }.onSuccess {
                                                                    messages = messages.map {
                                                                        if (it.id == msg.id) it.copy(roomInviteReply = "later") else it
                                                                    }
                                                                }.onFailure {
                                                                    errorMessage = (it as? RoomInviteException)?.message
                                                                        ?: "回复失败，请稍后重试。"
                                                                }
                                                                replyingId = null
                                                            }
                                                        },
                                                        enabled = replyingId != msg.id,
                                                    ) {
                                                        Text("稍后再玩")
                                                    }
                                                } else {
                                                    Text(
                                                        text = "已回复稍后再玩",
                                                        style = MaterialTheme.typography.labelMedium,
                                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                        modifier = Modifier.align(Alignment.CenterVertically),
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            if (messagesNextSkip != null) {
                                TextButton(
                                    onClick = { scope.launch { loadMessages(reset = false) } },
                                    enabled = !isLoading,
                                    modifier = Modifier.fillMaxWidth(),
                                ) {
                                    Text(if (isLoading) "加载中…" else "加载更多")
                                }
                            }
                        }
                    }

                    2 -> {
                        val trimmed = searchQuery.trim()
                        val filtered = if (trimmed.isEmpty()) {
                            playmates
                        } else {
                            playmates.filter { it.displayName.contains(trimmed, ignoreCase = true) }
                        }
                        if (filtered.isEmpty()) {
                            Text(
                                text = "暂无最近一起玩的伙伴记录。",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(vertical = 12.dp),
                            )
                        } else {
                            filtered.forEach { mate ->
                                PlaymateRow(
                                    playmate = mate,
                                    gameName = nativeGames.firstOrNull { it.gameId == mate.gameId }?.name ?: mate.gameId,
                                    onOpenProfile = { onOpenProfile(mate.userId) },
                                )
                            }
                            TextButton(
                                onClick = { recentPlaymates.clear() },
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Text("清空最近同玩记录")
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun FriendRow(
    friend: RoomInviteFriend,
    onOpenProfile: () -> Unit,
    onJoinRoom: (String) -> Unit,
) {
    Surface(
        shape = MaterialTheme.shapes.large,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onOpenProfile),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            AccountAvatar(user = friend.toAccountUser(), size = 42.dp)
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = friend.displayName,
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val subtitle = when {
                    friend.playing == true && !friend.inviteCode.isNullOrBlank() -> "正在房间 ${friend.inviteCode}"
                    friend.playing == true -> "正在游戏中"
                    !friend.login.isNullOrBlank() -> "@${friend.login}"
                    else -> "互关好友"
                }
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = if (friend.playing == true) {
                        MaterialTheme.colorScheme.primary
                    } else {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    },
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            val code = friend.inviteCode?.takeIf { NativeGameRoomIntent.validCode(it) }
            if (friend.playing == true && code != null) {
                FilledTonalButton(onClick = { onJoinRoom(code) }) {
                    Text("加入")
                }
            }
        }
    }
}

@Composable
private fun PlaymateRow(
    playmate: Playmate,
    gameName: String,
    onOpenProfile: () -> Unit,
) {
    Surface(
        shape = MaterialTheme.shapes.large,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onOpenProfile),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            AccountAvatar(user = playmate.toAccountUser(), size = 40.dp)
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = playmate.displayName,
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = "最近一起玩：《$gameName》",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}
