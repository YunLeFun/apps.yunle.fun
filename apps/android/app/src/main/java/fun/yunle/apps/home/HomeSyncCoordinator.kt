package `fun`.yunle.apps.home

import `fun`.yunle.apps.CatalogApp
import `fun`.yunle.apps.account.AccountError
import `fun`.yunle.apps.account.AccountException
import `fun`.yunle.apps.account.AccountStore
import `fun`.yunle.apps.account.AuthorizedAccount
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.UUID

internal enum class HomeSyncResolution {
    DEVICE,
    CLOUD,
}

internal sealed class HomeSyncPhase {
    data object Idle : HomeSyncPhase()
    data object Syncing : HomeSyncPhase()
    data class Failed(val error: HomeSyncError, val message: String) : HomeSyncPhase()
    data class Conflict(val remote: RemoteHomeScreen, val mutationId: String, val identity: UUID) : HomeSyncPhase()
}

internal class HomeSyncCoordinator(
    private val service: HomeSyncServing,
    private val library: HomeLibrary,
    private val accounts: AccountStore,
    private val catalogProvider: () -> List<CatalogApp> = { emptyList() },
    private val debounceMillis: Long = DEFAULT_DEBOUNCE_MILLIS,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
) {
    private val _phase = MutableStateFlow<HomeSyncPhase>(HomeSyncPhase.Idle)
    val phase: StateFlow<HomeSyncPhase> = _phase.asStateFlow()

    private val syncMutex = Mutex()
    private val jobLock = Any()
    private var scheduledJob: Job? = null
    private var activeSyncJob: Job? = null

    private var syncEpoch = UUID.randomUUID()

    init {
        library.onSyncDisabled = ::identityChanged
        library.onUserChange = {
            schedule()
        }
    }

    fun identityChanged() {
        synchronized(jobLock) {
            syncEpoch = UUID.randomUUID()
            scheduledJob?.cancel()
            scheduledJob = null
            activeSyncJob?.cancel()
            activeSyncJob = null
            _phase.value = HomeSyncPhase.Idle
            if (accounts.user != null && library.snapshot.value.syncEnabled) {
                synchronize()
            }
        }
    }

    fun schedule() {
        synchronized(jobLock) {
            scheduledJob?.cancel()
            scheduledJob = null
            val snap = library.snapshot.value
            if (accounts.user == null || !snap.syncEnabled || !snap.autoSyncEnabled) {
                return
            }
            val expectedGeneration = accounts.identityGeneration.value
            val expectedAccountId = accounts.overview.value.activeID ?: return
            scheduledJob = scope.launch {
                delay(debounceMillis)
                if (accounts.identityGeneration.value != expectedGeneration ||
                    accounts.overview.value.activeID != expectedAccountId
                ) {
                    return@launch
                }
                synchronize()
            }
        }
    }

    fun recheck() {
        val snap = library.snapshot.value
        if (accounts.user == null || !snap.syncEnabled || !snap.autoSyncEnabled) return
        if (_phase.value is HomeSyncPhase.Conflict) return
        synchronize()
    }

    fun synchronize(): Job? {
        synchronized(jobLock) {
            scheduledJob?.cancel()
            scheduledJob = null
            val snap = library.snapshot.value
            val accountId = accounts.overview.value.activeID
            if (accounts.user == null || accountId == null || !snap.syncEnabled) {
                _phase.value = HomeSyncPhase.Idle
                return null
            }
            val expectedGeneration = accounts.identityGeneration.value
            val epoch = syncEpoch
            val job = scope.launch {
                syncMutex.withLock {
                    runSyncLocked(expectedGeneration, accountId, epoch)
                }
            }
            activeSyncJob = job
            return job
        }
    }

    fun resolve(resolution: HomeSyncResolution, compared: HomeSyncPhase = _phase.value): Job? {
        val choice = compared as? HomeSyncPhase.Conflict ?: return null
        if (_phase.value != choice || choice.identity != accounts.identityGeneration.value) return null
        val conflict = choice.remote
        val snapshot = library.snapshot.value
        if (!snapshot.syncEnabled) return null
        if (choice.mutationId != snapshot.mutationId) {
            _phase.value = choice.copy(mutationId = snapshot.mutationId)
            return null
        }
        val accountId = accounts.overview.value.activeID ?: return null
        val expectedGeneration = accounts.identityGeneration.value
        if (accounts.user == null) return null

        return when (resolution) {
            HomeSyncResolution.DEVICE -> {
                library.keepDevice(conflict, accountId)
                val error = library.storageError.value
                if (error == null) synchronize() else {
                    _phase.value = HomeSyncPhase.Failed(HomeSyncError.UNAVAILABLE, error)
                    null
                }
            }
            HomeSyncResolution.CLOUD -> {
                val saved = library.keepCloud(conflict, accountId, catalogProvider(), choice.mutationId)
                if (accounts.identityGeneration.value == expectedGeneration) {
                    _phase.value = if (saved) HomeSyncPhase.Idle else HomeSyncPhase.Failed(
                        HomeSyncError.UNAVAILABLE, "无法备份或替换本机云居，已保留原布局。请检查存储空间后重试。",
                    )
                }
                null
            }
        }
    }

    private suspend fun runSyncLocked(expectedGeneration: UUID, expectedAccountId: String, epoch: UUID) {
        if (!isCurrent(expectedGeneration, expectedAccountId, epoch)) return
        if (!library.snapshot.value.syncEnabled) {
            _phase.value = HomeSyncPhase.Idle
            return
        }
        _phase.value = HomeSyncPhase.Syncing

        try {
            while (isCurrent(expectedGeneration, expectedAccountId, epoch)) {
                val snap = library.snapshot.value
                if (!snap.syncEnabled) {
                    _phase.value = HomeSyncPhase.Idle
                    return
                }
                val pending = library.pendingWrite()
                if (pending != null) {
                    val (write, writeGeneration) = pending
                    val saved = authorized(expectedGeneration, expectedAccountId, epoch) { identity ->
                        service.save(write, identity)
                    }
                    if (!isCurrent(expectedGeneration, expectedAccountId, epoch)) return
                    library.acknowledge(saved, writeGeneration, expectedAccountId)
                    library.storageError.value?.let { message ->
                        _phase.value = HomeSyncPhase.Failed(HomeSyncError.UNAVAILABLE, message)
                        return
                    }
                    if (!library.snapshot.value.hasPendingChanges) {
                        _phase.value = HomeSyncPhase.Idle
                        return
                    }
                } else {
                    val remote = authorized(expectedGeneration, expectedAccountId, epoch) { identity ->
                        service.load(identity)
                    }
                    if (!isCurrent(expectedGeneration, expectedAccountId, epoch)) return
                    if (!library.snapshot.value.hasPendingChanges) {
                        library.adopt(remote, expectedAccountId, catalogProvider())
                        val error = library.storageError.value
                        _phase.value = if (error == null) HomeSyncPhase.Idle
                        else HomeSyncPhase.Failed(HomeSyncError.UNAVAILABLE, error)
                        return
                    }
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: HomeSyncException) {
            if (!isCurrent(expectedGeneration, expectedAccountId, epoch)) return
            _phase.value = if (e.error == HomeSyncError.CONFLICT && e.remoteConflict != null) {
                HomeSyncPhase.Conflict(e.remoteConflict, library.snapshot.value.mutationId, expectedGeneration)
            } else {
                HomeSyncPhase.Failed(e.error, e.error.userMessage)
            }
        } catch (e: AccountException) {
            if (!isCurrent(expectedGeneration, expectedAccountId, epoch)) return
            _phase.value = HomeSyncPhase.Failed(
                error = HomeSyncError.UNAUTHORIZED,
                message = AccountError.messageFor(e),
            )
        } catch (_: Throwable) {
            if (!isCurrent(expectedGeneration, expectedAccountId, epoch)) return
            _phase.value = HomeSyncPhase.Failed(
                error = HomeSyncError.UNAVAILABLE,
                message = HomeSyncError.UNAVAILABLE.userMessage,
            )
        }
    }

    private suspend fun <T> authorized(
        expectedGeneration: UUID,
        expectedAccountId: String,
        epoch: UUID,
        block: suspend (AuthorizedAccount) -> T,
    ): T {
        val identity = accounts.authorization(forceRefresh = false)
        if (!isCurrent(expectedGeneration, expectedAccountId, epoch) || identity.userID != expectedAccountId) {
            throw CancellationException("Identity changed")
        }
        return try {
            block(identity)
        } catch (e: HomeSyncException) {
            if (e.error != HomeSyncError.UNAUTHORIZED) throw e
            if (!isCurrent(expectedGeneration, expectedAccountId, epoch)) throw CancellationException("Sync stopped")
            val refreshed = accounts.authorization(forceRefresh = true)
            if (!isCurrent(expectedGeneration, expectedAccountId, epoch) || refreshed.userID != expectedAccountId) {
                throw CancellationException("Identity changed")
            }
            block(refreshed)
        }
    }

    private fun isCurrent(expectedGeneration: UUID, expectedAccountId: String, epoch: UUID): Boolean =
        epoch == syncEpoch && library.snapshot.value.syncEnabled &&
        accounts.identityGeneration.value == expectedGeneration &&
            accounts.overview.value.activeID == expectedAccountId &&
            accounts.user != null

    companion object {
        private const val DEFAULT_DEBOUNCE_MILLIS = 1_200L
    }
}
