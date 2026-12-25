package io.github.cliophate.paper.ui

import io.github.cliophate.paper.FakePaper
import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.ArticleOperation
import io.github.cliophate.paper.data.api.EntryPage
import io.github.cliophate.paper.data.api.FolderRequest
import io.github.cliophate.paper.data.api.LibraryAnnotation
import io.github.cliophate.paper.data.api.PaperArticleLink
import io.github.cliophate.paper.data.api.PaperJson
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.ReadingKey
import io.github.cliophate.paper.data.api.RelativeDirection
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.api.ViewCount
import io.github.cliophate.paper.data.sync.LibraryStatus
import io.github.cliophate.paper.eventually
import io.github.cliophate.paper.memoryStore
import io.github.cliophate.paper.testPreferences
import io.github.cliophate.paper.ui.discussion.DiscussionController
import io.github.cliophate.paper.ui.discussion.DiscussionTarget
import io.github.cliophate.paper.ui.highlights.HighlightsController
import io.github.cliophate.paper.ui.library.LibraryController
import io.github.cliophate.paper.ui.library.LibraryEvent
import io.github.cliophate.paper.ui.library.SidebarController
import io.github.cliophate.paper.ui.library.StoryListState
import io.github.cliophate.paper.ui.reader.ReaderController
import io.github.cliophate.paper.ui.reader.ReaderState
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.jsonObject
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

    @Test fun `a star made while the list reloads survives an older page`() {
        paper.syncSupported = false
        paper.add("a")
        start(synced = false)
        runBlocking { session.library.refresh() }
        val asked = CountDownLatch(1)
        val answer = CountDownLatch(1)
        val old = runBlocking { paper.api().entries(Stream.All, unread = true) }
        paper.intercept = { path, request ->
            if (path != "/api/entries" || request.url.queryParameter("unread") != "1") null
            else {
                asked.countDown()
                answer.await(5, TimeUnit.SECONDS)
                FakePaper.json(PaperJson.encodeToString(EntryPage.serializer(), old))
            }
        }
        list.refresh()
        asked.await(5, TimeUnit.SECONDS)
        list.toggleStar(entry("a"))
        eventually { entry("a").starred }
        answer.countDown()
        settled()
        assertTrue(entry("a").starred)
        eventually { paper.stories.getValue("a").starred }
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
        eventually { open.article?.labels?.singleOrNull()?.title == "Coastal surveys" }
        eventually { entry("a").labels?.singleOrNull()?.id == 2 }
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

    @Test fun `the last of several quick taps wins, and the filter carries over`() {
        paper.add("a", starred = true)
        paper.add("b", feed = "feed:2", starred = true)
        paper.add("c", feed = "feed:2")
        start()
        repeat(20) {
            list.open(Stream.Feed("feed:1"))
            list.openRecent()
            list.open(Stream.Starred)
            list.open(Stream.Feed("feed:2"))
        }
        eventually { rows.filter == StoryFilter.of(Stream.Feed("feed:2"), readFilter = ReadFilter.Starred) && ids == listOf("b") && rows.confirmed }
        assertEquals(ReadFilter.Starred, list.readFilter.value)
        eventually { session.preferences.settings.first().readFilter == ReadFilter.Starred }
    }

    @Test fun `offline reading is a detour that doesn't change the filter`() {
        paper.add("a")
        start()
        list.setReadFilter(ReadFilter.Read)
        eventually { rows.filter.readFilter == ReadFilter.Read && rows.confirmed && ids.isEmpty() }
        assertEquals("is:read", paper.requests.last { "/api/entries?" in it }.let { java.net.URLDecoder.decode(it.substringAfter("q=").substringBefore('&').substringBefore(' '), "UTF-8") })
        list.openOffline()
        eventually { rows.filter.readFilter == ReadFilter.Offline && ids == listOf("a") }
        assertEquals(ReadFilter.Read, list.readFilter.value)
        list.open(Stream.All)
        eventually { rows.filter.readFilter == ReadFilter.Read }
    }

    @Test fun `read articles come from this device while offline`() {
        paper.add("a", read = true)
        paper.add("b")
        start()
        network.value = false
        eventually { !status.online }
        list.setReadFilter(ReadFilter.Read)
        eventually { ids == listOf("a") && !rows.loading }
    }

    // Continuing across folders

    private fun folders() {
        paper.folders["folder:2"] = "Harbor" to listOf("feed:2")
        paper.folders["folder:3"] = "Design" to listOf("feed:3")
        paper.feeds["feed:3"] = "Type and Paper"
    }

    @Test fun `reading continues into the next folder with something unread`() {
        folders()
        paper.add("z", feed = "feed:3")
        paper.add("y", feed = "feed:3")
        paper.add("b")
        paper.add("a")
        start()
        runBlocking { session.readingSettings.sync() }
        list.open(Stream.Category("folder:1"))
        eventually { ids == listOf("a", "b") && rows.confirmed }
        reader.open(entry("a"))
        eventually { open.article?.id == "a" }
        assertNull("The folder isn't finished", open.nextFolder)
        reader.move(1)
        eventually { open.article?.id == "b" && open.nextFolder != null }
        assertEquals("Harbor has nothing unread", "Design", open.nextFolder!!.title)
        assertEquals("y", open.nextFolder!!.first.id)
        eventually { paper.stories.getValue("b").read }

        eventually { paper.bodies.any { it.first == "/api/entries/item" && "\"y\"" in it.second } || runBlocking { session.library.store.article("y") } != null }
        reader.move(1)
        eventually { open.article?.id == "y" }
        assertEquals("Design", open.folderNotice)
        assertEquals(StoryFilter.of(Stream.Category("folder:3"), readFilter = ReadFilter.Unread), rows.filter)
        assertEquals(listOf("y", "z"), ids)
        reader.dismissFolderNotice()
        reader.move(1)
        eventually { open.article?.id == "z" }
        assertNull(open.folderNotice)
        reader.move(1)
        assertEquals("There is no folder after this one", "z", open.entry!!.id)
    }

    @Test fun `the next folder also loads from this device`() {
        folders()
        paper.add("z", feed = "feed:3")
        paper.add("a")
        start()
        network.value = false
        eventually { !status.online }
        list.open(Stream.Feed("feed:1"))
        eventually { ids == listOf("a") && !rows.loading }
        reader.open(entry("a"))
        eventually { open.nextFolder?.first?.id == "z" }
        assertTrue(open.nextFolder!!.local)
        reader.move(1)
        eventually { open.article?.id == "z" && ids == listOf("z") }
        assertFalse(rows.confirmed)
    }

    @Test fun `a folder skips pages that queued changes have emptied`() = runBlocking {
        folders()
        repeat(60) { paper.add("n$it", feed = "feed:3") }
        paper.add("a", feed = "feed:1")
        start()
        paper.intercept = { path, _ -> if (path == "/api/entries/state") MockResponse(code = 503) else null }
        val navigation = status.navigation!!
        val request = FolderRequest.of("a", StoryFilter.of(Stream.Category("folder:1"), readFilter = ReadFilter.Unread), navigation, null, true)!!
        (10..59).forEach { session.library.enqueue(session.library.store.entries(Stream.Feed("feed:3"), ReadFilter.All, 60).first { row -> row.id == "n$it" }, ArticleOperation.read) }
        val page = list.loadFolder(request)!!
        assertEquals("n9", page.first.id)
        assertFalse(page.hasMore)
    }

    @Test fun `a caught up folder opens the next source as unread`() {
        folders()
        paper.add("a", read = true)
        paper.add("z", feed = "feed:3")
        start()
        list.open(Stream.Category("folder:1"))
        eventually { rows.caughtUp }
        val next = status.navigation!!.nextUnread(rows.filter.stream)!!
        assertEquals(Stream.Category("folder:3"), next)
        list.openUnread(next)
        eventually { ids == listOf("z") && rows.confirmed }
    }

    // Highlights, Kirby and discussions

    private fun anchor(exact: String, start: Int, body: PassageAnchor.Body = PassageAnchor.Body.feed) =
        PassageAnchor(body, PassageAnchor.Quote(exact, "", ""), PassageAnchor.Position(start, start + exact.length))

    private val highlights by lazy { HighlightsController(session, list) }
    private fun shown(entry: String) = session.highlights.state.value.highlights(entry)

    @Test fun `a highlight and its note reach the server and the library`() = runBlocking {
        paper.add("a")
        start()
        reader.open(entry("a"))
        eventually { open.article?.id == "a" && paper.count("/api/annotations") == 1 }
        highlights.add(anchor("Body", 0), open.article!!)
        eventually { paper.annotations.size == 1 && (shown("a").singleOrNull()?.id ?: 0L) > 0 }
        highlights.editNote(anchor("Body", 0), open.article!!)
        val target = highlights.editor.value!!
        assertNull(target.newHighlight)
        assertTrue(highlights.saveNote("Remember", target, null))
        highlights.closeEditor()
        eventually { paper.annotations.size == 2 }

        highlights.setVisible(true)
        eventually { highlights.state.value.run { !loading && groups.singleOrNull()?.highlights?.singleOrNull()?.notes?.size == 1 } }
        eventually { highlights.state.value.feeds == mapOf("a" to "Field Notes") }
        val group = highlights.state.value.groups.single()
        assertEquals("Title of a", group.title)

        highlights.export()
        val shared = list.events.first() as LibraryEvent.ShareMarkdown
        assertTrue(shared.text, shared.text.startsWith("# Title of a\n\nAlex Example"))
        assertTrue(shared.text.endsWith("> Body\n\nRemember\n"))

        val highlight = group.highlights.single()
        highlights.remove(highlight.shown, highlight.source)
        assertEquals("Its note would be lost, so Paper asks", 2, paper.annotations.size)
        assertEquals(highlight.source, highlights.removal.value)
        highlights.confirmRemoval()
        eventually { paper.annotations.isEmpty() && highlights.state.value.groups.isEmpty() }
    }

    @Test fun `the library searches, pages and works offline`() {
        paper.annotationPage = 2
        val marks = (1..5).map { LibraryAnnotation(it.toLong(), "e$it", anchor = anchor("Quote $it", 0), title = "Story $it", revision = 1) }
        paper.annotations += marks
        start()
        val state = highlights.state
        fun titles() = state.value.groups.map { it.title }
        highlights.setVisible(true)
        eventually { titles() == listOf("Story 5", "Story 4") && !state.value.loading }
        assertTrue(state.value.hasMore)
        highlights.loadMore()
        eventually { titles().size == 4 && !state.value.loading }
        highlights.search("story 1")
        eventually { titles() == listOf("Story 1") && state.value.query == "story 1" && !state.value.loading }
        highlights.search("")
        eventually { titles().size == 4 }

        eventually { runBlocking { session.highlights.savedLibrary() }?.items?.isNotEmpty() == true }
        network.value = false
        eventually { !status.online && state.value.issue != null }
        highlights.search("story 5")
        eventually { titles() == listOf("Story 5") && !state.value.loading }
        assertEquals("Couldn't refresh highlights. Showing the ones saved on this device.", state.value.issue)
    }

    @Test fun `opening a highlight fetches the version it was made in`() {
        paper.add("a")
        paper.add("b")
        start()
        reader.open("a", anchor("Full text", 0, PassageAnchor.Body.full))
        eventually { open.article?.fullText == true }
        assertEquals("full-0-9", open.reveal!!.passage)
        assertTrue(open.isolated)
        reader.revealed(open.reveal!!, true)
        assertNull(open.reveal)
        reader.move(1)
        reader.move(-1)
        reader.reveal(anchor("Full text", 0, PassageAnchor.Body.full))
        eventually { open.reveal != null }
        assertEquals("The list's order doesn't apply here", "a", open.entry!!.id)
        reader.open(entry("b"))
        eventually { open.article?.id == "b" }
        assertFalse(open.isolated)
        assertNull(open.passage)
    }

    @Test fun `Kirby answers with a link to its draft`() = runBlocking {
        paper.add("a")
        start()
        reader.open(entry("a"))
        eventually { open.article != null }
        reader.createKirbyNote("Body of a")
        assertEquals(
            LibraryEvent.Link("Kirby note draft created", "Open Kirby", "https://kirby.example.org/panel/1"), list.events.first(),
        )
        assertTrue(paper.bodies.last { it.first == "/api/notes" }.second.contains(""""quote":"Body of a""""))
        eventually { !open.busy }
        reader.createKirbyNote()
        list.events.first()
        assertTrue("The menu has no selection", paper.bodies.last { it.first == "/api/notes" }.second.contains(""""quote":"Excerpt""""))
        eventually { !open.busy }
        paper.intercept = { path, _ -> if (path == "/api/notes") FakePaper.error(502, "Kirby is down") else null }
        reader.createKirbyNote("Body")
        assertEquals(LibraryEvent.Message("Couldn't create the Kirby note. Kirby is down"), list.events.first())
    }

    @Test fun `a discussion streams, survives a dropped connection and asks once`() {
        paper.add("a")
        start()
        val discussion = DiscussionController(session)
        discussion.open(DiscussionTarget("a", fullText = false, quote = "The tide"))
        discussion.connect()
        eventually { discussion.state.value?.discussion != null }
        assertEquals("test-model", discussion.state.value!!.provider!!.model)
        assertFalse(discussion.state.value!!.canSend)
        discussion.setQuestion("When?")
        assertTrue(discussion.state.value!!.canSend)

        paper.intercept = { path, _ -> if (path == "/api/discussion/message") FakePaper.error(503, "Busy") else null }
        discussion.send()
        eventually { discussion.state.value!!.issue == "Busy" }
        assertEquals("The question stays for another try", "When?", discussion.state.value!!.question)
        paper.intercept = { _, _ -> null }
        eventually { !discussion.state.value!!.sending }
        discussion.send()
        eventually { discussion.state.value!!.discussion!!.busy }
        val ids = paper.bodies.filter { it.first == "/api/discussion/message" }
            .map { PaperJson.parseToJsonElement(it.second).jsonObject.getValue("requestId") }
        assertEquals(2, ids.size)
        assertEquals("A retry repeats the same request", 1, ids.toSet().size)
        eventually { discussion.state.value!!.run { question.isEmpty() && quote.isEmpty() && !sending } }

        val saved = paper.discussion!!
        paper.events = "event: delta\ndata: {\"entryId\":\"a\",\"revision\":${saved.revision + 1}," +
            "\"messageId\":\"${saved.messages.last().id}\",\"delta\":\"At noon [P1].\"}\n\n"
        eventually { discussion.state.value?.discussion?.messages?.lastOrNull()?.text == "At noon [P1]." }
        discussion.disconnect()
        paper.discussion = saved.copy(messages = saved.messages.map { it.copy(status = "complete") }, revision = saved.revision + 9)
        paper.events = ""
        discussion.connect()
        eventually { !discussion.state.value!!.discussion!!.busy }
        discussion.delete()
        eventually { discussion.state.value == null }
        assertNull(paper.discussion)
    }

    @Test fun `the sidebar counts what the navigation leaves out while it is visible`() {
        paper.views["11"] = "Long reads"
        paper.add("a", starred = true, labels = setOf(2))
        paper.add("b", feed = "feed:2")
        start()
        val sidebar = SidebarController(session, list.readFilter)
        Thread.sleep(100)
        assertEquals(0, paper.count("/api/views/counts"))
        sidebar.setVisible(true)
        eventually { sidebar.state.value.counts.views["11"] == ViewCount(2) }
        assertNull("Only Starred needs them", sidebar.state.value.counts.stars)
        list.setReadFilter(ReadFilter.Starred)
        eventually { sidebar.state.value.counts.stars == mapOf(Stream.All to 1, Stream.Feed("feed:1") to 1, Stream.Label(2) to 1) }
        eventually { sidebar.state.value.counts.views["11"] == ViewCount(1) }
        list.setReadFilter(ReadFilter.All)
        eventually { rows.filter.readFilter == ReadFilter.All && rows.entries.any { it.id == "a" } }
        list.toggleStar(entry("a"))
        list.setReadFilter(ReadFilter.Starred)
        eventually { sidebar.state.value.counts.stars?.get(Stream.Feed("feed:1")) == null }
        sidebar.toggleViews()
        eventually { sidebar.state.value.counts.views.isEmpty() }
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
