package io.github.cliophate.paper.ui

import androidx.compose.ui.graphics.Color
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
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ReaderTemplateTest {
    private val style = ReaderStyle(PaperPalette.Light, 19f, ReaderFont.Literata, 17, ReaderColumn.Large)

    private fun article(html: String, title: String = "Harbor", image: String? = null, url: String = "https://notes.example.org/harbor") = Article(
        Entry(
            "a", "f", "Field <Notes>", "", title, excerpt = "An <excerpt>", timestamp = 1_700_000_000_000, read = false,
            starred = false, readingMinutes = 8, kind = "article", url = url, thumbnailUrl = image,
        ),
        author = "Alex \"A\" Example", url = url, contentHtml = html, labels = listOf(ArticleLabel("Tides & maps", 1)),
    )

    private fun page(article: Article, style: ReaderStyle = this.style, offline: Boolean = false) =
        ReaderTemplate.render(article, style, "/* fonts */", offline, zone = ZoneOffset.UTC)

    @Test fun `the policy allows no script and only bundled fonts`() {
        val page = page(article("<p>Hi</p>"))
        val nonce = Regex("style-src 'nonce-([A-Za-z0-9_-]{22})'").find(page.policy)!!.groupValues[1]
        assertEquals(
            "default-src 'none'; script-src 'none'; style-src 'nonce-$nonce'; img-src https:; media-src https:; " +
                "font-src https://appassets.androidplatform.net; base-uri https: http:; form-action 'none'",
            page.policy,
        )
        assertTrue(page.html.contains("""<meta http-equiv="Content-Security-Policy" content="${page.policy}">"""))
        assertTrue(page.html.contains("""<style nonce="$nonce">"""))
        assertNotEquals("Each page gets a new nonce", page.policy, page(article("<p>Hi</p>")).policy)
        assertFalse(page.html.contains("<script"))
    }

    @Test fun `offline pages request nothing`() {
        val page = page(article("<p>Hi</p>", image = "https://example.org/a.jpg"), offline = true)
        assertTrue(page.policy.contains("img-src 'none'; media-src 'none'"))
        assertFalse(page.html.contains("a.jpg"))
    }

    @Test fun `metadata is escaped and article markup is kept`() {
        val html = page(article("<p>Kept <em>markup</em></p>", title = "<script>alert('x')</script> & more")).html
        assertTrue(html.contains("<h1>&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt; &amp; more</h1>"))
        assertTrue(html.contains("Field &lt;Notes&gt;"))
        assertTrue(html.contains("Alex &quot;A&quot; Example"))
        assertTrue(html.contains("<li>Tides &amp; maps</li>"))
        assertTrue(html.contains("8 min read"))
        assertTrue(html.contains("""<article data-passage-body="feed"><p>Kept <em>markup</em></p></article>"""))
        assertTrue(html.contains("""<base href="https://notes.example.org/harbor">"""))
        assertTrue(page(article("")).html.contains("<p>An &lt;excerpt&gt;</p>"))
    }

    @Test fun `an article without a safe link gets no base`() {
        for (url in listOf("", "javascript:alert(1)", "https://user:pw@example.org/")) {
            val page = page(article("<p>Hi</p>", url = url))
            assertFalse(page.html.contains("<base"))
            assertFalse(page.html.contains("Open original article"))
            assertTrue(page.policy.contains("base-uri 'none'"))
        }
    }

    @Test fun `highlights use Paper's colors and an excerpt can't have any`() {
        val anchor = PassageAnchor(PassageAnchor.Body.feed, PassageAnchor.Quote("Hi", "", ""), PassageAnchor.Position(0, 2))
        fun html(body: String, palette: PaperPalette = PaperPalette.Light) =
            ReaderTemplate.render(article(body), style.copy(palette = palette), "", marks = listOf(PassageMark(anchor, true))).html
        val light = html("<p>Hi</p>")
        assertTrue(light.contains("""id="paper-passage-feed-0-2">Hi</mark><a class="paper-note""""))
        assertTrue(light.contains("--highlight-fill: #edd182;"))
        assertTrue(light.contains("--highlight-rule: #edd182;"))
        assertTrue(light.contains("--highlight-decoration: none;"))
        assertTrue(html("<p>Hi</p>", PaperPalette.Dark).contains("--highlight-fill: #4a3717;"))
        assertTrue(html("<p>Hi</p>", PaperPalette.Black).contains("--highlight-decoration: underline 1.5px solid var(--highlight-rule);"))
        val excerpt = html("")
        assertFalse(excerpt.contains("<mark"))
        assertFalse(excerpt.contains("data-passage-body"))
    }

    @Test fun `the footer names what comes next`() {
        val page = page(article("<p>Hi</p>"))
        assertTrue(page.html.contains("<footer hidden>"))
        val html = page.copy(next = UpNext("Next folder · Design", "Type & <Paper>")).html
        assertTrue(html.contains("<footer><a href=\"${ReaderTemplate.NEXT}\"><span>Next folder · Design</span><strong>Type &amp; &lt;Paper&gt;</strong></a></footer>"))
    }

    @Test fun `embeds become link cards`() {
        fun card(html: String) = ReaderTemplate.body(article(html))
        val video = card("""<p>a</p><iframe width="1" src="https://www.youtube-nocookie.com/embed/abc_-1?rel=0" allowfullscreen></iframe><p>b</p>""")
        assertEquals(
            """<p>a</p><a class="paper-embed" href="https://www.youtube.com/watch?v=abc_-1" aria-label="Open video, youtube.com" """ +
                """data-action="▶ Open video" data-host="youtube.com"></a><p>b</p>""",
            video,
        )
        assertTrue(card("<IFRAME SRC='//player.vimeo.com/video/1?a=1&amp;b=2'>x</IFRAME>").contains("""href="https://player.vimeo.com/video/1?a=1&amp;b=2""""))
        assertTrue(card("""<iframe src="/widget"></iframe>""").contains("""href="https://notes.example.org/widget" aria-label="Open embed, notes.example.org""""))
        for (unsafe in listOf("javascript:alert(1)", "https://user:pw@example.org/", "", "data:text/html,x")) {
            assertEquals(unsafe, "", card("""<iframe src="$unsafe"></iframe>"""))
        }
        assertEquals("", card("<iframe></iframe>"))
        assertFalse(card("""<iframe src="https://example.org/" title="&quot;><script>"></iframe>""").contains("<script"))
    }

    @Test fun `the lead image shows once and only over HTTPS`() {
        val image = "https://cdn.example.org/harbor-1024x768.jpg?w=1"
        fun lead(html: String, value: String? = image) = page(article(html, image = value)).html.contains("""<img class="lead"""")
        assertTrue(lead("<p>No image</p>"))
        assertFalse("Same file at another size", lead("""<img src="https://cdn.example.org/harbor-300x200.jpg">"""))
        assertFalse("Inside a srcset", lead("""<img src="https://x.example/y.jpg" srcset="https://cdn.example.org/harbor.jpg 2x, https://x.example/z.jpg 1x">"""))
        assertTrue(lead("""<img src="https://cdn.example.org/other.jpg">"""))
        assertFalse(lead("<p>x</p>", "http://cdn.example.org/harbor.jpg"))
        assertFalse(lead("<p>x</p>", null))
        assertTrue(page(article("", image = "https://cdn.example.org/a.jpg?x=\"onload=")).html.contains("a.jpg?x=%22onload="))
    }

    @Test fun `style follows the shared preferences`() {
        val html = page(article("<p>Hi</p>"), style.copy(palette = PaperPalette.Black, fontSize = 24f, font = ReaderFont.Alegreya, lineHeight = 22, column = ReaderColumn.Small)).html
        assertTrue(html.contains("--paper: #000000; --ink: #f0f0eb;"))
        assertTrue(html.contains("color-scheme: dark;"))
        assertTrue("Alegreya draws small, so it gets a pixel", html.contains("font-size: 25.0px;"))
        assertTrue(html.contains("font: 1rem/2.2 'Alegreya Variable', Georgia, serif;"))
        assertTrue(html.contains("min(600px, calc((100% - 40px) * 76 / 100))"))
        assertTrue(html.contains("lining-nums"))
        assertTrue(page(article("")).html.contains("--paper: #fffaf5; --ink: #2d2d2d;"))
    }

    @Test fun `every font face exists in the bundle and every reader font has faces`() {
        val assets = File("src/main/assets")
        val css = File(assets, "reader/ReaderFonts.css").readText()
        val files = Regex("url\\(([^)]*)\\)").findAll(css).map { it.groupValues[1] }.toList()
        assertTrue(files.size >= 38)
        for (url in files) {
            assertTrue(url, url.startsWith(ReaderTemplate.ORIGIN + ReaderTemplate.FONT_PATH))
            assertTrue(url, File(assets, url.removePrefix("${ReaderTemplate.ORIGIN}/assets/")).isFile)
        }
        for (font in ReaderFont.entries) {
            assertTrue(font.name, css.contains("font-family: ${font.cssFamily.substringBefore(',')};"))
            assertTrue(font.name, File(assets, "previews/PaperFontPreview-${font.preview}").isFile)
        }
    }

    @Test fun `text keeps WCAG AA contrast in every theme`() {
        fun luminance(color: Color) = listOf(color.red to .2126, color.green to .7152, color.blue to .0722)
            .sumOf { (value, weight) -> weight * (if (value <= .04045) value / 12.92 else Math.pow((value + .055) / 1.055, 2.4)) }
        fun contrast(a: Color, b: Color): Double {
            val (low, high) = listOf(luminance(a), luminance(b)).sorted()
            return (high + .05) / (low + .05)
        }
        for (palette in listOf(PaperPalette.Light, PaperPalette.Dark, PaperPalette.Black)) {
            val scheme = palette.scheme
            assertEquals("Swiping to read is Paper's green", Color(0xFF3F6F55), scheme.tertiary)
            for ((name, text, background) in listOf(
                Triple("body", scheme.onSurface, scheme.surface), Triple("muted", scheme.onSurfaceVariant, scheme.surface),
                Triple("link", palette.signal, palette.readerBackground), Triple("selected", scheme.onSecondaryContainer, scheme.secondaryContainer),
                Triple("primary", scheme.onPrimary, scheme.primary), Triple("read swipe", scheme.onTertiary, scheme.tertiary),
                Triple("star swipe", palette.accentInk, palette.accent), Triple("highlight", palette.highlightInk, palette.highlightFill),
            )) {
                assertTrue("$name is ${contrast(text, background)}", contrast(text, background) >= 4.5)
            }
        }
    }
}
