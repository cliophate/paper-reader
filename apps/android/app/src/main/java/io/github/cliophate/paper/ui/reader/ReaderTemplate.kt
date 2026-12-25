package io.github.cliophate.paper.ui.reader

import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.PassageMark
import io.github.cliophate.paper.data.api.Passages
import io.github.cliophate.paper.data.api.ReaderColumn
import io.github.cliophate.paper.data.api.ReaderFont
import io.github.cliophate.paper.data.api.ReadingPreferences
import io.github.cliophate.paper.data.api.readerLink
import io.github.cliophate.paper.ui.theme.PaperPalette
import io.github.cliophate.paper.ui.theme.hex
import java.security.SecureRandom
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Base64

data class ReaderStyle(
    val palette: PaperPalette,
    val fontSize: Float,
    val font: ReaderFont,
    /** Tenths, so 17 is a line height of 1.7. */
    val lineHeight: Int,
    val column: ReaderColumn,
)

/** What the end of an article leads to. */
data class UpNext(val label: String, val title: String)

/**
 * A rendered article and the policy it must be served with. [next] stays apart from [content],
 * because it can change while someone reads and must not reload the page.
 */
data class ReaderPage(val articleId: String, val content: String, val policy: String, val next: UpNext? = null) {
    val html: String get() = content + ReaderTemplate.footer(next) + "\n</main>\n</body>\n</html>"
}

/**
 * Builds the page the reader shows. The server already sanitized the article. The page adds
 * a policy that allows no script at all, so nothing in an article can run.
 */
object ReaderTemplate {
    const val ORIGIN = "https://appassets.androidplatform.net"
    const val DOCUMENT_PATH = "/reader/"
    const val DOCUMENT = "$ORIGIN${DOCUMENT_PATH}article"
    const val FONT_PATH = "/assets/reader/fonts/"

    /** The footer opens this address. The reader catches it before anything loads. */
    const val NEXT = "$ORIGIN${DOCUMENT_PATH}next"

    private val random = SecureRandom()
    private val frame = Regex("(?is)<iframe\\b([^>]*)>.*?</iframe\\s*>")
    private val frameSource = Regex("(?i)\\ssrc\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))")
    private val youtubeEmbed = Regex("/embed/([A-Za-z0-9_-]+)/?")
    private val images = Regex("(?i)<(?:img|source)\\b[^>]*>")
    private val imageSources = Regex("(?i)\\s(?:src|srcset)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')")
    private val resized = Regex("-\\d{2,4}x\\d{2,4}(?=\\.\\w+$)")

    fun render(
        article: Article,
        style: ReaderStyle,
        fontFaces: String,
        offline: Boolean = false,
        marks: List<PassageMark> = emptyList(),
        zone: ZoneId = ZoneId.systemDefault(),
        nonce: String = newNonce(),
    ): ReaderPage {
        val media = if (offline) "'none'" else "https:"
        val base = article.originalUrl
        val policy = "default-src 'none'; script-src 'none'; style-src 'nonce-$nonce'; img-src $media; " +
            "media-src $media; font-src $ORIGIN; base-uri ${if (base == null) "'none'" else "https: http:"}; " +
            "form-action 'none'"
        val title = escape(article.summary.headline)
        val original = base?.let { """<a aria-label="Open original article" href="${escape(it)}"></a>""" }.orEmpty()
        val source = passageSource(article)
        val labels = article.labels.joinToString("") { "<li>${escape(it.title)}</li>" }
        val html = """
            <!doctype html>
            <html lang="en">
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="$policy">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="referrer" content="no-referrer">
            <title>$title</title>
            ${base?.let { """<base href="${escape(it)}">""" }.orEmpty()}
            <style nonce="$nonce">
            $fontFaces
            ${css(style)}
            </style>
            </head>
            <body>
            <main>
            <header>
            <p class="feed">${escape(article.summary.feedTitle)}</p>
            <div class="article-title"><h1>$title</h1>$original</div>
            <p class="metadata">${metadata(article, zone)}</p>
            ${if (labels.isEmpty()) "" else """<ul class="labels" aria-label="Labels">$labels</ul>"""}
            </header>
            ${if (offline) "" else leadImage(article)}
            <article${source?.let { """ data-passage-body="$it"""" }.orEmpty()}>
        """.trimIndent() + (if (source == null) body(article) else Passages.mark(body(article), source, marks)) + "</article>\n"
        return ReaderPage(article.id, html, policy)
    }

    /** Null while Paper only has an excerpt. A highlight on that would point at nothing. */
    fun passageSource(article: Article): PassageAnchor.Body? = when {
        article.contentHtml.isEmpty() -> null
        article.fullText -> PassageAnchor.Body.full
        else -> PassageAnchor.Body.feed
    }

    fun footer(next: UpNext?): String = """<footer${if (next == null) " hidden" else ""}><a href="$NEXT">""" +
        "<span>${escape(next?.label.orEmpty())}</span><strong>${escape(next?.title.orEmpty())}</strong></a></footer>"

    private fun metadata(article: Article, zone: ZoneId): String {
        val date = Instant.ofEpochMilli(article.summary.timestamp).atZone(zone)
            .format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM))
        return listOfNotNull(
            article.author.takeIf { it.isNotBlank() }?.let { """<span class="author">${escape(it)}</span>""" },
            "<span>${escape(date)}</span>",
            "<span>${article.summary.readingMinutes} min read</span>",
        ).joinToString("")
    }

    /** Embeds need scripts and frames. A card opens them in the browser instead. */
    fun body(article: Article): String {
        val html = article.contentHtml
        if (html.isEmpty()) return "<p>${escape(article.summary.excerpt)}</p>"
        if (!html.contains("<iframe", ignoreCase = true)) return html
        return frame.replace(html) { match ->
            val source = frameSource.find(match.groupValues[1])?.groupValues?.drop(1)?.firstOrNull { it.isNotEmpty() }
            readerLink(source?.replace("&amp;", "&"), article.originalUrl)?.let { url ->
                val name = url.host.removePrefix("www.")
                val youtube = name == "youtube.com" || name == "youtube-nocookie.com"
                val video = youtubeEmbed.matchEntire(url.encodedPath)?.groupValues?.get(1).takeIf { youtube }
                val target = video?.let { "https://www.youtube.com/watch?v=$it" } ?: url.toString()
                val action = if (youtube || name == "player.vimeo.com") "Open video" else "Open embed"
                val icon = if (action == "Open video") "▶" else "↗"
                val label = escape(if (youtube) "youtube.com" else name)
                """<a class="paper-embed" href="${escape(target)}" aria-label="$action, $label" """ +
                    """data-action="$icon $action" data-host="$label"></a>"""
            }.orEmpty()
        }
    }

    /** Shows the feed's image unless the article already contains it, possibly at another size. */
    private fun leadImage(article: Article): String {
        val image = article.summary.imageUrl ?: return ""
        val target = imageKey(image, null) ?: return ""
        val duplicate = images.findAll(article.contentHtml).flatMap { imageSources.findAll(it.value) }.any { source ->
            val value = source.groupValues[1].ifEmpty { source.groupValues[2] }
            // A srcset lists several addresses. A plain src can contain commas itself.
            (value.split(',') + value).any { imageKey(it.trim().substringBefore(' '), article.originalUrl) == target }
        }
        return if (duplicate) "" else """<img class="lead" src="${escape(image)}" alt="">"""
    }

    private fun imageKey(value: String, base: String?): String? =
        readerLink(value.replace("&amp;", "&"), base)?.let { it.host + it.encodedPath.replace(resized, "") }

    fun escape(text: String): String = buildString(text.length + 8) {
        for (char in text) when (char) {
            '&' -> append("&amp;")
            '<' -> append("&lt;")
            '>' -> append("&gt;")
            '"' -> append("&quot;")
            '\'' -> append("&#39;")
            else -> append(char)
        }
    }

    private fun newNonce(): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(16).also(random::nextBytes))

    // The type and spacing match apps/ios/Paper/ReaderTemplate.swift.
    private fun css(style: ReaderStyle): String {
        val colors = style.palette
        return """
            :root {
              --paper: ${colors.readerBackground.hex}; --ink: ${colors.ink.hex};
              --accent: ${colors.accent.hex}; --accent-ink: ${colors.accentInk.hex};
              --signal: ${colors.signal.hex}; --muted: ${colors.muted.hex};
              --soft: ${colors.soft.hex}; --rule: ${colors.line.hex};
              --highlight-fill: ${colors.highlightFill.hex}; --highlight-ink: ${colors.highlightInk.hex};
              --highlight-rule: ${colors.highlightRule.hex};
              --highlight-decoration: ${if (colors.black) "underline 1.5px solid var(--highlight-rule)" else "none"};
              --note-marker: ${if (colors.black) "var(--highlight-rule)" else "var(--accent)"};
              --body-ink: color-mix(in srgb, var(--ink) 92%, var(--muted));
              color-scheme: ${if (colors.dark) "dark" else "light"};
              font-size: ${style.fontSize + style.font.sizeAdjustment}px;
              font-synthesis: none;
              -webkit-text-size-adjust: 100%;
            }
            html { background: var(--paper); color: var(--ink); }
            body { margin: 0; }
            ::selection { background: var(--accent); color: var(--accent-ink); }
            main {
              margin-inline: auto;
              width: min(${style.column.pixels}px, calc((100% - 40px) * ${style.column.percent} / 100));
              padding: 24px 0 64px;
              overflow-wrap: anywhere;
              font: 1rem/${ReadingPreferences.lineHeight(style.lineHeight)} ${style.font.cssFamily};
              font-variant-numeric: ${if (style.font == ReaderFont.Alegreya) "lining-nums" else "normal"};
            }
            @media (min-width: 720px) { main { padding-top: 48px; } }
            main > header { padding-bottom: 28px; margin-bottom: 24px; border-bottom: 1px solid var(--rule); }
            header h1 {
              font-family: 'Literata Variable', Georgia, serif; font-weight: 625; line-height: 1.16;
              font-size: clamp(1.47rem, calc(5.2vw * ${style.fontSize / 19}), 2.21rem);
              letter-spacing: -.015em; margin: 8px 0;
            }
            .article-title { position: relative; }
            .article-title > a { position: absolute; inset: 0; touch-action: manipulation; }
            .feed, .metadata, .labels {
              font: max(13px, .68rem)/1.5 'Inter Variable', system-ui, sans-serif; color: var(--muted);
            }
            .feed { margin: 0; font-weight: 600; color: color-mix(in srgb, var(--ink) 78%, transparent); }
            .metadata, .labels { display: flex; flex-wrap: wrap; gap: 4px 12px; margin: 0; }
            .metadata { font-variant-numeric: tabular-nums; }
            .metadata .author { color: color-mix(in srgb, var(--ink) 82%, transparent); }
            .labels { list-style: none; padding: 0; margin-top: 12px; gap: 6px; }
            .labels li { background: var(--soft); border-radius: 6px; padding: 3px 10px; }
            .lead { display: block; width: 100%; margin-bottom: 1em; border-radius: 8px; }
            article { color: var(--body-ink); }
            mark.paper-passage {
              background: var(--highlight-fill); color: var(--highlight-ink);
              text-decoration: var(--highlight-decoration);
            }
            .paper-note { display: inline-block; padding: 8px; margin: -8px -4px; user-select: none; }
            .paper-note::after {
              content: ""; display: block; width: 9px; height: 9px;
              border-radius: 50% 50% 50% 0; background: var(--note-marker);
            }
            main > footer { margin-top: 2rem; border-top: 1px solid var(--rule); user-select: none; }
            main > footer a {
              display: block; padding: 16px 0; min-height: 48px; box-sizing: border-box;
              color: var(--muted); text-decoration: none; touch-action: manipulation;
              font: max(12px, .63rem)/1.4 'Inter Variable', system-ui, sans-serif;
            }
            main > footer a:active { background: var(--soft); }
            main > footer strong {
              display: block; margin-top: 4px; font-size: max(16px, .87rem); font-weight: 600; color: var(--ink);
            }
            article img { border-radius: 8px; }
            article p { margin: 0 0 1em; }
            article :is(h1, h2, h3, h4, h5, h6) { color: var(--ink); line-height: 1.25; margin: 1.3em 0 .45em; }
            article :is(h1, h2) { font-size: 1.25em; }
            article h3 { font-size: 1.1em; }
            article :is(h4, h5, h6) { font-size: 1em; }
            a { color: var(--signal); text-underline-offset: .15em; }
            figure, blockquote { margin-inline: 0; }
            blockquote { border-inline-start: 2px solid var(--rule); padding-inline-start: 1em; color: var(--muted); }
            figcaption { font-size: .82em; color: var(--muted); }
            img, video, audio, svg, embed, object { max-width: 100%; box-sizing: border-box; }
            img, video { height: auto; }
            iframe { display: none; }
            .paper-embed {
              display: flex; flex-wrap: wrap; align-items: center; gap: 4px 12px;
              box-sizing: border-box; max-width: 100%; min-height: 48px; margin-block: 1em;
              padding: 10px 14px; border-radius: 8px; background: var(--soft);
              color: var(--ink); text-decoration: none; user-select: none;
              font: 500 max(14px, .75rem)/1.4 'Inter Variable', system-ui, sans-serif;
            }
            .paper-embed::before { content: attr(data-action); }
            .paper-embed::after { content: attr(data-host); color: var(--muted); font-weight: 400; }
            pre, table { display: block; max-width: 100%; overflow-x: auto; }
            pre, code { background: var(--soft); border: 1px solid var(--rule); border-radius: 6px; }
            pre { padding: .8em 1em; }
            code { font-size: .85em; padding: .1em .3em; }
            pre code { background: none; border: 0; padding: 0; }
            table { border-collapse: collapse; }
            th, td { overflow-wrap: normal; padding: .45em .7em; border-bottom: 1px solid var(--rule); text-align: start; }
            hr { border: 0; border-top: 1px solid var(--rule); }
        """.trimIndent()
    }
}
