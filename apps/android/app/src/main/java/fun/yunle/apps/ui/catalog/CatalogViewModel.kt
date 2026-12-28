package `fun`.yunle.apps.ui.catalog

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import `fun`.yunle.apps.CatalogApp
import `fun`.yunle.apps.CatalogDataSource
import `fun`.yunle.apps.CatalogRepository
import `fun`.yunle.apps.HostSession
import `fun`.yunle.apps.normalizeCatalogCategory
import java.text.Collator
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal sealed interface CatalogFeedState {
    data object Loading : CatalogFeedState
    data class Loaded(val apps: List<CatalogApp>) : CatalogFeedState
    data object Error : CatalogFeedState
    data object Cancelled : CatalogFeedState
}

internal data class CatalogUiState(
    val feed: CatalogFeedState = CatalogFeedState.Loading,
    val query: String = "",
    val selectedCategory: String = CatalogViewModel.CATEGORY_ALL,
    val officialOnly: Boolean = false,
    val sortByName: Boolean = false,
    val minimizedAppName: String? = null,
) {
    val hasFilters: Boolean
        get() = query.isNotBlank() || selectedCategory != CatalogViewModel.CATEGORY_ALL || officialOnly || sortByName

    private val apps get() = (feed as? CatalogFeedState.Loaded)?.apps.orEmpty()

    // Count before applying the category so users can switch out of a zero-result filter.
    private val matches by lazy {
        apps.filter { (!officialOnly || it.isOfficial) && it.matches(query) }
    }

    val categoryCounts by lazy {
        val counts = matches.groupingBy { it.browseCategory }.eachCount().toSortedMap()
        counts.putIfAbsent(selectedCategory, 0)
        counts.remove(CatalogViewModel.CATEGORY_ALL)
        linkedMapOf(CatalogViewModel.CATEGORY_ALL to matches.size) + counts
    }

    val filteredApps by lazy {
        val filtered = if (selectedCategory == CatalogViewModel.CATEGORY_ALL) matches
            else matches.filter { it.browseCategory == selectedCategory }
        if (sortByName) filtered.sortedWith(compareBy(Collator.getInstance()) { it.name }) else filtered
    }

    fun findApp(id: String): CatalogApp? = apps.singleOrNull { it.id == id }

    // Only public link input may be a market short name. A saved ID must never
    // resolve to a different app after a rename or a catalog refresh.
    fun resolvePublicLink(key: String): CatalogApp? {
        if (key.isBlank()) return null
        return findApp(key) ?: apps.singleOrNull { it.key != it.id && it.key.equals(key, ignoreCase = true) }
    }
}

internal class CatalogViewModel(
    private val savedStateHandle: SavedStateHandle,
    private val dataSource: CatalogDataSource,
    private val ioDispatcher: CoroutineDispatcher,
    minimizedAppFlow: StateFlow<String?>,
    private val scopeOverride: CoroutineScope? = null,
) : ViewModel() {

    @Suppress("unused")
    constructor(savedStateHandle: SavedStateHandle) : this(
        savedStateHandle = savedStateHandle,
        dataSource = CatalogDataSource { CatalogRepository.loadActive() },
        ioDispatcher = Dispatchers.IO,
        minimizedAppFlow = HostSession.minimizedAppName,
    )

    private val activeScope: CoroutineScope
        get() = scopeOverride ?: viewModelScope

    private val feedState = MutableStateFlow<CatalogFeedState>(CatalogFeedState.Loading)
    private val queryFlow = savedStateHandle.getStateFlow(KEY_QUERY, "")
    private val categoryFlow = savedStateHandle.getStateFlow(KEY_CATEGORY, CATEGORY_ALL)
    private val officialFlow = savedStateHandle.getStateFlow(KEY_OFFICIAL, false)
    private val sortFlow = savedStateHandle.getStateFlow(KEY_SORT, false)
    private var loadJob: Job? = null

    val uiState: StateFlow<CatalogUiState> = combine(
        feedState,
        queryFlow,
        combine(categoryFlow, officialFlow, sortFlow) { category, official, sort -> Triple(category, official, sort) },
        minimizedAppFlow,
    ) { feed, query, filters, minimizedName ->
        val (category, official, sort) = filters
        CatalogUiState(
            feed = feed,
            query = query,
            selectedCategory = normalizeCatalogCategory(category),
            officialOnly = official,
            sortByName = sort,
            minimizedAppName = minimizedName,
        )
    }.stateIn(
        scope = activeScope,
        started = SharingStarted.WhileSubscribed(5_000),
        initialValue = CatalogUiState(
            feed = feedState.value,
            query = queryFlow.value,
            selectedCategory = normalizeCatalogCategory(categoryFlow.value),
            officialOnly = officialFlow.value,
            sortByName = sortFlow.value,
            minimizedAppName = minimizedAppFlow.value,
        ),
    )

    val savedListIndex: Int
        get() = savedStateHandle.get<Int>(KEY_LIST_INDEX) ?: 0

    val savedListOffset: Int
        get() = savedStateHandle.get<Int>(KEY_LIST_OFFSET) ?: 0

    init {
        loadCatalog()
    }

    fun updateQuery(value: String) {
        if (savedStateHandle.get<String>(KEY_QUERY) == value) return
        savedStateHandle[KEY_QUERY] = value
        saveListPosition(0, 0)
    }

    fun updateCategory(value: String) {
        if (savedStateHandle.get<String>(KEY_CATEGORY) == value) return
        savedStateHandle[KEY_CATEGORY] = value
        saveListPosition(0, 0)
    }

    fun toggleOfficial() {
        savedStateHandle[KEY_OFFICIAL] = !officialFlow.value
        saveListPosition(0, 0)
    }

    fun toggleSort() {
        savedStateHandle[KEY_SORT] = !sortFlow.value
        saveListPosition(0, 0)
    }

    fun resetFilters() {
        updateQuery("")
        updateCategory(CATEGORY_ALL)
        savedStateHandle[KEY_OFFICIAL] = false
        savedStateHandle[KEY_SORT] = false
        saveListPosition(0, 0)
    }

    fun saveListPosition(index: Int, offset: Int) {
        savedStateHandle[KEY_LIST_INDEX] = index.coerceAtLeast(0)
        savedStateHandle[KEY_LIST_OFFSET] = offset.coerceAtLeast(0)
    }

    fun retry() {
        loadCatalog()
    }

    fun cancelLoad() {
        if (feedState.value != CatalogFeedState.Loading) return
        loadJob?.cancel()
        feedState.value = CatalogFeedState.Cancelled
    }

    private fun loadCatalog() {
        loadJob?.cancel()
        feedState.value = CatalogFeedState.Loading
        loadJob = activeScope.launch {
            val result = runCatching {
                withContext(ioDispatcher) {
                    dataSource.load()
                }
            }
            ensureActive()
            feedState.value = result.fold(
                onSuccess = { CatalogFeedState.Loaded(it) },
                onFailure = { CatalogFeedState.Error },
            )
        }
    }

    companion object {
        const val CATEGORY_ALL = "全部"
        private const val KEY_OFFICIAL = "catalog_official"
        private const val KEY_SORT = "catalog_sort_by_name"
        private const val KEY_QUERY = "catalog_query"
        private const val KEY_CATEGORY = "catalog_category"
        private const val KEY_LIST_INDEX = "catalog_list_index"
        private const val KEY_LIST_OFFSET = "catalog_list_offset"
    }
}
