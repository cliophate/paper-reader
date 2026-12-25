package io.github.cliophate.paper.ui

import io.github.cliophate.paper.FakePaper
import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.PaperArticleLink
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.ReadingKey
import io.github.cliophate.paper.data.api.RelativeDirection
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.sync.LibraryStatus
import io.github.cliophate.paper.eventually
import io.github.cliophate.paper.memoryStore
import io.github.cliophate.paper.testPreferences
import io.github.cliophate.paper.ui.library.LibraryController
import io.github.cliophate.paper.ui.library.LibraryEvent
import io.github.cliophate.paper.ui.library.StoryListState
import io.github.cliophate.paper.ui.reader.ReaderController
import io.github.cliophate.paper.ui.reader.ReaderState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import mockwebserver3.MockResponse
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The list and the reader against a live fake server, a real store and the real sync engine. */
@RunWith(RobolectricTestRunner::class)
class ControllerTest {
    @get:Rule val folder = TemporaryFolder()
    private val paper = FakePaper()
    private val network = MutableStateFlow(true)
    private var expired = false
    private val session by lazy {
        PaperSession(paper.api(), memoryStore(), testPreferences(folder.root), network) { expired = true }
    }
    private val list by lazy { LibraryController(session) }
    private val reader by lazy { ReaderController(session, list) }

    private val rows: StoryListState get() = list.state.value
    private val ids get() = rows.entries.map { it.id }
    private val status: LibraryStatus get() = session.library.status.value
    private val open: ReaderState get() = reader.state.value

    private fun start(synced: Boolean = true) {
        runBlocking { session.open() }
        session.start()
        if (synced) runBlocking { assertTrue(status.issue, session.library.refreshAll()) }
        list
        settled()
    }

    private fun settled() = eventually { !rows.loading }
    private fun entry(id: String) = rows.entries.first { it.id == id }

    @After fun close() {
        runBlocking { session.close() }
        paper.close()
    }

    @Test fun `reading a row keeps it visible until the next refresh`() {
        paper.add("a")
        paper.add("b")
        start()
        assertEquals(ReadFilter.Unread, rows.filter.readFilter)
        assertTrue(rows.confirmed)
        list.toggleRead(entry("b"))
        eventually { paper.stories.getValue("b").read }
        assertEquals(listOf("b", "a"), ids)
        assertTrue(entry("b").read)
        eventually { status.navigation?.unread == 1 && status.pendingCount == 0 }
        list.refresh()
        eventually { ids == listOf("a") }
        list.toggleRead(entry("a"))
        eventually { rows.caughtUp }
    }

    @Test fun `offline lists, edits and reconnecting`() {
        paper.add("a")
        paper.add("b", feed = "feed:2")
        start()
        network.value = false
        eventually { !status.online }
        list.open(Stream.Feed("feed:2"))
        eventually { ids == listOf("b") && !rows.loading }
        assertFalse(rows.confirmed)
        assertNull(rows.issue)
        list.toggleStar(entry("b"))
        eventually { status.pendingCount == 1 }
        assertTrue(entry("b").starred)
        assertFalse(paper.stories.getValue("b").starred)
        list.show(StoryFilter.of(Stream.View("1")))
        eventually { rows.issue != null }

        network.value = true
        eventually { paper.stories.getValue("b").starred && status.pendingCount == 0 }
        list.setReadFilter(ReadFilter.All)
        list.open(Stream.Starred)
        eventually { ids == listOf("b") && rows.confirmed }
    }

    @Test fun `the offline filter lists and searches downloads without the server`() {
        paper.add("tide")
        paper.add("harbor")
        paper.add("read", read = true)
        start()
        paper.requests.clear()
        list.setReadFilter(ReadFilter.Offline)
        eventually { ids == listOf("harbor", "tide") && !rows.loading }
        list.search("TIDE")
        eventually { ids == listOf("tide") && !rows.loading }
        assertEquals(0, paper.count("/api/entries"))
    }

    @Test fun `pages follow the server's cursor without repeats`() {
        repeat(120) { paper.add("a$it") }
        start()
        assertEquals(50, rows.entries.size)
        list.loadMore()
        eventually { rows.entries.size == 100 && !rows.loading }
        list.loadMore()
        list.loadMore()
        eventually { rows.entries.size == 120 && !rows.loading }
        assertFalse(rows.hasMore)
        assertEquals(120, ids.toSet().size)
    }

    @Test fun `changing the order reloads from the server`() {
        paper.add("a")
        paper.add("b")
        start()
        assertEquals("newest", rows.order)
        list.setOrder("oldest")
        eventually { ids == listOf("a", "b") && rows.order == "oldest" }
    }

    @Test fun `marking all read asks first and can be undone`() = runBlocking {
        paper.add("a")
        paper.add("b")
        start()
        list.askToMarkAllRead()
        eventually { list.prompt.value != null }
        assertEquals(2, list.prompt.value!!.count)
        assertFalse(paper.stories.getValue("a").read)
        list.confirmMarkAllRead()
        val event = list.events.first() as LibraryEvent.MarkedRead
        assertEquals(2, event.count)
        eventually { status.navigation?.unread == 0 && rows.entries.all { it.read } }
        list.undoMarkRead(event)
        eventually { status.navigation?.unread == 2 && rows.entries.size == 2 && rows.entries.none { it.read } }
        Unit
    }

    @Test fun `bulk changes wait for queued edits`() = runBlocking {
        paper.add("a")
        start()
        paper.intercept = { path, _ -> if (path == "/api/entries/state") MockResponse(code = 503) else null }
        list.toggleStar(entry("a"))
        eventually { status.pendingCount == 1 }
        list.markRelative(entry("a"), RelativeDirection.below)
        assertEquals("Sync pending changes before marking articles as read.", (list.events.first() as LibraryEvent.Message).text)
        assertEquals(0, paper.count("/api/streams/mark-relative-read"))
    }

    @Test fun `mark above and below report what changed`() = runBlocking {
        paper.add("a")
        paper.add("b")
        paper.add("c")
        start()
        paper.intercept = { path, _ ->
            if (path != "/api/streams/mark-relative-read") null
            else {
                paper.edit("a") { read = true }
                FakePaper.json("""{"ok":true,"count":1,"undoToken":"u"}""")
            }
        }
        list.markRelative(entry("b"), RelativeDirection.below)
        val event = list.events.first() as LibraryEvent.MarkedRead
        assertEquals(listOf("a"), event.ids)
        val body = paper.bodies.last { it.first == "/api/streams/mark-relative-read" }.second
        assertTrue(body.contains(""""anchorId":"b","direction":"below","unreadOnly":true"""))
        eventually { entry("a").read && !entry("c").read }
    }

    @Test fun `without sync support a failed write rolls back`() {
        paper.syncSupported = false
        paper.add("a")
        start(synced = false)
        runBlocking { session.library.refresh() }
        list.refresh()
        eventually { ids == listOf("a") && status.supported == false }
        paper.intercept = { path, _ -> if (path == "/api/entries/state") FakePaper.error(500, "Down") else null }
        list.toggleStar(entry("a"))
        eventually { paper.count("/api/entries/state") == 1 && !entry("a").starred }
        paper.intercept = { _, _ -> null }
        list.toggleStar(entry("a"))
        eventually { paper.stories.getValue("a").starred && entry("a").starred }
    }

    @Test fun `opening an article marks it read, saves the visit and reads ahead`() {
        paper.add("a")
        paper.add("b")
        start()
        runBlocking { session.readingSettings.sync() }
        reader.open(entry("b"))
        eventually { open.article?.id == "b" && open.entry!!.read }
        eventually { paper.stories.getValue("b").read }
        reader.scrolled("b", 0.42)
        eventually { paper.positions["b"]?.first == 0.42 }

        reader.move(1)
        eventually { open.article?.id == "a" }
        reader.move(-1)
        eventually { open.article?.id == "b" }
        assertEquals("The reader returns to where it was", 0.42, open.position, 0.0)
        assertEquals("Read rows stay so Previous works", listOf("b", "a"), ids)
    }

    @Test fun `manual mode leaves opened articles unread`() {
        paper.add("a")
        paper.intercept = { path, _ ->
            if (path == "/api/settings/reading") {
                FakePaper.json("""{"revision":1,"generation":0,"values":{"markRead":{"value":"manual","revision":1,"token":"t"}}}""")
            } else {
                null
            }
        }
        start()
        runBlocking { session.readingSettings.sync() }
        reader.open(entry("a"))
        eventually { open.article != null }
        reader.toggleStar()
        eventually { paper.stories.getValue("a").starred }
        assertFalse(paper.stories.getValue("a").read)
    }

    @Test fun `full text replaces the feed body and can be reverted`() {
        paper.add("a")
        start()
        reader.open(entry("a"))
        eventually { open.article != null }
        reader.showFullText()
        eventually { open.displayed?.contentHtml == "<p>Full text</p>" && !open.fetchingFullText }
        reader.showFeedVersion()
        eventually { open.displayed?.contentHtml == "<p>Body of a</p>" }
        val fetches = paper.count("/api/fulltext")
        reader.showFullText()
        eventually { open.displayed?.fullText == true }
        assertEquals("The fetched text is reused", fetches, paper.count("/api/fulltext"))
    }

    @Test fun `a feed set to always fetches full text once`() {
        paper.add("a")
        paper.intercept = { path, _ ->
            if (path == "/api/settings/reading") {
                FakePaper.json("""{"revision":1,"generation":0,"values":{"fullText:feed:1":{"value":"always","revision":1,"token":"t"}}}""")
            } else {
                null
            }
        }
        start()
        runBlocking { session.readingSettings.sync() }
        assertEquals("always", session.readingSettings.current.value.value(ReadingKey.FullText("feed:1")))
        reader.open(entry("a"))
        eventually { open.displayed?.fullText == true }
        assertEquals(1, paper.count("/api/fulltext"))
    }

    @Test fun `downloaded articles open offline and others explain themselves`() {
        paper.add("a")
        paper.add("old", read = true)
        start()
        network.value = false
        eventually { !status.online }
        reader.open(entry("a"))
        eventually { open.article?.id == "a" }
        reader.open(PaperArticleLink.ById("old"))
        eventually { open.issue == "This article hasn't been downloaded. Connect to your server to open it." }
    }

    @Test fun `labels update the reader, the list and the store`() = runBlocking {
        paper.add("a")
        start()
        reader.open(entry("a"))
        eventually { open.article != null }
        paper.intercept = { path, _ ->
            if (path.endsWith("/labels")) FakePaper.json("""{"labels":[{"id":2,"title":"Coastal surveys"}]}""") else null
        }
        val labels = list.editLabels("a") { attachLabel("a", 2) }!!
        reader.labelsChanged("a", labels)
        eventually { open.article!!.labels.single().title == "Coastal surveys" }
        eventually { entry("a").labels!!.single().id == 2 }
        assertEquals(2, session.library.store.article("a")!!.labels.single().id)
    }

    @Test fun `recent reading works from its last copy offline`() {
        paper.add("a", read = true)
        paper.add("b")
        start()
        list.openRecent()
        eventually { ids == listOf("a") && rows.confirmed }
        network.value = false
        eventually { !status.online }
        list.open(Stream.All)
        list.openRecent()
        eventually { ids == listOf("a") && !rows.confirmed && !rows.loading }
        assertNull(rows.issue)
    }

    @Test fun `the last of several quick taps wins`() {
        paper.add("a")
        paper.add("b", feed = "feed:2")
        start()
        repeat(20) {
            list.open(Stream.Feed("feed:1"))
            list.openRecent()
            list.open(Stream.Starred)
            list.open(Stream.Feed("feed:2"))
        }
        eventually { rows.filter == StoryFilter.of(Stream.Feed("feed:2"), readFilter = ReadFilter.Unread) && ids == listOf("b") && rows.confirmed }
    }

    @Test fun `closing waits for work that still uses the database`() {
        repeat(30) { paper.add("a$it") }
        start()
        repeat(30) { list.toggleStar(entry("a$it")) }
        list.refresh()
        runBlocking { session.close() }
        assertTrue(session.scope.coroutineContext.job.isCompleted)
        assertNull(status.issue)
    }

    @Test fun `an expired token ends the session from any screen`() {
        paper.add("a")
        start()
        paper.loginEnabled = true
        list.refresh()
        eventually { expired }
    }
}
