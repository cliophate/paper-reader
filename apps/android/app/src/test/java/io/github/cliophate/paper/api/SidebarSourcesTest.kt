package io.github.cliophate.paper.api

import io.github.cliophate.paper.FakePaper
import io.github.cliophate.paper.data.api.Feed
import io.github.cliophate.paper.data.api.Folder
import io.github.cliophate.paper.data.api.FolderRequest
import io.github.cliophate.paper.data.api.NavigationSnapshot
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperLabel
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.SavedView
import io.github.cliophate.paper.data.api.SidebarCounts
import io.github.cliophate.paper.data.api.SidebarSources
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.api.ViewCount
import io.github.cliophate.paper.ui.library.labelCount
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class SidebarSourcesTest {
    private val paper = FakePaper()

    @After fun close() = paper.close()

    private fun feed(id: String, unread: Int) = Feed(id, id.uppercase(), "", unread)
    private fun folder(id: String, vararg feeds: Feed) = Folder(id, id.uppercase(), feeds.sumOf { it.unread }, feeds.toList())
    private fun navigation(folders: List<Folder>, loose: List<Feed> = emptyList(), starred: Int = 0) =
        NavigationSnapshot(folders.sumOf { it.unread } + loose.sumOf { it.unread }, starred, folders, loose, emptyList())

    @Test fun `each source shows once and empty ones hide`() {
        val first = feed("first", 2)
        val second = feed("second", 0)
        val library = navigation(listOf(folder("folder", first)), listOf(first, second), starred = 3)

        val all = SidebarSources(library, ReadFilter.All, null)
        assertEquals(listOf(second), all.feeds)
        assertEquals(listOf(first), all.folders.single().feeds)
        assertTrue("All has no counts", all.counts.isEmpty())
        assertEquals(all.feeds, SidebarSources(library, ReadFilter.Read, null).feeds)

        val unread = SidebarSources(library, ReadFilter.Unread, null)
        assertEquals("folder", unread.folders.single().id)
        assertTrue(unread.feeds.isEmpty())
        assertEquals(2, unread.counts[Stream.Category("folder")])

        val stars = SidebarSources(library, ReadFilter.Starred, mapOf(Stream.Feed("second") to 3))
        assertTrue(stars.folders.isEmpty())
        assertEquals(listOf(second), stars.feeds)
        assertEquals(3, stars.counts[Stream.Feed("second")])
        assertEquals("Unknown counts hide nothing", 1, SidebarSources(library, ReadFilter.Starred, null).folders.size)
        assertTrue(SidebarSources(library, ReadFilter.Starred, emptyMap()).isEmpty)
    }

    @Test fun `a folder counts a feed it shares with an earlier folder`() {
        val shared = feed("shared", 1)
        val library = navigation(listOf(folder("one", shared), folder("two", shared, feed("b", 0))))
        val stars = SidebarSources(library, ReadFilter.Starred, mapOf(Stream.Feed("shared") to 2))
        assertEquals(listOf(listOf(shared), emptyList()), stars.folders.map { it.feeds })
        assertEquals(2, stars.counts[Stream.Category("two")])
    }

    @Test fun `unread hides empty folders even when the server count is stale or feeds were already shown`() {
        val shared = feed("shared", 2)
        val stale = Folder("stale", "Stale", unread = 3, feeds = listOf(feed("empty-feed", 0)))
        val empty = Folder("empty", "Empty", unread = 0, feeds = emptyList())
        val sharedOnly = Folder("dup", "Shared only", unread = 2, feeds = listOf(shared))
        val library = navigation(listOf(folder("one", shared), stale, empty, sharedOnly))

        val unread = SidebarSources(library, ReadFilter.Unread, null)
        assertEquals(listOf("one"), unread.folders.map { it.id })
        assertEquals(listOf(shared), unread.folders.single().feeds)
        assertEquals(2, unread.counts[Stream.Category("one")])
    }

    @Test fun `clearing unread zeroes the folder and removes it from unread sources`() {
        val library = navigation(listOf(folder("one", feed("a", 5)), folder("two", feed("b", 2))))
        val cleared = library.clearingUnread(Stream.Category("one"))
        assertEquals(2, cleared.unread)
        assertEquals(0, cleared.unreadCount(Stream.Category("one")))
        assertEquals(listOf("two"), SidebarSources(cleared, ReadFilter.Unread, null).folders.map { it.id })
    }

    @Test fun `complete local stars need no request and partial ones page the server`() = runBlocking {
        paper.add("a", starred = true, labels = setOf(2))
        paper.add("b", feed = "feed:2", starred = true)
        paper.add("c", feed = "feed:2", starred = true)
        val api = paper.api()
        suspend fun count(total: Int, online: Boolean, cached: Map<Stream, Int>) =
            SidebarCounts.starred(api, total, online, { cached }, { it })

        val local = mapOf(Stream.All to 3, Stream.Feed("feed:1") to 3)
        assertEquals(local, count(3, online = true, local))
        assertEquals(emptyMap<Stream, Int>(), count(0, online = true, local))
        val partial = mapOf<Stream, Int>(Stream.All to 1)
        assertEquals("Offline, some counts beat none", partial, count(3, online = false, partial))
        assertEquals(0, paper.count("/api/entries"))

        val counts = count(3, online = true, partial)
        assertEquals(mapOf(Stream.All to 3, Stream.Feed("feed:1") to 1, Stream.Label(2) to 1, Stream.Feed("feed:2") to 2), counts)
        assertTrue(paper.requests.last().contains("kind=starred"))
        assertTrue(paper.requests.last().contains("limit=250"))
        assertEquals("An unstar still in the queue counts", 2, SidebarCounts.starred(api, 3, true, { partial }) { rows ->
            rows.map { if (it.id == "b") it.copy(starred = false) else it }
        }[Stream.All])
    }

    @Test fun `a star cursor that repeats stops`() {
        paper.intercept = { _, _ -> FakePaper.json("""{"items":[],"continuation":"same"}""") }
        assertThrows(PaperError.InvalidResponse::class.java) {
            runBlocking { SidebarCounts.starred(paper.api(), 3, true, { emptyMap() }, { it }) }
        }
    }

    @Test fun `saved views count through one request for unread and one page each otherwise`() = runBlocking {
        paper.views += mapOf("11" to "Long reads", "12" to "Gone")
        repeat(3) { paper.add("a$it", read = it == 0, starred = it == 1) }
        val views = listOf(SavedView("11", "Long reads", ""), SavedView("12", "Gone", ""))
        suspend fun counts(filter: ReadFilter) = SidebarCounts.views(paper.api(), views, filter) { it }
        assertEquals(ViewCount(2), counts(ReadFilter.Unread)["11"])
        assertEquals(1, paper.requests.size)

        paper.intercept = { _, request -> if (request.url.queryParameter("id") == "12") FakePaper.error(404, "Gone") else null }
        assertEquals("One stale view leaves the others alone", mapOf("11" to ViewCount(1)), counts(ReadFilter.Starred))
        assertEquals(mapOf("11" to ViewCount(3)), counts(ReadFilter.All))
        assertEquals(mapOf("11" to ViewCount(1)), counts(ReadFilter.Read))
        repeat(300) { paper.add("more$it") }
        assertEquals(ViewCount(250, capped = true), counts(ReadFilter.All)["11"])
    }

    @Test fun `label counts follow the filter`() {
        val label = PaperLabel(2, "Coastal", count = 9, unreadCount = 4)
        val counts = SidebarCounts(stars = mapOf(Stream.Label(2) to 1))
        assertEquals(4, labelCount(label, ReadFilter.Unread, counts))
        assertEquals(1, labelCount(label, ReadFilter.Starred, counts))
        assertEquals(9, labelCount(label, ReadFilter.All, counts))
        assertEquals(5, labelCount(label, ReadFilter.Read, counts))
        assertNull(labelCount(label, ReadFilter.Starred, SidebarCounts()))
        assertNull(labelCount(label.copy(count = null), ReadFilter.Read, counts))
    }

    @Test fun `the next unread source follows the sidebar and wraps around`() {
        val library = navigation(listOf(folder("one", feed("a", 5)), folder("two", feed("b", 0))), listOf(feed("c", 3)))
        assertEquals(Stream.Feed("c"), library.nextUnread(Stream.Category("one")))
        assertEquals(Stream.Category("one"), library.nextUnread(Stream.Category("gone")))
        assertEquals(Stream.Feed("a"), library.nextUnread(Stream.Feed("c")))
        assertEquals(Stream.Feed("a"), library.nextUnread(Stream.Label(2)))
        assertNull(library.nextUnread(Stream.All))
        assertNull("The source itself is no answer", navigation(emptyList(), listOf(feed("c", 3))).nextUnread(Stream.Feed("c")))
    }

    @Test fun `following folders keep the sidebar's order and don't wrap`() {
        val folders = listOf(folder("a", feed("a", 1)), folder("b", feed("b", 0)), folder("c", feed("c", 1)))
        fun candidates(stream: Stream, filter: ReadFilter, query: String = "") = FolderRequest.of(
            "last", StoryFilter.of(stream, query, filter), navigation(folders), mapOf(Stream.Feed("b") to 1), online = true,
        )?.candidates?.map { it.id }.orEmpty()
        assertEquals(listOf("b", "c"), candidates(Stream.Category("a"), ReadFilter.All))
        assertEquals(listOf("c"), candidates(Stream.Category("a"), ReadFilter.Unread))
        assertEquals(listOf("b"), candidates(Stream.Feed("a"), ReadFilter.Starred))
        assertEquals(emptyList<String>(), candidates(Stream.Feed("c"), ReadFilter.All))
        assertEquals(listOf("a", "c"), candidates(Stream.Label(1), ReadFilter.Unread))
        assertEquals(listOf("a", "b", "c"), candidates(Stream.View("saved"), ReadFilter.Read))
        assertEquals(emptyList<String>(), candidates(Stream.Category("gone"), ReadFilter.All))
        assertEquals(emptyList<String>(), candidates(Stream.All, ReadFilter.Unread))
        assertEquals(emptyList<String>(), candidates(Stream.Category("a"), ReadFilter.Offline))
        assertEquals(emptyList<String>(), candidates(Stream.Category("a"), ReadFilter.All, "coast"))
        assertNull(FolderRequest.of("last", StoryFilter.Recent, navigation(folders), null, true))
    }

    @Test fun `read is a search on the server`() {
        val read = StoryFilter.of(Stream.All, readFilter = ReadFilter.Read)
        assertEquals("is:read", read.searchQuery)
        assertEquals("is:read (tide)", read.copy(query = "tide").searchQuery)
        assertEquals(Stream.All, read.requestStream)
        assertTrue(read.requiresPreview)
        assertTrue(read.supportsOffline)
        assertFalse(read.canMarkRead)
        assertEquals("is:starred", StoryFilter.of(Stream.View("1"), readFilter = ReadFilter.Starred).searchQuery)
    }
}
