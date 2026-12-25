package io.github.cliophate.paper.sync

import io.github.cliophate.paper.FakePaper
import io.github.cliophate.paper.data.api.ArticleLabel
import io.github.cliophate.paper.data.api.ArticleOperation
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.local.ListCursor
import io.github.cliophate.paper.data.local.OfflineStore
import io.github.cliophate.paper.data.local.OfflineWindow
import io.github.cliophate.paper.data.sync.SyncEngine
import io.github.cliophate.paper.memoryStore
import java.util.Random
import kotlinx.coroutines.runBlocking
import mockwebserver3.MockResponse
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class SyncEngineTest {
    private val paper = FakePaper()
    private var now = 1_000_000L
    private var store = memoryStore { now }
    private val api = paper.api()

    private fun use(window: OfflineWindow = OfflineWindow(), byteLimit: Long = OfflineStore.BYTE_LIMIT) {
        store.close()
        store = memoryStore(window, byteLimit) { now }
    }

    private suspend fun sync(expedite: Boolean = false, downloads: Boolean = true) =
        SyncEngine(store, api).sync(expedite, downloads)

    private suspend fun ids(stream: Stream = Stream.All, filter: ReadFilter = ReadFilter.All, limit: Int = 100) =
        store.entries(stream, filter, limit).map { it.id }

    @After fun close() {
        store.close()
        paper.close()
    }

    @Test fun `first sync mirrors lists, navigation and bodies`() = runBlocking {
        paper.add("old", read = true)
        paper.add("star", feed = "feed:2", read = true, starred = true, labels = setOf(2))
        paper.add("new")
        sync()

        assertEquals(listOf("new", "star", "old"), ids())
        assertEquals(listOf("new"), ids(filter = ReadFilter.Unread))
        assertEquals(listOf("star"), ids(filter = ReadFilter.Starred))
        assertEquals(listOf("new", "old"), ids(Stream.Category("folder:1")))
        assertEquals(listOf("star"), ids(Stream.Feed("feed:2")))
        assertEquals(listOf("star"), ids(Stream.Label(2)))
        assertEquals(listOf("new", "star"), ids(filter = ReadFilter.Offline))
        assertEquals("<p>Body of new</p>", store.article("new")!!.contentHtml)
        assertNull("Read articles aren't downloaded", store.article("old"))
        val snapshot = store.snapshot()
        assertTrue(snapshot.hasLocalLists)
        assertEquals(1, snapshot.navigation!!.unread)
        assertEquals(2, snapshot.usage.articles)
        assertTrue(snapshot.usage.bytes > 0)
    }

    @Test fun `later syncs only fetch what changed`() = runBlocking {
        paper.add("a")
        paper.add("b")
        sync()
        paper.requests.clear()
        sync()
        assertEquals("One conditional poll", listOf("/api/sync/changes"), paper.requests.map { it.substringAfter(' ').substringBefore('?') })

        paper.edit("a") { read = true; labels = setOf(2) }
        paper.delete("b")
        paper.add("c", feed = "feed:2")
        sync()
        assertEquals(listOf("c", "a"), ids())
        assertEquals(listOf("a"), ids(Stream.Label(2)))
        assertEquals("Coastal surveys", store.entries(Stream.Label(2), ReadFilter.All, 1).single().labels!!.single().title)
        assertNotNull(store.article("c"))
        assertNull(store.article("a"))
        assertEquals(1, store.snapshot().navigation!!.unread)
    }

    @Test fun `pages with tied timestamps lose nothing`() = runBlocking {
        paper.add("seed")
        sync()
        repeat(7) { paper.add("tied-$it") }
        paper.stories.values.filter { it.id != "seed" }.forEach { it.modified = paper.clock }
        paper.maxPage = 2
        sync()
        assertEquals(8, ids().size)
    }

    @Test fun `a reset rebuilds the library but keeps queued changes`() = runBlocking {
        paper.add("a")
        paper.add("gone")
        sync()
        store.enqueue(store.entries(Stream.All, ReadFilter.All, 10).first { it.id == "a" }, ArticleOperation.star)
        paper.stories.remove("gone")
        paper.resetBefore = paper.clock + 10
        paper.clock += 20
        sync()
        assertEquals(listOf("a"), ids())
        assertTrue(paper.stories.getValue("a").starred)
        assertTrue(store.edits().isEmpty())
    }

    @Test fun `an interrupted first download resumes from its page`() = runBlocking {
        use(OfflineWindow(unread = 600))
        repeat(520) { paper.add("a$it") }
        paper.intercept = { path, request ->
            if (path == "/api/entries" && request.url.queryParameter("continuation") == "newest|250") MockResponse(code = 503) else null
        }
        assertThrows(PaperError.Server::class.java) { runBlocking { sync() } }
        assertEquals(250, store.entries(Stream.Feed("feed:1"), ReadFilter.Unread, 600).size)
        paper.intercept = { _, _ -> null }
        paper.requests.clear()
        sync()
        assertEquals(520, ids(limit = 600).size)
        assertTrue(paper.requests.first { "/api/entries?" in it }.contains("continuation=newest%7C250"))
    }

    @Test fun `an oldest-first server still fills the window with the newest`() = runBlocking {
        use(OfflineWindow(unread = 3, recentRead = 2))
        paper.order = "oldest"
        repeat(6) { paper.add("unread-$it") }
        repeat(4) { paper.add("read-$it", read = true) }
        sync()
        assertEquals(listOf("unread-3", "unread-4", "unread-5"), ids(filter = ReadFilter.Unread))
        assertEquals(listOf("read-2", "read-3"), ids().filter { it.startsWith("read") })
    }

    @Test fun `queued changes survive an outage and then reach the server`() = runBlocking {
        paper.add("a")
        paper.add("b")
        sync()
        val entry = store.entries(Stream.All, ReadFilter.All, 10).first { it.id == "a" }
        store.enqueue(entry, ArticleOperation.read)
        store.enqueue(entry, ArticleOperation.star)

        assertEquals("Lists show the change at once", listOf("b"), ids(filter = ReadFilter.Unread))
        assertEquals("So do the counts", 1, store.snapshot().navigation!!.unread)
        assertEquals(1, store.snapshot().navigation!!.starred)
        assertEquals(2, store.snapshot().pendingCount)

        paper.intercept = { path, _ -> if (path.startsWith("/api/entries/")) MockResponse(code = 503) else null }
        sync()
        assertEquals(2, store.snapshot().pendingCount)
        assertNull("Backing off", store.nextEdit(emptySet(), expedite = false))
        paper.intercept = { _, _ -> null }
        sync(expedite = true)
        assertEquals(0, store.snapshot().pendingCount)
        assertTrue(paper.stories.getValue("a").run { read && starred })
        assertEquals("Read before star", listOf("read", "star"), paper.bodies.filter { it.first == "/api/entries/state" }
            .map { Regex("\"operation\":\"(\\w+)\"").find(it.second)!!.groupValues[1] })
    }

    @Test fun `an unrelated change on another device is not a conflict`() = runBlocking {
        paper.add("a")
        sync()
        store.enqueue(store.entries(Stream.All, ReadFilter.All, 1).single(), ArticleOperation.star)
        paper.edit("a") { read = true }
        sync()
        assertTrue(paper.stories.getValue("a").run { read && starred })
        assertNull(store.notice())
    }

    @Test fun `a revision race retries against the new state`() = runBlocking {
        paper.add("a")
        sync()
        store.enqueue(store.entries(Stream.All, ReadFilter.All, 1).single(), ArticleOperation.star)
        var raced = false
        paper.intercept = { path, _ ->
            if (path == "/api/entries/state" && !raced) {
                raced = true
                paper.edit("a") { read = true }
            }
            null
        }
        sync()
        assertTrue(paper.stories.getValue("a").run { read && starred })
        assertEquals(2, paper.count("/api/entries/state"))
        assertEquals(0, store.snapshot().pendingCount)
    }

    @Test fun `an edit the server already has is not a conflict`() = runBlocking {
        paper.add("a")
        sync()
        val entry = store.entries(Stream.All, ReadFilter.All, 1).single()
        store.enqueue(entry, ArticleOperation.read)
        store.enqueue(entry, ArticleOperation.unread)
        paper.edit("a") { read = true }
        sync()
        assertFalse("The later unread still applies", paper.stories.getValue("a").read)
        assertNull(store.notice())
        assertTrue(store.edits().isEmpty())
    }

    @Test fun `the server wins a conflict on the same field and other fields still sync`() = runBlocking {
        paper.add("a")
        sync()
        val entry = store.entries(Stream.All, ReadFilter.All, 1).single()
        // This device last saw the article unread and wants it to stay that way.
        store.enqueue(entry, ArticleOperation.unread)
        store.enqueue(entry, ArticleOperation.star)
        paper.edit("a") { read = true }
        store.edits().first().let { assertFalse(it.baseRead) }
        sync()
        assertTrue("The other device's read stays", paper.stories.getValue("a").read)
        assertTrue("The star is a separate field", paper.stories.getValue("a").starred)
        assertEquals("Paper kept the server's read status for \"Title of a\" after it changed on another device.", store.notice())
        assertTrue(store.edits().isEmpty())
        store.dismissNotice()
        assertNull(store.notice())
    }

    @Test fun `a deleted article takes its edits with it`() = runBlocking {
        paper.add("a")
        paper.add("b")
        sync()
        store.enqueue(store.entries(Stream.All, ReadFilter.All, 10).first { it.id == "a" }, ArticleOperation.star)
        paper.delete("a")
        sync()
        assertTrue(store.edits().isEmpty())
        assertEquals("An article with pending changes was removed from the server.", store.notice())
    }

    @Test fun `a rejected change waits for the owner`() = runBlocking {
        paper.add("a")
        sync()
        store.enqueue(store.entries(Stream.All, ReadFilter.All, 1).single(), ArticleOperation.star)
        paper.intercept = { path, _ -> if (path == "/api/entries/state") FakePaper.error(400, "Not allowed here") else null }
        sync()
        assertEquals("Not allowed here", store.snapshot().queueIssue)
        assertNull(store.nextAttempt())
        sync(expedite = true)
        assertEquals("Not resent on its own", 1, paper.count("/api/entries/state"))
        paper.intercept = { _, _ -> null }
        store.retryFailedEdits()
        sync()
        assertTrue(paper.stories.getValue("a").starred)
    }

    @Test fun `expiry stops the pass and keeps the queue`() = runBlocking {
        paper.add("a")
        sync()
        store.enqueue(store.entries(Stream.All, ReadFilter.All, 1).single(), ArticleOperation.star)
        paper.loginEnabled = true
        assertThrows(PaperError.ExpiredSignIn::class.java) { runBlocking { sync() } }
        assertEquals(1, store.edits().size)
    }

    @Test fun `an older server stays in online mode`() = runBlocking {
        paper.syncSupported = false
        paper.add("a")
        sync()
        assertEquals(false, store.supported)
        assertFalse(store.snapshot().hasLocalLists)
        assertEquals(1, paper.requests.size)
    }

    @Test fun `the article cap keeps stars and the newest unread`() = runBlocking {
        store.articleCap = 3
        paper.add("star", read = true, starred = true)
        repeat(5) { paper.add("a$it") }
        sync()
        assertEquals(setOf("star", "a4", "a3"), ids(filter = ReadFilter.Offline).toSet())
        store.changeCap(1)
        assertEquals(listOf("star"), ids(filter = ReadFilter.Offline))
        store.changeCap(3)
        paper.add("a5")
        sync()
        assertEquals(setOf("star", "a5", "a4"), ids(filter = ReadFilter.Offline).toSet())
    }

    @Test fun `the byte limit evicts before stars`() = runBlocking {
        use(byteLimit = 1_500)
        // Random text doesn't compress, so each body costs about 600 bytes.
        val random = Random(7)
        fun noise() = (1..700).map { ('a' + random.nextInt(26)) }.joinToString("")
        paper.add("star", read = true, starred = true).body = noise()
        repeat(4) { paper.add("a$it").body = noise() }
        sync()
        val saved = ids(filter = ReadFilter.Offline)
        assertTrue("star" in saved)
        assertTrue(store.usage().bytes <= 1_500)
        assertTrue(saved.size in 1..2)
    }

    @Test fun `bodies larger than a cursor window round trip`() = runBlocking {
        val random = Random(3)
        val body = buildString { repeat(4_000_000) { append('!' + random.nextInt(90)) } }.replace('<', 'x')
        paper.add("big").body = body
        sync()
        assertTrue(store.usage().bytes > 2_000_000)
        assertEquals(body, store.article("big")!!.contentHtml)
    }

    @Test fun `full text survives auto-read and a late feed download`() = runBlocking {
        paper.add("a")
        sync()
        val feed = store.article("a")!!
        val full = api.fullArticle(feed, refresh = false)
        assertTrue(store.cacheOpened(full))
        store.enqueue(full.summary, ArticleOperation.read)
        store.prune()
        store.saveArticles(listOf(feed))
        val saved = store.article("a")!!
        assertEquals("<p>Full text</p>", saved.contentHtml)
        assertEquals("<p>Body of a</p>", saved.feedVersion!!.contentHtml)
        assertTrue(saved.summary.read)
    }

    @Test fun `the window stays bounded around queued edits and stars`() = runBlocking {
        use(OfflineWindow(unread = 2, starred = 5, recentRead = 1))
        repeat(2) { paper.add("a$it") }
        paper.add("star", read = true, starred = true)
        sync()
        store.enqueue(store.entries(Stream.All, ReadFilter.All, 10).first { it.id == "a0" }, ArticleOperation.read)
        repeat(4) { paper.add("b$it") }
        paper.intercept = { path, _ -> if (path == "/api/entries/offline-state") MockResponse(code = 503) else null }
        sync()
        assertTrue(ids().containsAll(listOf("a0", "star", "b2", "b3")))
        assertFalse("b0" in ids())
    }

    @Test fun `pagination keeps its place when the boundary row changes`() = runBlocking {
        repeat(6) { paper.add("a$it") }
        sync()
        val first = store.entries(Stream.All, ReadFilter.Unread, 3)
        store.enqueue(first.last(), ArticleOperation.read)
        val second = store.entries(Stream.All, ReadFilter.Unread, 3, ListCursor(first.last()))
        assertEquals(listOf("a2", "a1", "a0"), second.map { it.id })
    }

    @Test fun `clearing removes downloads, keeps pending work and doesn't refill`() = runBlocking {
        paper.add("a")
        sync()
        val entry = store.entries(Stream.All, ReadFilter.All, 1).single()
        store.enqueue(entry, ArticleOperation.star)
        store.savePosition(0.4, "a")
        store.clear()
        assertEquals(0, store.usage().articles)
        assertEquals(1, store.snapshot().pendingCount)
        assertEquals(1, store.pendingPositions())
        sync(downloads = false)
        assertTrue(paper.stories.getValue("a").starred)
        assertEquals(0, store.usage().articles)
        sync()
        assertEquals(1, store.usage().articles)
    }

    @Test fun `resolving an edit and mirroring bulk read update saved navigation counts immediately`() = runBlocking {
        paper.add("a", feed = "feed:1")
        paper.add("b", feed = "feed:2")
        sync()
        assertEquals(2, store.snapshot().navigation!!.unread)

        val first = store.entries(Stream.Feed("feed:1"), ReadFilter.Unread, 10).single()
        store.enqueue(first, ArticleOperation.read)
        assertEquals(0, store.snapshot().navigation!!.unreadCount(Stream.Category("folder:1")))

        val edit = store.nextEdit(emptySet(), expedite = true)!!
        store.resolve(edit, paper.api().update(edit.entry, ArticleOperation.read, io.github.cliophate.paper.data.api.OfflineState(read = false, starred = false, stateRevision = first.stateRevision)))
        assertEquals(0, store.snapshot().navigation!!.unreadCount(Stream.Category("folder:1")))
        assertEquals(1, store.snapshot().navigation!!.unread)

        store.mirrorRead(listOf("b"), read = true, wholeStream = Stream.Feed("feed:2"))
        assertEquals(0, store.snapshot().navigation!!.unread)
        assertEquals(0, store.snapshot().navigation!!.unreadCount(Stream.Feed("feed:2")))
    }

    @Test fun `label edits reach saved lists and articles`() = runBlocking {
        paper.add("a", labels = setOf(2))
        sync()
        assertEquals(listOf("Coastal surveys"), store.article("a")!!.labels.map { it.title })
        store.updateLabels(listOf(ArticleLabel("New", 9)), "a")
        assertEquals(listOf("New"), store.article("a")!!.labels.map { it.title })
        assertEquals(emptyList<String>(), ids(Stream.Label(2)))
        assertEquals(listOf("a"), ids(Stream.Label(9)))
    }

    @Test fun `positions replay against the visit's own base`() = runBlocking {
        paper.add("a")
        sync()
        val entry = store.entries(Stream.All, ReadFilter.All, 1).single()
        assertEquals(0.0, store.openPosition(entry, entry), 0.0)
        store.savePosition(0.3, "a")
        store.replayPositions(api)
        assertEquals(0.3, paper.positions.getValue("a").first, 0.0)
        store.savePosition(0.6, "a")
        store.replayPositions(api)
        assertEquals("The second save builds on the first", 0.6, paper.positions.getValue("a").first, 0.0)

        // Another device reads further. This device's stale base must not overwrite it.
        paper.positions["a"] = 0.9 to "2027-01-01T00:00:00.000Z"
        store.savePosition(0.1, "a")
        store.replayPositions(api)
        assertEquals(0.9, paper.positions.getValue("a").first, 0.0)
        assertEquals(0.9, store.positions(listOf(entry)).getValue("a"), 0.0)
        assertEquals(0, store.pendingPositions())
    }
}
