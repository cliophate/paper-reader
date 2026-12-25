package io.github.cliophate.paper.ui.highlights

import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.AnnotationExport
import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.HighlightGroup
import io.github.cliophate.paper.data.api.LibraryAnnotation
import io.github.cliophate.paper.data.api.LibraryAnnotationPage
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.ReaderHighlight
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.sync.NoteTarget
import io.github.cliophate.paper.ui.library.LibraryController
import io.github.cliophate.paper.ui.library.LibraryEvent
import java.net.URLEncoder
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.plus

data class HighlightLibraryState(
    val query: String = "",
    val groups: List<HighlightGroup> = emptyList(),
    /** Feed names by entry ID, as far as they are known. */
    val feeds: Map<String, String> = emptyMap(),
    val hasMore: Boolean = false,
    val loading: Boolean = true,
    val issue: String? = null,
)

/** The Highlights screen, and the highlight actions it shares with the reader. */
class HighlightsController(
    private val session: PaperSession,
    private val list: LibraryController,
    dispatcher: CoroutineDispatcher = Dispatchers.Default,
) {
    private val scope: CoroutineScope = session.scope + dispatcher.limitedParallelism(1)
    private val store = session.highlights
    private val library = session.library

    private val mutable = MutableStateFlow(HighlightLibraryState())
    val state: StateFlow<HighlightLibraryState> = mutable.asStateFlow()

    private val editorState = MutableStateFlow<NoteTarget?>(null)
    val editor: StateFlow<NoteTarget?> = editorState.asStateFlow()

    private val removalState = MutableStateFlow<LibraryAnnotation?>(null)

    /** A highlight whose notes would go with it, or a note. Paper asks before removing either. */
    val removal: StateFlow<LibraryAnnotation?> = removalState.asStateFlow()

    private val query = MutableStateFlow("")
    private val visible = MutableStateFlow(false)
    @Volatile private var loaded: LibraryAnnotationPage? = null
    @Volatile private var results: Pair<String, LibraryAnnotationPage>? = null
    private var pages = 1
    private var more: Job? = null
    private var exporting: Job? = null

    init {
        scope.launch {
            visible.collectLatest { visible ->
                if (!visible) return@collectLatest
                if (loaded == null) loaded = store.savedLibrary()
                combine(
                    query, library.status.map { it.online }, store.state.map { it.version }, ::Triple,
                ).distinctUntilChanged().collectLatest { (term) ->
                    more?.cancel()
                    if (mutable.value.query != term) pages = 1
                    publish(term)
                    if (term.isNotEmpty()) delay(SEARCH_PAUSE)
                    load(term, before = null)
                }
            }
        }
    }

    fun setVisible(value: Boolean) {
        visible.value = value
    }

    fun search(value: String) {
        query.value = value.trim()
    }

    fun refresh() {
        scope.launch { load(query.value, before = null) }
    }

    fun loadMore() {
        if (more?.isActive == true) return
        more = scope.launch { load(query.value, page(query.value)?.next ?: return@launch) }
    }

    private fun page(term: String) = if (term.isEmpty()) loaded else results?.takeIf { it.first == term }?.second

    /** Shows what is known, with changes the server hasn't seen on top. */
    private fun publish(term: String) {
        // Until the server answers a search, the saved highlights are the next best thing.
        val page = page(term) ?: loaded?.copy(next = null)
        val shown = LibraryAnnotationPage(store.state.value.applying(page?.items.orEmpty()), page?.parents.orEmpty())
        mutable.update {
            it.copy(query = term, groups = HighlightGroup.grouped(shown, term), hasMore = page(term)?.next != null)
        }
    }

    private suspend fun load(term: String, before: Long?) {
        mutable.update { it.copy(loading = true) }
        try {
            if (!library.status.value.networkAvailable) throw PaperError.Unreachable()
            var page = session.api.annotationPage(before, term)
            var count = if (before == null) 1 else pages + 1
            // Editing a note reloads the list. It must not drop back to the first page.
            while (before == null && count < pages) {
                page = page.appending(session.api.annotationPage(page.next ?: break, term))
                count += 1
            }
            if (before != null) page = (page(term) ?: return).appending(page)
            if (query.value != term) return
            pages = count
            if (term.isEmpty()) {
                loaded = page
                store.saveLibrary(page)
            } else {
                results = term to page
            }
            library.reached()
            mutable.update { it.copy(issue = null) }
            publish(term)
            loadFeeds()
        } catch (error: CancellationException) {
            throw error
        } catch (_: PaperError.ExpiredSignIn) {
            library.expired()
        } catch (_: Exception) {
            mutable.update {
                it.copy(
                    issue = if (loaded == null) "Couldn't load highlights. Pull down to try again."
                    else "Couldn't refresh highlights. Showing the ones saved on this device.",
                )
            }
        } finally {
            mutable.update { if (query.value == term) it.copy(loading = false) else it }
        }
    }

    /** Annotations don't name their feed. The names decorate the headers, so a failure is fine. */
    private suspend fun loadFeeds() {
        val groups = mutable.value.groups.filter { it.entryId !in mutable.value.feeds }
        val saved = library.store.feedTitles(groups.map { it.entryId })
        mutable.update { it.copy(feeds = it.feeds + saved) }
        val missing = groups.filter { it.entryId !in saved }
        val search = feedQuery(missing.mapNotNull { it.url })
        if (search.isEmpty()) return
        try {
            val ids = missing.map { it.entryId }.toSet()
            val found = session.api.entries(Stream.All, search, limit = 150).items
                .filter { it.id in ids && it.feedTitle.isNotEmpty() }.associate { it.id to it.feedTitle }
            mutable.update { it.copy(feeds = it.feeds + found) }
        } catch (error: PaperError.ExpiredSignIn) {
            throw error
        } catch (_: PaperError) {
            return
        }
    }

    // Changes

    fun add(anchor: PassageAnchor, article: Article) {
        scope.launch { if (!store.add(anchor, article)) store.state.value.storageIssue?.let(list::message) }
    }

    fun editNote(anchor: PassageAnchor, article: Article) {
        editorState.value = store.noteTarget(anchor, article)
    }

    fun editNote(target: NoteTarget) {
        editorState.value = target
    }

    fun closeEditor() {
        editorState.value = null
    }

    /** False when this device couldn't store the note. The editor then stays open. */
    suspend fun saveNote(text: String, target: NoteTarget, editing: LibraryAnnotation?): Boolean =
        store.saveNote(text, target, editing)

    /** Removes a highlight with an Undo. If it has notes, Paper asks first, because Undo can't bring those back. */
    fun remove(highlight: ReaderHighlight, source: LibraryAnnotation) {
        if (highlight.notes.isNotEmpty()) {
            removalState.value = source
            return
        }
        scope.launch { if (store.remove(source)) list.notify(LibraryEvent.HighlightRemoved(highlight, source)) }
    }

    fun askToRemoveNote(note: LibraryAnnotation) {
        removalState.value = note
    }

    fun cancelRemoval() {
        removalState.value = null
    }

    fun confirmRemoval() {
        val row = removalState.value ?: return
        removalState.value = null
        scope.launch { store.remove(row) }
    }

    fun undoRemoval(event: LibraryEvent.HighlightRemoved) {
        scope.launch { store.undoRemoval(event.highlight, event.source) }
    }

    fun retryChange(entryId: String) = store.retryChange(entryId)

    fun discardChange(entryId: String) {
        scope.launch { if (store.cancelFailedChange(entryId)) store.refresh(entryId) }
    }

    // Export

    /** Shares every highlight that matches the search, or one article's. */
    fun export(entryId: String? = null) {
        if (exporting?.isActive == true) return
        val term = if (entryId == null) query.value else ""
        exporting = session.launchSafely({ list.message("Couldn't export highlights. ${it.message.orEmpty()}") }) {
            val page = if (library.status.value.online) download(entryId, term) else saved(entryId, term)
            val rows = AnnotationExport.rows(page.copy(items = store.state.value.applying(page.items)), entryId, term)
            if (rows.isEmpty()) list.message("No highlights to export")
            else list.notify(LibraryEvent.ShareMarkdown(AnnotationExport.markdown(rows)))
        }
    }

    private suspend fun saved(entryId: String?, term: String): LibraryAnnotationPage {
        val rows = entryId?.let { store.state.value.annotations[it] }
        return if (rows != null) LibraryAnnotationPage(rows) else page(term) ?: loaded ?: store.savedLibrary() ?: LibraryAnnotationPage()
    }

    private suspend fun download(entryId: String?, term: String): LibraryAnnotationPage {
        if (entryId != null) return LibraryAnnotationPage(session.api.annotations(entryId))
        var page = session.api.annotationPage(null, term)
        while (true) page = page.appending(session.api.annotationPage(page.next ?: return page, term))
    }

    companion object {
        private const val SEARCH_PAUSE = 250L

        /** Looks articles up by address. The server limits how long a request may be. */
        fun feedQuery(urls: List<String>): String {
            var bytes = 0
            return urls.distinct().filter { it.isNotEmpty() && '"' !in it && it.none(Char::isWhitespace) }
                .map { "url:\"$it\"" }
                .filter { term ->
                    val size = URLEncoder.encode(term, "UTF-8").length + 8
                    (bytes + size <= 4_096).also { if (it) bytes += size }
                }.joinToString(" OR ")
        }
    }
}
