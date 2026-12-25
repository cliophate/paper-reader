package io.github.cliophate.paper.ui.reader

import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.ArticleLabel
import io.github.cliophate.paper.data.api.ArticleOperation
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.FolderRequest
import io.github.cliophate.paper.data.api.FullTextMode
import io.github.cliophate.paper.data.api.PaperArticleLink
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.ReadingKey
import io.github.cliophate.paper.data.api.ReportClient
import io.github.cliophate.paper.data.api.ReportIssue
import io.github.cliophate.paper.data.api.SaveDestination
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.api.userMessage
import io.github.cliophate.paper.ui.library.FolderPage
import io.github.cliophate.paper.ui.library.LibraryController
import io.github.cliophate.paper.ui.library.LibraryEvent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

data class ReaderState(
    val entry: Entry? = null,
    val article: Article? = null,
    val showingFeed: Boolean = false,
    /** Where to restore the scroll, from 0 to 1. */
    val position: Double = 0.0,
    val loading: Boolean = false,
    val issue: String? = null,
    val fetchingFullText: Boolean = false,
    val fullTextIssue: String? = null,
    val busy: Boolean = false,
    /** The reader is off screen. Its article only stays for the animation. */
    val closed: Boolean = false,
    /** Opened from a highlight, so the list has no next or previous article for it. */
    val isolated: Boolean = false,
    /** The highlight this article was opened for. */
    val passage: PassageAnchor? = null,
    val reveal: Reveal? = null,
    /** Where reading continues after the last article of the list. */
    val nextFolder: FolderPage? = null,
    /** Names the folder someone just moved into. */
    val folderNotice: String? = null,
) {
    val displayed: Article? get() = if (showingFeed) article?.feedVersion ?: article else article
}

class ReaderController(
    private val session: PaperSession,
    private val list: LibraryController,
    stars: Flow<Map<Stream, Int>?> = flowOf(null),
) {
    private val scope = list.scope
    private val library = session.library
    private val api get() = session.api

    private val mutable = MutableStateFlow(ReaderState())
    val state: StateFlow<ReaderState> = mutable.asStateFlow()

    private var load: Job? = null
    private var fullText: Job? = null
    private var visit: Job? = null
    private var unsaved: Pair<String, Double>? = null
    private var livePosition = 0.0
    private var reveals = 0

    /** The open article and its neighbors. Reading ahead never marks an article read. */
    private val buffer = mutableMapOf<String, Article>()

    /** Feeds set to fetch full text automatically get one try per article. */
    private val attemptedFullText = mutableSetOf<String>()

    init {
        scope.launch {
            // The list, a sync or another device can change the open article's state.
            library.status.map { it.version }.distinctUntilChanged().collectLatest {
                val entry = mutable.value.entry ?: return@collectLatest
                val local = library.store.projected(listOf(entry)).first()
                mutable.update {
                    if (it.entry?.id != local.id) it
                    else it.copy(entry = it.entry.copy(read = local.read, starred = local.starred))
                }
            }
        }
        scope.launch {
            val open = mutable.map { state -> state.entry?.id.takeUnless { state.isolated || state.closed } }.distinctUntilChanged()
            combine(open, list.state, library.status, stars) { id, rows, status, stars ->
                val navigation = status.navigation
                if (id == null || navigation == null || !rows.complete || rows.entries.lastOrNull()?.id != id) null
                else FolderRequest.of(id, rows.filter, navigation, stars, status.online)
            }.distinctUntilChanged().collectLatest(::findNextFolder)
        }
    }

    /** Loads the following folder early, so moving into it doesn't wait. */
    private suspend fun findNextFolder(request: FolderRequest?) {
        mutable.update { it.copy(nextFolder = null) }
        val page = list.loadFolder(request ?: return) ?: return
        mutable.update { if (it.entry?.id == request.current) it.copy(nextFolder = page) else it }
        readAhead(page.first.id)
    }

    fun open(entry: Entry) {
        scope.launch {
            if (list.openId == entry.id && mutable.value.article != null) return@launch
            openNow(entry)
        }
    }

    private fun openNow(entry: Entry, folder: String? = null) {
        begin(entry)
        mutable.update { it.copy(folderNotice = folder) }
        load { entry to article(entry.id) }
    }

    /** Opens the article a highlight belongs to and scrolls to it. */
    fun open(entryId: String, passage: PassageAnchor) {
        scope.launch {
            begin(null)
            mutable.update { it.copy(isolated = true, passage = passage, reveal = Reveal(passage.key, ++reveals)) }
            load {
                var article = article(entryId)
                if (passage.body == PassageAnchor.Body.full && !article.fullText) {
                    article = try {
                        api.fullArticle(article, refresh = false)
                    } catch (error: PaperError.ExpiredSignIn) {
                        throw error
                    } catch (_: PaperError) {
                        list.message("Couldn't load the full article containing this highlight.")
                        article
                    }
                }
                library.store.projected(listOf(article.summary)).first() to article
            }
        }
    }

    fun open(link: PaperArticleLink) {
        scope.launch {
            begin(null)
            load {
                val article = when (link) {
                    is PaperArticleLink.ById -> article(link.id)
                    is PaperArticleLink.ByNumber -> api.article(link.number).also { library.reached() }
                }
                library.store.projected(listOf(article.summary)).first() to article
            }
        }
    }

    fun retry() {
        scope.launch {
            val entry = mutable.value.entry ?: return@launch
            val before = mutable.value
            begin(entry)
            mutable.update { it.copy(isolated = before.isolated, passage = before.passage, reveal = before.reveal) }
            load { entry to article(entry.id) }
        }
    }

    /** The article stays in memory while the reader animates out. */
    fun leave() {
        scope.launch {
            flush()
            load?.cancel()
            fullText?.cancel()
            list.openId = null
            mutable.update { it.copy(loading = false, fetchingFullText = false, closed = true) }
        }
    }

    private fun begin(entry: Entry?) {
        flush()
        load?.cancel()
        fullText?.cancel()
        list.openId = entry?.id
        mutable.value = ReaderState(entry = entry, loading = true)
    }

    private fun load(fetch: suspend () -> Pair<Entry, Article>) {
        load = scope.launch {
            try {
                val (entry, loaded) = fetch()
                // Older downloads predate the kind field. Use the list's when it has one.
                val article = if (loaded.summary.kind == null) loaded.copy(summary = loaded.summary.copy(kind = entry.kind)) else loaded
                val position = library.store.openPosition(entry, article.summary)
                buffer[article.id] = article
                list.openId = entry.id
                livePosition = position
                mutable.update {
                    it.copy(
                        entry = entry, article = article, position = position, loading = false,
                        showingFeed = it.passage?.body == PassageAnchor.Body.feed && article.feedBody != null,
                    )
                }
                schedulePosition(entry.id, FIRST_VISIT)
                launch { library.recordOpened(article) }
                launch { markReadOnOpen(entry) }
                launch { session.highlights.refresh(article.id) }
                // The passage belongs to the version it was saved from.
                if (mutable.value.passage == null) launch { fetchFullTextAutomatically(article) }
                prefetch(entry.id)
            } catch (error: CancellationException) {
                throw error
            } catch (_: PaperError.ExpiredSignIn) {
                library.expired()
            } catch (error: Exception) {
                if (error is PaperError.Unreachable) library.unreachable()
                mutable.update { it.copy(loading = false, issue = error.userMessage) }
            }
        }
    }

    private suspend fun article(id: String): Article {
        buffer[id]?.let { return it }
        library.store.article(id)?.let { return it }
        if (!library.status.value.networkAvailable) throw NotDownloaded()
        return api.article(id).also { library.reached() }
    }

    private suspend fun prefetch(id: String) {
        delay(PREFETCH_DELAY)
        val rows = list.state.value.entries
        val index = rows.indexOfFirst { it.id == id }
        if (index < 0) return
        if (index == rows.lastIndex) list.loadMore()
        val neighbors = listOfNotNull(rows.getOrNull(index + 1)?.id, rows.getOrNull(index - 1)?.id)
        buffer.keys.retainAll(neighbors.toSet() + listOfNotNull(id, mutable.value.nextFolder?.first?.id))
        neighbors.forEach { readAhead(it) }
    }

    private suspend fun readAhead(id: String) {
        if (id in buffer || !library.status.value.online) return
        try {
            buffer[id] = article(id)
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            // Opening the article will report the problem.
        }
    }

    // Moving between articles

    fun move(step: Int) {
        scope.launch {
            val current = mutable.value
            val id = current.entry?.id ?: return@launch
            if (current.isolated || current.closed) return@launch
            val rows = list.state.value.entries
            val index = rows.indexOfFirst { it.id == id }
            val next = rows.getOrNull(index + step)
            val folder = current.nextFolder
            if (index >= 0 && next != null) {
                openNow(next)
            } else if (step > 0 && folder?.request?.current == id) {
                flush()
                list.adopt(folder)
                openNow(folder.first, folder.title)
            }
        }
    }

    fun dismissFolderNotice() = mutable.update { it.copy(folderNotice = null) }

    // Highlights

    fun reveal(passage: PassageAnchor) = mutable.update { it.copy(reveal = Reveal(passage.key, ++reveals)) }

    fun revealed(reveal: Reveal, found: Boolean) {
        mutable.update { if (it.reveal == reveal) it.copy(reveal = null) else it }
        if (!found) list.message("This highlight isn't in the version of the article on screen.")
    }

    /** Another device can add highlights while Paper is in the background. */
    fun refreshHighlights() {
        val id = mutable.value.article?.id ?: return
        scope.launch { session.highlights.refresh(id) }
    }

    // Read, star and labels

    fun toggleRead() = change { if (it.read) ArticleOperation.unread else ArticleOperation.read }
    fun toggleStar() = change { if (it.starred) ArticleOperation.unstar else ArticleOperation.star }

    private fun change(operation: (Entry) -> ArticleOperation) {
        scope.launch {
            val entry = mutable.value.entry ?: return@launch
            apply(entry, operation(entry))
        }
    }

    private fun apply(entry: Entry, operation: ArticleOperation) {
        mutable.update { if (it.entry?.id == entry.id) it.copy(entry = it.entry.applying(operation)) else it }
        list.change(entry, operation)
    }

    private suspend fun markReadOnOpen(entry: Entry) {
        if (entry.read) return
        val settings = session.readingSettings
        if (!settings.current.value.markReadKnown && library.status.value.online) {
            // The shared setting decides. If the server stays quiet, use the last answer.
            withTimeoutOrNull(SETTING_WAIT) { settings.current.first { it.markReadKnown } }
        }
        val current = mutable.value.entry
        if (settings.current.value.autoMarkRead && current?.id == entry.id && !current.read) {
            apply(current, ArticleOperation.read)
        }
    }

    fun labelsChanged(entryId: String, labels: List<ArticleLabel>) {
        scope.launch {
            buffer[entryId]?.let { buffer[entryId] = it.withLabels(labels) }
            mutable.update {
                if (it.article?.id != entryId) it
                else it.copy(entry = it.entry?.copy(labels = labels), article = it.article.withLabels(labels))
            }
        }
    }

    // Full text

    fun showFullText(refresh: Boolean = false) {
        scope.launch {
            val current = mutable.value
            if (current.article?.fullText == true && !refresh) {
                mutable.update { it.copy(showingFeed = false) }
            } else {
                fetchFullText(refresh, automatic = false)
            }
        }
    }

    fun showFeedVersion() {
        scope.launch { mutable.update { it.copy(showingFeed = true, fullTextIssue = null) } }
    }

    fun dismissFullTextIssue() = mutable.update { it.copy(fullTextIssue = null) }

    fun setFullTextMode(mode: FullTextMode) {
        val feed = mutable.value.entry?.feedId ?: return
        session.launchSafely { session.readingSettings.set(ReadingKey.FullText(feed), mode.value) }
    }

    private suspend fun fetchFullTextAutomatically(article: Article) {
        if (!article.supportsFullText || article.fullText || !library.status.value.online) return
        val feed = article.summary.feedId
        val settings = withTimeoutOrNull(SETTING_WAIT) { session.readingSettings.current.first { it.loaded } } ?: return
        val learned = settings.learnedFullText(feed) || library.store.learnedFullText(feed)
        if (settings.fullTextMode(feed).shouldFetch(learned) && attemptedFullText.add(article.id)) {
            fetchFullText(refresh = false, automatic = true)
        }
    }

    private fun fetchFullText(refresh: Boolean, automatic: Boolean) {
        val source = mutable.value.article ?: return
        if (!source.supportsFullText || fullText?.isActive == true) return
        if (!library.status.value.networkAvailable) {
            if (!automatic) mutable.update { it.copy(fullTextIssue = "Connect to load the full article.") }
            return
        }
        mutable.update { it.copy(fetchingFullText = true, fullTextIssue = null) }
        fullText = scope.launch {
            try {
                val fetched = api.fullArticle(source, refresh)
                library.reached()
                // Labels can change while the server extracts the article.
                val full = fetched.withLabels(mutable.value.article?.labels ?: fetched.labels)
                buffer[full.id] = full
                mutable.update {
                    if (it.article?.id != full.id) it
                    else it.copy(article = full, showingFeed = false)
                }
                if (!automatic) library.store.recordManualFullText(full.summary)
                library.recordOpened(full)
            } catch (error: CancellationException) {
                throw error
            } catch (_: PaperError.ExpiredSignIn) {
                library.expired()
            } catch (error: Exception) {
                mutable.update { it.copy(fullTextIssue = "Couldn't load the full article. ${error.userMessage}") }
            } finally {
                mutable.update { if (it.article?.id == source.id) it.copy(fetchingFullText = false) else it }
            }
        }
    }

    // Reading position

    fun scrolled(id: String, fraction: Double) {
        scope.launch {
            if (mutable.value.article?.id != id) return@launch
            livePosition = fraction
            schedulePosition(id, SCROLL_PAUSE)
        }
    }

    private fun schedulePosition(id: String, wait: Long) {
        unsaved = id to livePosition
        visit?.cancel()
        visit = scope.launch {
            delay(wait)
            flush()
        }
    }

    /** Leaving an article or the app saves the last position without waiting for the pause. */
    fun pause() {
        scope.launch { flush() }
    }

    private fun flush() {
        val (id, position) = unsaved ?: return
        unsaved = null
        // A recreated view, after rotation for example, starts from here.
        mutable.update { if (it.article?.id == id) it.copy(position = position) else it }
        session.scope.launch { library.savePosition(position, id) }
        visit?.cancel()
    }

    // Integrations

    fun save(destination: SaveDestination) = act { article ->
        val tags = library.status.value.navigation?.foldersOf(article.summary.feedId).orEmpty().map { it.title }
        val note = api.save(destination, article.url, article.summary.title, tags)
        listOfNotNull("Saved to ${destination.name}.", note?.takeIf { it.isNotBlank() }).joinToString(" ")
    }

    fun sendToWebhook() = act { api.sendToWebhook(it.id) }

    /** Without a selection the draft quotes the article's summary, because Kirby needs some text. */
    fun createKirbyNote(quote: String? = null) {
        val article = mutable.value.displayed ?: return
        if (mutable.value.busy) return
        mutable.update { it.copy(busy = true) }
        val text = quote ?: article.summary.excerpt.ifBlank { article.summary.headline }
        session.launchSafely({ list.message("Couldn't create the Kirby note. ${it.userMessage}") }) {
            try {
                val panel = api.createKirbyNote(article.summary.title, article.url, text)
                list.notify(
                    if (panel == null) LibraryEvent.Message(KIRBY_CREATED)
                    else LibraryEvent.Link(KIRBY_CREATED, "Open Kirby", panel),
                )
            } finally {
                mutable.update { it.copy(busy = false) }
            }
        }
    }

    fun report(issue: ReportIssue, note: String, client: ReportClient) = act {
        api.report(it.id, issue, note.trim(), client)
        "Report submitted"
    }

    private fun act(block: suspend (Article) -> String) {
        val article = mutable.value.displayed ?: return
        if (mutable.value.busy) return
        mutable.update { it.copy(busy = true) }
        session.launchSafely({ list.message(it.userMessage) }) {
            try {
                list.message(block(article))
            } finally {
                mutable.update { it.copy(busy = false) }
            }
        }
    }

    private class NotDownloaded :
        Exception("This article hasn't been downloaded. Connect to your server to open it.")

    private companion object {
        const val KIRBY_CREATED = "Kirby note draft created"
        const val FIRST_VISIT = 1_500L
        const val SCROLL_PAUSE = 800L
        const val PREFETCH_DELAY = 350L
        const val SETTING_WAIT = 5_000L
    }
}
