package io.github.cliophate.paper.api

import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.ArticleLabel
import io.github.cliophate.paper.data.api.Feed
import io.github.cliophate.paper.data.api.Folder
import io.github.cliophate.paper.data.api.LabelManagement
import io.github.cliophate.paper.data.api.NavigationSnapshot
import io.github.cliophate.paper.data.api.PaperJson
import io.github.cliophate.paper.data.api.PaperLabel
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.SavedView
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.api.UnreadDeltas
import io.github.cliophate.paper.ui.SharedLink
import io.github.cliophate.paper.ui.common.monogram
import io.github.cliophate.paper.ui.library.StoryDates
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class NavigationTest {
    private val shared = Feed("shared", "Field Notes", "", 4)
    private val navigation = NavigationSnapshot(
        unread = 7, starred = 2,
        folders = listOf(
            Folder("one", "One", 4, listOf(shared)),
            Folder("two", "Two", 6, listOf(shared, Feed("b", "Tidewatch", "", 2))),
        ),
        uncategorized = listOf(Feed("c", "Harbor", "", 1)),
        savedViews = listOf(SavedView("11", "Long reads", "minminutes:8")),
        labels = listOf(PaperLabel(2, "Coastal", unreadCount = 1), PaperLabel(3, "Uncounted")),
    )

    @Test fun `a feed in two folders counts once in the total`() {
        val deltas = UnreadDeltas().apply {
            add(-1, "shared", listOf(2, 2))
            add(-1, "shared", emptyList())
        }
        val adjusted = navigation.adjusting(deltas.feeds, deltas.labels, starredDelta = 1)
        assertEquals(5, adjusted.unread)
        assertEquals(listOf(2, 4), adjusted.folders.map { it.unread })
        assertEquals(3, adjusted.starred)
        assertEquals(0, adjusted.unreadCount(Stream.Label(2)))
        assertNull(adjusted.unreadCount(Stream.Label(3)))
        assertSame(navigation, navigation.adjusting(emptyMap()))
    }

    @Test fun `counts never go below zero`() {
        val adjusted = navigation.adjusting(mapOf("c" to -9), mapOf(2 to -9), starredDelta = -9)
        assertEquals(0, adjusted.unreadCount(Stream.Feed("c")))
        assertEquals(0, adjusted.unread)
        assertEquals(0, adjusted.unreadCount(Stream.Label(2)))
        assertEquals(0, adjusted.starred)
    }

    @Test fun `streams have titles even after they disappear`() {
        assertEquals("Tidewatch", navigation.title(Stream.Feed("b")))
        assertEquals("Long reads", navigation.title(Stream.View("11")))
        assertEquals("Folder", navigation.title(Stream.Category("gone")))
        assertEquals(listOf("one", "two"), navigation.foldersOf("shared").map { it.id })
    }

    @Test fun `starred has one spelling`() {
        val starred = StoryFilter.of(Stream.Starred, readFilter = ReadFilter.Unread)
        assertEquals(StoryFilter.of(Stream.All, readFilter = ReadFilter.Starred), starred)
        assertEquals(Stream.Starred, starred.requestStream)
        assertTrue(starred.requiresPreview)
        assertFalse(StoryFilter.of(Stream.Feed("a"), readFilter = ReadFilter.Unread).requiresPreview)
        assertFalse(StoryFilter.of(Stream.View("1")).supportsOffline)
        assertFalse(StoryFilter.Recent.canMarkRead)
    }

    @Test fun `available labels leave out assigned ones by ID or by title`() {
        val labels = listOf(PaperLabel(1, "One"), PaperLabel(2, "Two"), PaperLabel(3, "Three"))
        assertEquals(listOf(3), LabelManagement.available(labels, listOf(ArticleLabel("Renamed", 1), ArticleLabel("two"))).map { it.id })
    }

    @Test fun `articles survive a round trip through storage`() {
        val json = """{"id":"a","feedId":"f","feedTitle":"F","feedUrl":"","title":"T","displayTitle":"","excerpt":"e","timestamp":1,
            "read":false,"starred":true,"readingMinutes":3,"kind":"article","author":"Alex","url":"https://example.org/a",
            "contentHtml":"<p>Hi</p>","labels":[{"id":2,"title":"Coastal"}],"enclosures":[]}"""
        val article = PaperJson.decodeFromString(Article.serializer(), json)
        assertEquals("T", article.summary.headline)
        assertEquals(2, article.labels.single().id)
        assertEquals(article, PaperJson.decodeFromString(Article.serializer(), PaperJson.encodeToString(Article.serializer(), article)))
    }

    @Test fun `days read the way people say them`() {
        val today = LocalDate.of(2026, 3, 12)
        fun heading(day: LocalDate) = StoryDates.heading(day, today, Locale.UK)
        assertEquals("Today", heading(today))
        assertEquals("Yesterday", heading(today.minusDays(1)))
        assertEquals("Friday", heading(today.minusDays(6)))
        assertEquals("5 March", heading(today.minusDays(7)))
        assertEquals("31 December 2025", heading(LocalDate.of(2025, 12, 31)))
        assertEquals("13 March", heading(today.plusDays(1)))
        assertEquals("5m", StoryDates.age(0, 5 * 60_000, ZoneOffset.UTC, Locale.UK))
        assertEquals("3h", StoryDates.age(0, 3 * 3_600_000, ZoneOffset.UTC, Locale.UK))
        assertEquals("1 Jan", StoryDates.age(0, 90 * 3_600_000, ZoneOffset.UTC, Locale.UK))
        assertEquals("now", StoryDates.age(10, 0, ZoneOffset.UTC, Locale.UK))
    }

    @Test fun `monograms skip the at sign and keep emoji whole`() {
        assertEquals("H", monogram(" @harbor"))
        assertEquals("🌊", monogram("🌊 Tides"))
        assertEquals("•", monogram(" "))
    }

    @Test fun `shared text yields its first link and a title`() {
        assertEquals(SharedLink("https://example.org/a?b=1", "A story"), SharedLink.parse("A story https://example.org/a?b=1.", null))
        assertEquals(SharedLink("https://example.org/", "Subject"), SharedLink.parse("https://example.org/", " Subject "))
        assertNull(SharedLink.parse("no link", null))
        assertNull(SharedLink.parse(null, "x"))
    }
}
