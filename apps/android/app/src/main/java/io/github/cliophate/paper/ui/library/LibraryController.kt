package io.github.cliophate.paper.ui.library

import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.ArticleLabel
import io.github.cliophate.paper.data.api.ArticleOperation
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.FolderRequest
import io.github.cliophate.paper.data.api.LibraryAnnotation
import io.github.cliophate.paper.data.api.PaperApi
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.ReadPreview
import io.github.cliophate.paper.data.api.ReadReceipt
import io.github.cliophate.paper.data.api.ReaderHighlight
import io.github.cliophate.paper.data.api.RelativeDirection
import io.github.cliophate.paper.data.api.RelativeRead
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.api.userMessage
import io.github.cliophate.paper.data.local.ListCursor
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.plus

data class StoryListState(
    val filter: StoryFilter,
    val entries: List<Entry> = emptyList(),
    val loading: Boolean = true,
    val refreshing: Boolean = false,
    val hasMore: Boolean = false,
    val order: String? = null,
    /** The rows come from the server, not from this device's copy. */
    val confirmed: Boolean = false,
    val issue: String? = null,
) {
    /** Nothing more can arrive, so the last row really is the end. */
    val complete: Boolean get() = !loading && !hasMore && issue == null

    val caughtUp: Boolean
        get() = filter.readFilter == ReadFilter.Unread && filter.query.isEmpty() && confirmed && !loading &&
            !hasMore && issue == null && entries.none { !it.read }
}

data class MarkReadPrompt(val filter: StoryFilter, val title: String, val count: Int?, val preview: ReadPreview?)

/** The first page of a following folder, loaded before the reader needs it. */
data class FolderPage(
    val request: FolderRequest,
    val title: String,
    val filter: StoryFilter,
    val entries: List<Entry>,
    val first: Entry,
    val order: String? = null,
    val continuation: String = "",
    val localCursor: ListCursor? = null,
    /** From this device's copy, because the server was out of reach. */
    val local: Boolean = false,
) {
    val hasMore: Boolean get() = if (local) localCursor != null else continuation.isNotEmpty()
}

sealed interface LibraryEvent {
    data class Message(val text: String) : LibraryEvent

    /** A message with a page to open, such as a new Kirby draft. */
    data class Link(val text: String, val action: String, val url: String) : LibraryEvent
    data class ShareMarkdown(val text: String) : LibraryEvent
    data class HighlightRemoved(val highlight: ReaderHighlight, val source: LibraryAnnotation) : LibraryEvent
    data class MarkedRead(val count: Int, val undoToken: String?, val ids: List<String>) : LibraryEvent
}

/**
 * The article list and the actions on it. Everything runs on one thread of the session's
 * scope, so loads and edits interleave only where they suspend.
 */
class LibraryController(
    private val session: PaperSession,
    dispatcher: CoroutineDispatcher = Dispatchers.Default,
) {
    internal val scope: CoroutineScope = session.scope + dispatcher.limitedParallelism(1)
    private val library = session.library
    private val api get() = session.api

    private val list = MutableStateFlow(StoryListState(StoryFilter.of(Stream.All, readFilter = ReadFilter.Unread)))
    val state: StateFlow<StoryListState> = list.asStateFlow()

    private val promptState = MutableStateFlow<MarkReadPrompt?>(null)
    val prompt: StateFlow<MarkReadPrompt?> = promptState.asStateFlow()

    private val eventChannel = Channel<LibraryEvent>(Channel.BUFFERED)
    val events: Flow<LibraryEvent> = eventChannel.receiveAsFlow()

    private var load: Job? = null
    private var continuation = ""
    private var local = false
    private var localCursor: ListCursor? = null
    private val preferred = MutableStateFlow(ReadFilter.Unread)

    /** The filter the sidebar follows. Recent and Offline are detours that don't change it. */
    val readFilter: StateFlow<ReadFilter> = preferred.asStateFlow()

    @Volatile private var markingRead = false

    /** Rows changed since the last refresh stay visible even when they no longer match the filter. */
    private val touched = mutableSetOf<String>()

    /** Changes made while a page was on its way. The server may have built it before they landed. */
    private val duringLoad = mutableListOf<Pair<String, ArticleOperation>>()

    /** Set by the reader. Its article stays in the list so Previous and Next keep their place. */
    @Volatile var openId: String? = null

    init {
        scope.launch {
            preferred.value = session.preferences.settings.first().readFilter
            if (load == null) show(list.value.filter.copy(readFilter = preferred.value))
        }
        scope.launch {
            library.status.map { it.version }.distinctUntilChanged().drop(1).collectLatest { project() }
        }
        scope.launch {
            // A list that failed or fell back to saved articles tries again once the server answers.
            library.status.map { it.online }.distinctUntilChanged().drop(1).collectLatest { online ->
                if (online && !list.value.confirmed && load?.isActive != true) reload(refresh = false)
            }
        }
    }

    fun message(text: String) {
        eventChannel.trySend(LibraryEvent.Message(text))
    }

    fun notify(event: LibraryEvent) {
        eventChannel.trySend(event)
    }

    // Choosing what to show

    fun show(filter: StoryFilter) = change { filter }
    fun openRecent() = show(StoryFilter.Recent)
    fun openOffline() = show(StoryFilter.of(Stream.All, readFilter = ReadFilter.Offline))

    /** The filter carries over, so Starred stays Starred while someone walks through the folders. */
    fun open(stream: Stream) = change { current ->
        if (stream == Stream.Starred) remember(ReadFilter.Starred)
        val downloads = current.stream == Stream.All && current.readFilter == ReadFilter.Offline
        StoryFilter.of(stream, readFilter = if (current.recent || downloads) preferred.value else current.readFilter)
    }

    fun setReadFilter(value: ReadFilter) = change { current ->
        remember(value)
        StoryFilter.of(current.stream, current.query, value)
    }

    /** Continues with another source once this one has nothing left to read. */
    fun openUnread(stream: Stream) = change {
        remember(ReadFilter.Unread)
        StoryFilter.of(stream, readFilter = ReadFilter.Unread)
    }

    private fun remember(value: ReadFilter) {
        if (value == ReadFilter.Offline) return
        preferred.value = value
        scope.launch { session.preferences.setReadFilter(value) }
    }

    fun search(query: String) = change { it.copy(query = query) }

    /** Works from the filter as it is when this runs, so the last of several quick taps wins. */
    private fun change(next: (StoryFilter) -> StoryFilter) {
        scope.launch {
            val filter = next(list.value.filter)
            if (filter == list.value.filter && load != null) return@launch
            touched.clear()
            list.value = StoryListState(filter)
            continuation = ""
            local = false
            localCursor = null
            reload(refresh = false)
        }
    }

    // Continuing into the next folder

    /** Looks through the folders after this list for one that still has something to read. */
    internal suspend fun loadFolder(request: FolderRequest): FolderPage? {
        for (folder in request.candidates) {
            val filter = StoryFilter.of(Stream.Category(folder.id), readFilter = request.filter.readFilter)
            val page = FolderPage(request, folder.title, filter, emptyList(), NOTHING)
            try {
                (if (request.online) serverFolder(page) else localFolder(page))?.let { return it }
            } catch (error: CancellationException) {
                throw error
            } catch (_: PaperError.ExpiredSignIn) {
                library.expired()
                return null
            } catch (_: Exception) {
                // Reading ahead is optional. The sidebar still leads there.
                return null
            }
        }
        return null
    }

    private suspend fun serverFolder(start: FolderPage): FolderPage? {
        val filter = start.filter
        var page = start
        do {
            val next = api.entries(
                filter.requestStream, filter.searchQuery, page.continuation, unread = filter.readFilter == ReadFilter.Unread,
            )
            if (next.continuation.isNotEmpty() && next.continuation == page.continuation) throw PaperError.InvalidResponse()
            val rows = withPositions(library.store.projected(next.items)).filter(filter.readFilter::includes)
            page = page.copy(
                entries = (page.entries + rows).distinctBy { it.id }, continuation = next.continuation,
                order = page.order ?: next.order,
            )
            // Queued changes can empty a page, and a label can end on the article that starts the folder.
            page.entries.firstOrNull { it.id != start.request.current }?.let { return page.copy(first = it) }
        } while (page.continuation.isNotEmpty())
        return null
    }

    private suspend fun localFolder(page: FolderPage): FolderPage? {
        if (!canList(page.filter)) return null
        val found = library.store.entries(page.filter.requestStream, page.filter.readFilter, PAGE + 1)
        val rows = withPositions(found.take(PAGE))
        val first = rows.firstOrNull { it.id != page.request.current } ?: return null
        return page.copy(
            entries = rows, first = first, local = true, localCursor = if (found.size > PAGE) ListCursor(rows.last()) else null,
        )
    }

    /** Swaps the list for a folder that is already loaded, so the reader never waits for it. */
    internal fun adopt(page: FolderPage) {
        load?.cancel()
        touched.clear()
        openId = page.first.id
        continuation = page.continuation
        local = page.local
        localCursor = page.localCursor
        list.value = StoryListState(
            page.filter, page.entries, loading = false, hasMore = page.hasMore, order = page.order, confirmed = !page.local,
        )
    }

    fun refresh() {
        scope.launch {
            reload(refresh = true)
            session.launchSafely { library.refreshAll() }
        }
    }

    fun loadMore() {
        scope.launch {
            val current = list.value
            if (!current.hasMore || load?.isActive == true) return@launch
            load = launch { run(current.filter) { nextPage(current.filter) } }
        }
    }

    private fun reload(refresh: Boolean) {
        load?.cancel()
        val filter = list.value.filter
        if (refresh) {
            touched.clear()
            list.update { state ->
                state.copy(entries = state.entries.filter { it.id == openId || filter.readFilter.includes(it) })
            }
        }
        list.update { it.copy(loading = true, refreshing = refresh, issue = null) }
        load = scope.launch { run(filter) { firstPage(filter) } }
    }

    private suspend fun run(filter: StoryFilter, block: suspend () -> Unit) {
        duringLoad.clear()
        list.update { it.copy(loading = true, issue = null) }
        try {
            block()
        } catch (error: CancellationException) {
            throw error
        } catch (_: PaperError.ExpiredSignIn) {
            library.expired()
        } catch (error: Exception) {
            if (error is PaperError.Unreachable) library.unreachable()
            if (list.value.filter == filter) {
                val saved = error is PaperError.Unreachable && local
                list.update { it.copy(issue = if (saved) null else error.userMessage) }
            }
        }
        list.update { if (it.filter == filter) it.copy(loading = false, refreshing = false) else it }
    }

    private fun canList(filter: StoryFilter) = filter.supportsOffline && library.status.value.hasLocalLists

    private suspend fun firstPage(filter: StoryFilter) {
        if (filter.recent) return recent()
        if (filter.readFilter == ReadFilter.Offline) {
            return localPage(filter, replacing = true, size = if (filter.query.isEmpty()) PAGE else SEARCHED_DOWNLOADS)
        }

        val status = library.status.value
        if (canList(filter) && (list.value.entries.isEmpty() || !status.networkAvailable)) localPage(filter, replacing = true)
        if (!status.networkAvailable) {
            if (!local) throw PaperError.Unreachable()
            return
        }
        try {
            serverPage(filter, "")
        } catch (error: PaperError.Unreachable) {
            // Rows already on screen beat an empty page. Otherwise fall back to this device's copy.
            if (!local && canList(filter)) {
                library.unreachable()
                localPage(filter, replacing = true)
            } else {
                throw error
            }
        }
    }

    private suspend fun nextPage(filter: StoryFilter) = when {
        filter.readFilter == ReadFilter.Offline -> localPage(filter, replacing = false)
        local && library.status.value.online -> serverPage(filter, "")
        local -> localPage(filter, replacing = false)
        else -> serverPage(filter, continuation)
    }

    private suspend fun serverPage(filter: StoryFilter, cursor: String) {
        val page = api.entries(
            filter.requestStream, filter.searchQuery, cursor, unread = filter.readFilter == ReadFilter.Unread,
        )
        if (cursor.isNotEmpty() && cursor == page.continuation) throw PaperError.InvalidResponse()
        library.reached()
        val changed = withPositions(library.store.projected(page.items)).map { entry ->
            duringLoad.fold(entry) { row, (id, operation) -> if (id == row.id) row.applying(operation) else row }
        }
        val rows = changed.filter { it.id == openId || filter.readFilter.includes(it) }
        val shown = list.value.entries
        val entries = if (cursor.isEmpty()) {
            keeping(rows, shown)
        } else {
            val known = shown.map { it.id }.toSet()
            shown + rows.filter { it.id !in known }
        }
        continuation = page.continuation
        local = false
        localCursor = null
        list.update {
            it.copy(
                entries = entries.distinctBy { entry -> entry.id }, hasMore = page.continuation.isNotEmpty(),
                order = if (cursor.isEmpty()) page.order else it.order, confirmed = true,
            )
        }
    }

    private suspend fun localPage(filter: StoryFilter, replacing: Boolean, size: Int = PAGE) {
        val after = if (replacing) null else localCursor
        val found = library.store.entries(filter.requestStream, filter.readFilter, size + 1, after)
        val rows = withPositions(found.take(size)).filter { matches(it, filter.query) }
        localCursor = found.take(size).lastOrNull()?.let(::ListCursor) ?: localCursor
        local = true
        val shown = list.value.entries
        list.update {
            it.copy(
                entries = (if (replacing) keeping(rows, shown) else shown + rows).distinctBy { entry -> entry.id },
                hasMore = found.size > size, confirmed = false,
            )
        }
    }

    /** The server's search language needs the server. Downloads get a plain text match. */
    private fun matches(entry: Entry, query: String) = query.isEmpty() ||
        listOf(entry.headline, entry.title, entry.feedTitle, entry.excerpt).any { it.contains(query, ignoreCase = true) }

    /** Puts back rows the owner just changed, or still has open, that a new first page leaves out. */
    private fun keeping(page: List<Entry>, shown: List<Entry>): List<Entry> {
        val ids = page.map { it.id }.toSet()
        val result = page.toMutableList()
        shown.forEachIndexed { index, entry ->
            if (entry.id !in ids && (entry.id in touched || entry.id == openId)) {
                result.add(minOf(index, result.size), entry)
            }
        }
        return result
    }

    private suspend fun recent() {
        val store = library.store
        if (list.value.entries.isEmpty()) {
            store.recentReading()?.let { saved -> showRecent(saved, confirmed = false) }
        }
        try {
            if (!library.status.value.networkAvailable) throw PaperError.Unreachable()
            val entries = api.recentReading()
            library.reached()
            store.saveRecentReading(entries)
            showRecent(entries, confirmed = true)
        } catch (error: PaperError.Unreachable) {
            library.unreachable()
            if (list.value.entries.isEmpty()) throw error
        }
    }

    private suspend fun showRecent(entries: List<Entry>, confirmed: Boolean) {
        val rows = withPositions(library.store.projected(entries))
        list.update { it.copy(entries = rows, hasMore = false, order = null, confirmed = confirmed) }
    }

    private suspend fun withPositions(entries: List<Entry>): List<Entry> {
        val positions = library.store.positions(entries)
        return entries.map { entry -> positions[entry.id]?.let { entry.copy(readingPosition = it) } ?: entry }
    }

    /** Another device, the reader or a finished sync changed the store. */
    private suspend fun project() {
        val current = list.value
        if (load?.isActive == true || current.entries.isEmpty() && !local) return
        if (local) {
            localPage(current.filter, replacing = true, size = maxOf(PAGE, current.entries.size))
            return
        }
        val projected = withPositions(library.store.projected(current.entries)).associateBy { it.id }
        list.update { state ->
            if (state.filter != current.filter) state
            else state.copy(entries = state.entries.map { projected[it.id] ?: it })
        }
    }

    // Order

    fun setOrder(order: String) {
        val filter = list.value.filter
        session.launchSafely({ message(it.userMessage) }) {
            api.setOrder(order, filter.requestStream)
            if (list.value.filter == filter) scope.launch { reload(refresh = true) }
        }
    }

    // Read and star

    fun toggleRead(entry: Entry) = change(entry, if (entry.read) ArticleOperation.unread else ArticleOperation.read)
    fun toggleStar(entry: Entry) = change(entry, if (entry.starred) ArticleOperation.unstar else ArticleOperation.star)

    fun change(entry: Entry, operation: ArticleOperation) {
        scope.launch {
            touched += entry.id
            val change = entry.id to operation
            if (load?.isActive == true) duringLoad += change
            replace(entry.id) { it.applying(operation) }
            if (library.status.value.supported == true) {
                library.enqueue(entry, operation)
                return@launch
            }
            // This server can't sync offline changes, so the write has to land now.
            session.launchSafely({ error ->
                scope.launch {
                    duringLoad -= change
                    replace(entry.id) { if (operation.isReadChange) it.copy(read = entry.read) else it.copy(starred = entry.starred) }
                }
                message(error.userMessage)
            }) {
                api.update(entry.id, operation)
                library.refreshNavigation()
            }
        }
    }

    private fun replace(id: String, transform: (Entry) -> Entry) = list.update { state ->
        state.copy(entries = state.entries.map { if (it.id == id) transform(it) else it })
    }

    // Marking many articles read

    /** Bulk changes run on the server, so they need a connection and an empty queue. */
    private fun bulkBlocker(): String? {
        val status = library.status.value
        return when {
            !status.online -> "Connect to mark articles as read."
            status.pendingCount > 0 -> "Sync pending changes before marking articles as read."
            else -> null
        }
    }

    fun askToMarkAllRead() {
        val filter = list.value.filter
        if (markingRead || !filter.canMarkRead) return
        bulkBlocker()?.let { return message(it) }
        val navigation = library.status.value.navigation
        markingRead = true
        session.launchSafely({ message(it.userMessage) }) {
            try {
                val known = navigation?.unreadCount(filter.stream)
                val preview = if (filter.requiresPreview || known == null) {
                    api.previewRead(filter.requestStream, filter.searchQuery)
                } else {
                    null
                }
                if (list.value.filter != filter) return@launchSafely
                val stream = navigation?.title(filter.requestStream) ?: "this list"
                val title = if (filter.query.isEmpty()) stream else "$stream matching \"${filter.query}\""
                val count = preview?.count ?: known
                if (count == 0) message("Nothing to mark read") else promptState.value = MarkReadPrompt(filter, title, count, preview)
            } finally {
                markingRead = false
            }
        }
    }

    fun cancelMarkAllRead() {
        promptState.value = null
    }

    fun confirmMarkAllRead() {
        val prompt = promptState.value ?: return
        promptState.value = null
        val wholeStream = prompt.filter.stream.takeIf {
            prompt.filter.query.isEmpty() && prompt.filter.readFilter != ReadFilter.Starred
        }
        markRead(prompt.filter, wholeStream = wholeStream, rows = { it }) {
            if (prompt.preview != null) api.confirmRead(prompt.preview) else api.markStreamRead(prompt.filter.requestStream)
        }
    }

    fun markRelative(entry: Entry, direction: RelativeDirection) {
        bulkBlocker()?.let { return message(it) }
        val current = list.value
        if (!current.confirmed) return message("Refresh this list first.")
        markRead(current.filter, rows = { rows ->
            val index = rows.indexOfFirst { it.id == entry.id }
            if (direction == RelativeDirection.above) rows.take(maxOf(0, index)) else rows.drop(index + 1)
        }) {
            api.markRelativeRead(RelativeRead.of(current.filter, current.order, current.entries, entry.id, direction))
        }
    }

    private fun markRead(
        filter: StoryFilter,
        wholeStream: Stream? = null,
        rows: (List<Entry>) -> List<Entry>,
        send: suspend () -> ReadReceipt,
    ) {
        if (markingRead) return
        markingRead = true
        session.launchSafely({ message(it.userMessage) }) {
            val receipt = try {
                send()
            } finally {
                markingRead = false
            }
            val shown = list.value.takeIf { it.filter == filter }?.entries.orEmpty()
            val ids = receipt.ids ?: rows(shown).filter { !it.read }.map { it.id }
            mirrorRead(ids, read = true, wholeStream = wholeStream)
            eventChannel.trySend(LibraryEvent.MarkedRead(receipt.count, receipt.undoToken.takeIf { receipt.count > 0 }, ids))
            library.refreshAll()
        }
    }

    fun undoMarkRead(event: LibraryEvent.MarkedRead) {
        val token = event.undoToken ?: return
        session.launchSafely({ message(it.userMessage) }) {
            api.undoRead(token)
            mirrorRead(event.ids, read = false)
            library.refreshAll()
            if (list.value.confirmed) scope.launch { reload(refresh = true) }
        }
    }

    private suspend fun mirrorRead(ids: List<String>, read: Boolean, wholeStream: Stream? = null) {
        library.store.mirrorRead(ids, read, wholeStream)
        library.publish()
        val changed = ids.toSet()
        scope.launch {
            touched += changed
            list.update { state ->
                state.copy(entries = state.entries.map { if (it.id in changed) it.copy(read = read) else it })
            }
        }
    }

    // Labels

    /** Throws a [PaperError] the sheet can show. Expiry ends the session instead. */
    suspend fun editLabels(entryId: String, edit: suspend PaperApi.() -> List<ArticleLabel>): List<ArticleLabel>? =
        guarded {
            val labels = api.edit()
            replace(entryId) { it.copy(labels = labels) }
            library.updateLabels(labels, entryId)
            session.launchSafely { library.refreshNavigation() }
            labels
        }

    suspend fun createLabel(title: String) = guarded {
        api.createLabel(title.trim())
        library.refreshNavigation()
    }

    suspend fun renameLabel(id: Int, title: String) = guarded {
        api.renameLabel(id, title.trim())
        library.refreshNavigation()
    }

    suspend fun deleteLabel(id: Int) = guarded {
        api.deleteLabel(id)
        if (list.value.filter.stream == Stream.Label(id)) open(Stream.All)
        library.refreshNavigation()
    }

    private suspend fun <T> guarded(block: suspend () -> T): T? = try {
        block()
    } catch (_: PaperError.ExpiredSignIn) {
        library.expired()
        null
    }

    // Links shared from other apps

    fun saveLink(url: String, title: String?) {
        val clientId = UUID.randomUUID().toString()
        session.launchSafely({ message("Couldn't save the link. ${it.userMessage}") }) {
            api.saveToLibrary(url, title, clientId)
            message("Saved to Paper")
            library.refreshAll()
        }
    }

    private companion object {
        /** Holds the place of [FolderPage.first] until a page has loaded. */
        val NOTHING = Entry("", "", "", "", "", excerpt = "", timestamp = 0, read = true, starred = false, readingMinutes = 0)
        const val PAGE = 60
        const val SEARCHED_DOWNLOADS = 1_000
    }
}
