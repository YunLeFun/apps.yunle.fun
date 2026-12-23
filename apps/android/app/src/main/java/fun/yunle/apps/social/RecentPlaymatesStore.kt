package `fun`.yunle.apps.social

import `fun`.yunle.apps.games.NativeGame
import `fun`.yunle.apps.games.sha256Hex
import `fun`.yunle.apps.games.writeAtomicUtf8
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import java.io.File

/** Account-scoped recent playmates store persisted under noBackupFilesDir (max 30 unique entries). */
internal class RecentPlaymatesStore(
    private val directory: File,
) {
    private val lock = Any()
    private val _items = MutableStateFlow<List<Playmate>>(emptyList())
    val items: StateFlow<List<Playmate>> = _items.asStateFlow()

    @Volatile
    private var ownerUid: String? = null

    fun activate(uid: String?) {
        synchronized(lock) {
            if (uid == ownerUid) return
            ownerUid = uid
            _items.value = if (uid == null) emptyList() else readLocked(uid)
        }
    }

    fun add(list: List<Playmate>, forUid: String) {
        if (list.isEmpty()) return
        synchronized(lock) {
            if (forUid != ownerUid) return
            val seen = mutableSetOf(forUid)
            val merged = (list + _items.value).filter { playmate ->
                UserLink.valid(playmate.userId) &&
                    playmate.nickname.isNotEmpty() &&
                    playmate.nickname.length <= 128 &&
                    NativeGame.validIdentifier(playmate.gameId) &&
                    seen.add(playmate.userId)
            }.take(MAX_ITEMS)
            _items.value = merged
            writeLocked(forUid, merged)
        }
    }

    fun removeAccount(uid: String) {
        synchronized(lock) {
            fileFor(uid).delete()
            if (ownerUid == uid) {
                ownerUid = null
                _items.value = emptyList()
            }
        }
    }

    fun clear() {
        synchronized(lock) {
            val uid = ownerUid ?: return
            _items.value = emptyList()
            fileFor(uid).delete()
        }
    }

    private fun fileFor(uid: String): File {
        val key = sha256Hex(uid.toByteArray(Charsets.UTF_8))
        return File(directory, "$key.json")
    }

    private fun readLocked(uid: String): List<Playmate> = runCatching {
        val file = fileFor(uid)
        if (!file.isFile) return emptyList()
        val arr = JSONArray(file.readText(Charsets.UTF_8))
        Playmate.listFromJsonArray(arr).take(MAX_ITEMS)
    }.getOrDefault(emptyList())

    private fun writeLocked(uid: String, items: List<Playmate>) {
        val arr = JSONArray().apply { items.forEach { put(it.toJson()) } }
        runCatching { writeAtomicUtf8(fileFor(uid), arr.toString()) }
    }

    companion object {
        const val MAX_ITEMS = 30
    }
}
