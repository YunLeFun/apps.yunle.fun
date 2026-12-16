package `fun`.yunle.apps.ui.home

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.unit.dp
import `fun`.yunle.apps.CatalogApp
import `fun`.yunle.apps.games.NativeGame
import `fun`.yunle.apps.home.BrowsingHistory

@Composable
internal fun HomeLookup(
    history: BrowsingHistory?,
    update: (BrowsingHistory) -> Unit,
    apps: List<CatalogApp>,
    games: List<NativeGame>,
    offline: Boolean,
    open: (CatalogApp) -> Unit,
    developer: (String) -> Unit,
    settings: () -> Unit,
    play: (NativeGame) -> Unit,
    dismiss: () -> Unit,
) {
    var query by rememberSaveable { mutableStateOf("") }
    var confirm by rememberSaveable { mutableStateOf(false) }
    val focus = remember { FocusRequester() }
    val term = query.trim()
    val hits = remember(apps, term) { apps.filter { it.matches(term) } }
    val owners = remember(apps) { apps.mapNotNull { it.ownerLogin }.distinct() }
    val authors = remember(owners, term) { owners.filter { it.contains(term, true) } }
    val gameHits = remember(games, term) { games.filter { it.name.contains(term, true) && it.availableModes.isNotEmpty() } }
    val showSettings = "设置".contains(term)
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(if (history == null) "搜索" else "浏览历史") },
        text = {
            Column {
                if (history != null) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("暂停记录", Modifier.weight(1f))
                        Switch(history.paused, { update(history.copy(paused = it)) })
                    }
                } else {
                    OutlinedTextField(query, { query = it }, Modifier.focusRequester(focus),
                        label = { Text("应用、游戏、开发者、设置") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                        keyboardActions = KeyboardActions(onSearch = {
                            if (term.isNotEmpty()) when {
                                showSettings -> settings()
                                gameHits.isNotEmpty() -> play(gameHits.first())
                                hits.isNotEmpty() -> open(hits.first())
                                authors.isNotEmpty() -> developer(authors.first())
                            }
                        }),
                    )
                    LaunchedEffect(Unit) { focus.requestFocus() }
                }
                if (offline) Text("正在显示本机记录与已缓存的工坊目录。")
                LazyColumn(Modifier.heightIn(max = 440.dp)) {
                    if (history != null) {
                        if (history.ids.isEmpty()) item { Text("暂无浏览记录") }
                        items(history.ids, key = { it }) { id ->
                            val app = apps.firstOrNull { it.id == id }
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                TextButton({ app?.let(open) }, Modifier.weight(1f), enabled = app != null) {
                                    Text(app?.name ?: "应用暂不可用")
                                }
                                TextButton({ update(history.remove(id)) }) { Text("删除") }
                            }
                        }
                    } else {
                        if (showSettings) item { TextButton(settings) { Text("设置") } }
                        items(gameHits) { game ->
                            TextButton({ play(game) }) { Text("游戏 · " + game.name) }
                        }
                        items(hits) { app -> TextButton({ open(app) }) { Text(app.name) } }
                        items(authors) { login -> TextButton({ developer(login) }) { Text("开发者 · " + login) } }
                        if (!showSettings && hits.isEmpty() && authors.isEmpty() && gameHits.isEmpty())
                            item { Text("没有找到匹配内容") }
                    }
                }
            }
        },
        confirmButton = { TextButton(dismiss) { Text("关闭") } },
        dismissButton = {
            if (history != null && history.ids.isNotEmpty()) {
                TextButton({ confirm = true }) { Text("清空") }
            }
        },
    )
    if (confirm && history != null) AlertDialog(
        onDismissRequest = { confirm = false },
        title = { Text("清空当前身份的浏览历史？") },
        confirmButton = { TextButton({ update(history.clear()); confirm = false }) { Text("确认清空") } },
        dismissButton = { TextButton({ confirm = false }) { Text("取消") } },
    )
}
