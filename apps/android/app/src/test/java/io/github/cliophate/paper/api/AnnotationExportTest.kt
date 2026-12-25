package io.github.cliophate.paper.api

import io.github.cliophate.paper.data.api.AnnotationExport
import io.github.cliophate.paper.data.api.HighlightGroup
import io.github.cliophate.paper.data.api.LibraryAnnotation
import io.github.cliophate.paper.data.api.LibraryAnnotationPage
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.ui.highlights.HighlightsController
import io.github.cliophate.paper.ui.highlights.highlightDate
import java.time.ZoneOffset
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Same strings and expected Markdown as tests/annotations.test.ts and the iPad's AnnotationExportTests. */
class AnnotationExportTest {
    private fun article(
        exact: String = "One\nTwo", title: String = "A journal", author: String = "Fixture author", published: String = "2026-01-02",
        url: String = "https://example.test/story", id: Long = 1, entry: String = "fixture",
    ) = LibraryAnnotation(
        id, entry, anchor = PassageAnchor(PassageAnchor.Body.feed, PassageAnchor.Quote(exact, "", ""), PassageAnchor.Position(0, exact.length)),
        title = title, author = author, publishedAt = published, url = url, revision = 1,
    )

    private fun note(text: String, on: LibraryAnnotation, id: Long = 2) = on.copy(id = id, parentId = on.id, anchor = null, note = text)

    @Test fun `a quote comes before its note, once`() {
        val row = article()
        assertEquals(
            "# A journal\n\nFixture author\n\n2026\\-01\\-02\n\n<https://example.test/story>\n\n> One\n> Two\n\nField note\\.\n",
            AnnotationExport.markdown(listOf(note("Field note.", row), row)),
        )
    }

    @Test fun `Markdown and HTML in any field stay literal`() {
        val line = "# `code` *bold* _em_ [link](url) + - 1. ! | <b> ~ \\"
        val literal = "\\# \\`code\\` \\*bold\\* \\_em\\_ \\[link\\]\\(url\\) \\+ \\- 1\\. \\! \\| \\<b\\> \\~ \\\\"
        val text = "$line\n> quote\n===\n    indented\n\tlist\n&amp;"
        val escaped = "$literal\n\\> quote\n\\=\\=\\=\n&#32;&#32;&#32;&#32;indented\n&#9;list\n\\&amp\\;"
        val row = article(text, line, text, "", "https://example.test/a (b)")
        assertEquals(
            listOf("# $literal", escaped, "<https://example.test/a%20(b)>", escaped.lines().joinToString("\n") { "> $it" }, escaped)
                .joinToString("\n\n") + "\n",
            AnnotationExport.markdown(listOf(row, note(text, row))),
        )
        for (url in listOf("javascript:alert(1)", "data:text/html,fixture", "/relative")) {
            assertFalse(AnnotationExport.markdown(listOf(article(url = url))).contains(url))
        }
    }

    @Test fun `line ends don't turn into hard breaks`() {
        val row = article("One  \nTwo")
        assertTrue(AnnotationExport.markdown(listOf(row, note("Three   \r\nFour", row))).contains("> One\n> Two\n\nThree\nFour\n"))
    }

    @Test fun `a search exports what matches together with its quote`() {
        val row = article()
        val page = LibraryAnnotationPage(listOf(note("Field note.", row)), mapOf(1L to row.anchor!!))
        val rows = AnnotationExport.rows(page, search = "field")
        assertEquals(AnnotationExport.markdown(listOf(row, note("Field note.", row))), AnnotationExport.markdown(rows))
        assertTrue(AnnotationExport.rows(page, search = "nothing").isEmpty())
        assertTrue(AnnotationExport.rows(page, entryId = "other").isEmpty())
    }

    @Test fun `highlights group by article, newest first`() {
        val old = article("Old words", id = 10, entry = "a", title = "Alpha")
        val new = article("New words", id = 30, entry = "b", title = "Beta")
        val rows = listOf(
            new, note("Second", old, 21), note("First", old, 20), old, old.copy(id = 25, anchor = null, note = "A note about the whole article"),
        )
        val groups = HighlightGroup.grouped(LibraryAnnotationPage(rows))
        assertEquals(listOf("Beta", "Alpha"), groups.map { it.title })
        assertEquals(listOf("Second", "First"), groups[1].highlights.single().notes.map { it.note })

        fun found(term: String) = HighlightGroup.grouped(LibraryAnnotationPage(rows), term)
        assertEquals("A matching quote keeps every note", 2, found("OLD WORDS").single().highlights.single().notes.size)
        assertEquals(listOf("First"), found("first").single().highlights.single().notes.map { it.note })
        assertEquals("Both have the same author", 2, found("fixture author").size)
        assertTrue(found("missing").isEmpty())
    }

    @Test fun `a note alone borrows its quote from the page`() {
        val row = article(id = 88)
        val group = HighlightGroup.grouped(LibraryAnnotationPage(listOf(note("Check this", row, 90)), mapOf(88L to row.anchor!!))).single()
        val highlight = group.highlights.single()
        assertEquals(88L, highlight.id)
        assertEquals(88L, highlight.source.id)
        assertNull("The page didn't say which revision it has", highlight.source.revision)
        assertEquals("Check this", highlight.shown.notes.single().note)
    }

    @Test fun `dates and feed lookups cope with odd values`() {
        assertEquals("2 Jan 2026", highlightDate("2026-01-02", ZoneOffset.UTC, Locale.UK))
        assertEquals("2 Jan 2026", highlightDate("2026-01-02T10:00:00.000Z", ZoneOffset.UTC, Locale.UK))
        assertNull(highlightDate("", ZoneOffset.UTC, Locale.UK))
        assertEquals(
            "url:\"https://a.example/\" OR url:\"https://b.example/\"",
            HighlightsController.feedQuery(listOf("https://a.example/", "https://a.example/", "https://x.example/\"", "", "https://b.example/")),
        )
        assertTrue(HighlightsController.feedQuery(List(500) { "https://example.org/$it" }).length < 5_000)
    }
}
