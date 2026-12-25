package io.github.cliophate.paper.ui

import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.ArticleLabel
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.PassageMark
import io.github.cliophate.paper.data.api.ReaderColumn
import io.github.cliophate.paper.data.api.ReaderFont
import io.github.cliophate.paper.ui.reader.ReaderStyle
import io.github.cliophate.paper.ui.reader.ReaderTemplate
import io.github.cliophate.paper.ui.reader.UpNext
import io.github.cliophate.paper.ui.theme.PaperPalette
import java.io.File
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Keeps tests/fixtures/android-reader.html equal to what the app renders. The JVM has no web
 * engine, so tests/browser/android-reader.pw.ts opens that page in Chromium. It checks that
 * nothing in the article runs and that Paper's own selection script still works.
 */
class ReaderFixtureTest {
    private val body = """
        <p id="first">A 🪶 <em>blue</em> bird &amp; a <a href="https://example.org/red">red bird</a>.</p><p>Two<br>birds sat on the wall.</p>
        <script>window.ran = "script"</script>
        <img src="https://cdn.example.org/missing.png" onerror="window.ran = 'onerror'">
        <p id="handler" onclick="window.ran = 'onclick'">Tap here.</p>
        <p><a id="address" href="javascript:window.ran = 'address'">A script address</a></p>
        <svg onload="window.ran = 'svg'"></svg>
        <object data="data:text/html,<script>parent.ran = 'object'</script>"></object>
    """.trimIndent()

    private fun anchor(exact: String, prefix: String, suffix: String, start: Int) = PassageAnchor(
        PassageAnchor.Body.feed, PassageAnchor.Quote(exact, prefix, suffix),
        PassageAnchor.Position(start, start + exact.length),
    )

    @Test fun `the browser fixture matches the app`() {
        val article = Article(
            Entry(
                "fixture", "feed:1", "Field Notes", "", "Birds on the wall", excerpt = "", timestamp = 1_700_000_000_000,
                read = false, starred = false, readingMinutes = 1, kind = "article", url = "https://example.org/birds",
            ),
            author = "Alex Example", url = "https://example.org/birds", contentHtml = body, labels = listOf(ArticleLabel("Birds", 1)),
        )
        val marks = listOf(
            PassageMark(anchor("lue bird & a red bird.\nTwo\nbirds", "A 🪶 b", " sat on the wall.", 6), hasNotes = true),
        )
        val page = ReaderTemplate.render(
            article, ReaderStyle(PaperPalette.Light, 19f, ReaderFont.Literata, 17, ReaderColumn.Large), "/* fonts */",
            marks = marks, zone = ZoneOffset.UTC, nonce = "fixture",
        ).copy(next = UpNext("Up next", "Tide tables"))

        val fixture = File("../../../tests/fixtures/android-reader.html")
        val rendered = File("build/android-reader.html").apply { writeText(page.html) }
        assertEquals("Copy ${rendered.absolutePath} over the fixture and run the browser test.", fixture.readText(), page.html)
    }
}
