package io.github.cliophate.paper.ui.library

import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.SavedView
import io.github.cliophate.paper.data.api.SidebarCounts
import io.github.cliophate.paper.data.api.Stream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.plus

data class SidebarState(
    val counts: SidebarCounts = SidebarCounts(),
    val viewsExpanded: Boolean = true,
    val labelsExpanded: Boolean = false,
)

/** Fetches the counts the navigation snapshot leaves out, while someone can see the sidebar. */
class SidebarController(
    private val session: PaperSession,
    filter: StateFlow<ReadFilter>,
    dispatcher: CoroutineDispatcher = Dispatchers.Default,
) {
    private data class StarScope(val total: Int, val online: Boolean)
    private data class ViewScope(val filter: ReadFilter, val views: List<SavedView>, val online: Boolean)

    private val scope: CoroutineScope = session.scope + dispatcher.limitedParallelism(1)
    private val library = session.library
    private val visible = MutableStateFlow(false)
    private val mutable = MutableStateFlow(SidebarState())
    val state: StateFlow<SidebarState> = mutable.asStateFlow()

    private var starScope: StarScope? = null
    private var viewScope: ViewScope? = null

    init {
        scope.launch {
            visible.collectLatest { visible ->
                if (!visible) return@collectLatest
                launch {
                    combine(filter, library.status) { filter, status ->
                        val total = status.navigation?.starred.takeIf { filter == ReadFilter.Starred }
                        total?.let { StarScope(it, status.online) } to status.version
                    }.distinctUntilChanged().collectLatest { (request) -> loadStars(request) }
                }
                launch {
                    combine(filter, library.status, mutable) { filter, status, sidebar ->
                        val views = status.navigation?.savedViews.takeIf { sidebar.viewsExpanded }.orEmpty()
                        ViewScope(filter, views, status.online) to status.version
                    }.distinctUntilChanged().collectLatest { (request) -> loadViews(request) }
                }
            }
        }
    }

    fun setVisible(value: Boolean) {
        visible.value = value
    }

    fun toggleViews() = mutable.update { it.copy(viewsExpanded = !it.viewsExpanded) }
    fun toggleLabels() = mutable.update { it.copy(labelsExpanded = !it.labelsExpanded) }

    private fun stars(value: Map<Stream, Int>?) =
        mutable.update { it.copy(counts = it.counts.copy(stars = value)) }

    private suspend fun loadStars(request: StarScope?) {
        if (request == null) {
            starScope = null
            stars(null)
            return
        }
        // Sync publishes several times a second. Only a new total or connection is urgent.
        if (starScope == request) delay(SETTLE)
        attempt(onFailure = { stars(null) }) {
            val counts = SidebarCounts.starred(
                session.api, request.total, request.online, library.store::starCounts, library.store::projected,
            )
            starScope = request
            stars(counts)
        }
    }

    private suspend fun loadViews(request: ViewScope) {
        val known = viewScope == request
        if (request.views.isEmpty() || !request.online) {
            viewScope = null
            mutable.update { it.copy(counts = it.counts.copy(views = emptyMap())) }
            return
        }
        if (known) delay(SETTLE) else if (viewScope?.filter != request.filter) {
            // Numbers from another filter would be wrong, not just old.
            mutable.update { it.copy(counts = it.counts.copy(views = emptyMap())) }
        }
        attempt(onFailure = {}) {
            val counts = SidebarCounts.views(session.api, request.views, request.filter, library.store::projected)
            viewScope = request
            mutable.update { it.copy(counts = it.counts.copy(views = counts)) }
        }
    }

    /** Counts are extra. The sidebar works without them, so a failure stays quiet. */
    private suspend fun attempt(onFailure: () -> Unit, block: suspend () -> Unit) {
        try {
            block()
        } catch (error: CancellationException) {
            throw error
        } catch (_: PaperError.ExpiredSignIn) {
            library.expired()
        } catch (_: Exception) {
            onFailure()
        }
    }

    private companion object {
        const val SETTLE = 300L
    }
}
