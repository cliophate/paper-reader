package io.github.cliophate.paper.api

import io.github.cliophate.paper.data.api.PaperJson
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.PassageAnchor.Body
import io.github.cliophate.paper.data.api.PassageMark
import io.github.cliophate.paper.data.api.Passages
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The first cases use the same text as tests/annotations.test.ts, so all three readers agree. */
@RunWith(RobolectricTestRunner::class)
class PassagesTest {
    private fun anchor(text: String, start: Int, end: Int, body: Body = Body.feed) = PassageAnchor(
        body, PassageAnchor.Quote(text.substring(start, end), text.take(start).takeLast(64), text.drop(end).take(64)),
        PassageAnchor.Position(start, end),
    )

    private fun anchor(text: String, exact: String) = text.indexOf(exact).let { anchor(text, it, it + exact.length) }
    private fun locate(text: String, anchor: PassageAnchor, body: Body = Body.feed) = Passages.locate(Passages.Index(text), body, anchor)
    private fun mark(html: String, vararg marks: PassageMark) = Passages.mark(html, Body.feed, marks.toList())
    private fun mark(html: String, anchor: PassageAnchor, notes: Boolean = false) = mark(html, PassageMark(anchor, notes))

    /** The page without Paper's additions. It has to be the article again, byte for byte. */
    private fun unmarked(html: String) =
        html.replace(Regex("<mark class=\"paper-passage\"[^>]*>|</mark>|<a class=\"paper-note\".*?</a>"), "")

    @Test fun `context finds a passage that moved past a duplicate`() {
        val anchor = anchor("Red bird. Blue bird.", 15, 19)
        val changed = "A blue jay and bird. Red bird. Blue bird."
        assertEquals(changed.lastIndexOf("bird"), locate(changed, anchor)?.first)
        assertEquals(changed.lastIndexOf("bird"), locate(changed, anchor, Body.full)?.first)
        assertNull(locate("Red kite. Blue kite.", anchor))
    }

    @Test fun `position settles identical matches and a tie stays unmarked`() {
        val paragraph = "x".repeat(64) + "cat" + "y".repeat(64)
        val anchor = anchor(paragraph + paragraph, 64, 67)
        assertEquals(64..66, locate(paragraph + paragraph, anchor))
        assertNull(locate("new $paragraph$paragraph", anchor))
    }

    @Test fun `a deleted passage doesn't move to a similar sentence`() {
        val north = "The North trail is open today."
        val text = "$north The South trail is open today."
        val start = text.lastIndexOf("open today")
        assertNull(locate(north, anchor(text, start, start + 10)))
        assertEquals(start, locate(text, anchor(text, start, start + 10), Body.full)?.first)
    }

    @Test fun `words keep their ends`() {
        for ((original, joined, separate) in listOf(
            Triple("I saw a cat", "I saw a catfish", "I saw a cat today"), Triple("cat sat down", "bobcat sat down", "The cat sat down"),
        )) {
            val anchor = anchor(original, "cat")
            assertNull(joined, locate(joined, anchor))
            assertEquals(separate.indexOf("cat"), locate(separate, anchor)?.first)
        }
    }

    @Test fun `spaces saved around a quote by older clients are left out`() {
        val legacy = PassageAnchor(Body.feed, PassageAnchor.Quote("  cat ", "", "\n"), PassageAnchor.Position(0, 6))
        assertEquals(2..4, locate("  cat \n", legacy))
    }

    @Test fun `a passage crosses emoji, markup, entities and paragraphs`() {
        val html = "<p>A 🪶 <em>blue</em> bird.</p><p>Two<br>birds &amp; more.</p>"
        val anchor = PaperJson.decodeFromString(
            PassageAnchor.serializer(),
            """{"body":"full","quote":{"exact":"lue bird.\nTwo\nbird","prefix":"A 🪶 b","suffix":"s & more."},"position":{"start":6,"end":24}}""",
        )
        val key = anchor.key
        val result = mark(html, anchor, notes = true)
        fun open(id: Boolean = false) = """<mark class="paper-passage" data-passage="$key"${if (id) """ id="paper-passage-$key"""" else ""}>"""
        assertEquals(
            "<p>A 🪶 <em>b${open(true)}lue</mark></em>${open()} bird.</mark></p><p>${open()}Two</mark><br>${open()}bird</mark>" +
                """<a class="paper-note" href="${Passages.LINK}$key" aria-label="Edit note"></a>s &amp; more.</p>""",
            result,
        )
        assertEquals(html, unmarked(result))
    }

    @Test fun `no-break spaces and tabs match plain ones`() {
        val anchor = anchor("A trail is open today.", "open today")
        val html = "<p>A&nbsp;  trail is <b>open&nbsp;</b>\t today.</p>"
        val result = mark(html, anchor)
        assertTrue(result, result.contains(">open&nbsp;</mark></b><mark"))
        assertTrue(result, result.contains(">\t today</mark>."))
        assertEquals(html, unmarked(result))
    }

    @Test fun `attributes and comments are never text`() {
        val html = """<p title="open today > now"><!-- open today --><a href="https://example.org/?q=open%20today">Go</a> open today</p>"""
        val result = mark(html, anchor("Go open today", "open today"))
        assertEquals(1, Regex("<mark").findAll(result).count())
        assertTrue(result.endsWith(">open today</mark></p>"))
        assertEquals(html, unmarked(result))
    }

    @Test fun `long attributes don't exhaust the stack`() {
        val html = "<img srcset=\"${"https://cdn.example.org/a.jpg 1x, ".repeat(5_000)}\"><p>Harbor</p>"
        assertTrue(mark(html, anchor("Harbor", 0, 6)).endsWith(">Harbor</mark></p>"))
    }

    @Test fun `a note marker never nests a link in a link`() {
        val result = mark("""<p><a href="https://example.org/">the harbor</a></p>""", anchor("the harbor", "harbor"), notes = true)
        assertTrue(result.contains("<mark"))
        assertFalse(result.contains("paper-note"))
    }

    @Test fun `rows of a table stay rows`() {
        val html = "<p>Tides</p><table>\n<tr>\n<td>High</td>\n<td>Low</td>\n</tr>\n</table>"
        val anchor = PassageAnchor(Body.feed, PassageAnchor.Quote("High\nLow", "Tides\n", ""), PassageAnchor.Position(6, 14))
        val result = mark(html, anchor)
        assertEquals(2, Regex("<mark").findAll(result).count())
        assertEquals(html, unmarked(result))
        assertFalse(result.contains(Regex("<mark[^>]*>\\s*</mark>")))
    }

    @Test fun `overlapping highlights both show`() {
        val text = "The tide turns at noon today."
        val outer = anchor(text, "tide turns at noon")
        val inner = anchor(text, "turns")
        val html = "<p>$text</p>"
        for (marks in listOf(listOf(outer, inner), listOf(inner, outer))) {
            val result = mark(html, *marks.map { PassageMark(it, false) }.toTypedArray())
            assertTrue(result, result.contains("""data-passage="${inner.key}" id="paper-passage-${inner.key}">turns</mark>"""))
            assertEquals(2, Regex("data-passage=\"${outer.key}\"").findAll(result).count())
            assertEquals(1, Regex("id=\"paper-passage-${outer.key}\"").findAll(result).count())
            assertEquals(html, unmarked(result))
        }
    }

    @Test fun `an article without the passage stays as it was`() {
        assertEquals("<p>Other words</p>", mark("<p>Other words</p>", anchor("The tide turns", "tide")))
        assertEquals("<p>Other</p>", mark("<p>Other</p>"))
    }
}
