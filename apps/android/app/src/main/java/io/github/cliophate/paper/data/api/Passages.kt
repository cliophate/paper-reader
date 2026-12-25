package io.github.cliophate.paper.data.api

import android.text.Html

/** A highlight to draw into an article. */
data class PassageMark(val anchor: PassageAnchor, val hasNotes: Boolean)

/**
 * Finds saved passages in an article and marks them in its HTML. This is src/client/passage.ts
 * in Kotlin, so Android, the iPad and the web agree on where a highlight sits.
 */
object Passages {
    private const val REQUIRED_CONTEXT = 24
    private val startsWithWord = Regex("^[\\p{L}\\p{M}\\p{N}_]")
    private val endsWithWord = Regex("[\\p{L}\\p{M}\\p{N}_]$")

    /** The passage the whole saved quote is trimmed to. Older clients kept spaces around it. */
    private fun trimmed(anchor: PassageAnchor): PassageAnchor {
        val (exact, prefix, suffix) = anchor.quote
        val leading = exact.indexOfFirst { !isSpace(it) }.let { if (it < 0) exact.length else it }
        val text = exact.trim(::isSpace)
        val start = anchor.position.start + leading
        return PassageAnchor(
            anchor.body,
            PassageAnchor.Quote(
                text, (prefix + exact.take(leading)).takeLast(64), (exact.drop(leading + text.length) + suffix).take(64),
            ),
            PassageAnchor.Position(start, start + text.length),
        )
    }

    /** What JavaScript's \s matches. Kotlin's isWhitespace leaves out the no-break space. */
    private fun isSpace(char: Char) = char in '\t'..'\r' || char.code == 0xFEFF || when (char.category) {
        CharCategory.SPACE_SEPARATOR, CharCategory.LINE_SEPARATOR, CharCategory.PARAGRAPH_SEPARATOR -> true
        else -> false
    }

    /** Text with every run of spaces reduced to one. [offsets] maps each boundary back to the original. */
    class Index(raw: String) {
        val text: String
        val offsets: IntArray

        init {
            val result = StringBuilder(raw.length)
            val starts = IntArray(raw.length + 1)
            var inSpace = false
            raw.forEachIndexed { at, char ->
                val space = isSpace(char)
                if (!space || !inSpace) {
                    starts[result.length] = at
                    result.append(if (space) ' ' else char)
                }
                inSpace = space
            }
            starts[result.length] = raw.length
            text = result.toString()
            offsets = starts.copyOf(result.length + 1)
        }
    }

    /** Null when the passage is gone or can't be told apart from another one. */
    fun locate(index: Index, body: PassageAnchor.Body, anchor: PassageAnchor): IntRange? {
        val saved = trimmed(anchor)
        val text = index.text
        val exact = Index(saved.quote.exact).text
        if (exact.isEmpty()) return null
        val prefix = Index(saved.quote.prefix).text
        val suffix = Index(saved.quote.suffix).text
        if (prefix.isEmpty() && suffix.isEmpty()) return if (text == exact) 0 until index.offsets[text.length] else null
        var best: IntRange? = null
        var score = -1
        var tied = false
        var at = text.indexOf(exact)
        while (at >= 0) {
            val end = at + exact.length
            var left = 0
            while (left < prefix.length && at - left > 0 && text[at - left - 1] == prefix[prefix.length - left - 1]) left++
            var right = 0
            while (right < suffix.length && end + right < text.length && text[end + right] == suffix[right]) right++
            // A common sentence ending on one side can't make up for a different subject on the other.
            val fits = left >= minOf(REQUIRED_CONTEXT, prefix.length) && right >= minOf(REQUIRED_CONTEXT, suffix.length) &&
                // With no saved neighbor at the article's edge, the word itself must still end there.
                !(suffix.isEmpty() && endsWithWord.containsMatchIn(exact) && startsWithWord.containsMatchIn(text.drop(end).take(2))) &&
                !(prefix.isEmpty() && startsWithWord.containsMatchIn(exact) && endsWithWord.containsMatchIn(text.take(at).takeLast(2)))
            if (fits) {
                val start = index.offsets[at]
                val sameSpot = start == saved.position.start &&
                    (body == anchor.body || (left == prefix.length && right == suffix.length))
                val rank = (left + right) * 2 + if (sameSpot) 1 else 0
                if (rank > score) {
                    best = start until index.offsets[end]
                    score = rank
                    tied = false
                } else if (rank == score) {
                    tied = true
                }
            }
            at = text.indexOf(exact, at + 1)
        }
        return if (tied) null else best
    }

    // Reading the text out of sanitized HTML

    private class TextNode(
        /** Where this node's text starts in the article's text. */
        val start: Int,
        val text: String,
        /** Where each character comes from in the HTML, with one more entry for the end. */
        val source: IntArray,
        val inLink: Boolean,
    )

    private class Document(val text: String, val nodes: List<TextNode>)

    private class Element(val name: String, val block: Int)

    private val blocks = setOf("p", "li", "blockquote", "pre", "div", "h1", "h2", "h3", "h4", "h5", "h6", "td", "figcaption")
    private val empty = setOf("area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr")
    private val tag = Regex("<(/?)([A-Za-z][A-Za-z0-9-]*)(?:[^>\"']+|\"[^\"]*\"|'[^']*')*+>|<!--.*?-->|<![^>]*>", RegexOption.DOT_MATCHES_ALL)
    private val entity = Regex("&(?:#(\\d{1,7})|#[xX]([0-9a-fA-F]{1,6})|([A-Za-z][A-Za-z0-9]{1,31}));")

    /** The article's text the way passageText() sees it, with a line break between blocks. */
    private fun read(html: String): Document {
        val text = StringBuilder()
        val nodes = mutableListOf<TextNode>()
        val open = ArrayDeque<Element>()
        var blockCount = 0
        var previousBlock = 0

        fun add(from: Int, to: Int) {
            if (from == to) return
            val block = open.lastOrNull()?.block ?: 0
            if (block != previousBlock && text.isNotEmpty() && !text.endsWith('\n')) text.append('\n')
            previousBlock = block
            val content = StringBuilder(to - from)
            val source = IntArray(to - from + 1)
            var at = from
            fun plain(end: Int) {
                while (at < end) {
                    source[content.length] = at
                    content.append(html[at++])
                }
            }
            for (match in entity.findAll(html.substring(from, to))) {
                plain(from + match.range.first)
                val value = decode(match)
                value.forEach {
                    source[content.length] = at
                    content.append(it)
                }
                at = from + match.range.last + 1
            }
            plain(to)
            source[content.length] = to
            nodes += TextNode(text.length, content.toString(), source.copyOf(content.length + 1), open.any { it.name == "a" })
            text.append(content)
        }

        var at = 0
        for (match in tag.findAll(html)) {
            add(at, match.range.first)
            at = match.range.last + 1
            val name = match.groupValues[2].lowercase()
            when {
                name.isEmpty() -> Unit
                name == "br" -> text.append('\n')
                name in empty -> Unit
                match.groupValues[1].isNotEmpty() -> {
                    val index = open.indexOfLast { it.name == name }
                    if (index >= 0) while (open.size > index) open.removeLast()
                }
                else -> open += Element(name, if (name in blocks) ++blockCount else open.lastOrNull()?.block ?: 0)
            }
        }
        add(at, html.length)
        return Document(text.toString(), nodes)
    }

    private fun decode(match: MatchResult): String {
        val (decimal, hex, name) = match.destructured
        val code = decimal.toIntOrNull() ?: hex.toIntOrNull(16)
        return when {
            code != null -> if (Character.isValidCodePoint(code)) String(Character.toChars(code)) else Char(0xFFFD).toString()
            name == "amp" -> "&"
            name == "lt" -> "<"
            name == "gt" -> ">"
            name == "quot" -> "\""
            name == "nbsp" -> Char(0xA0).toString()
            // Paper's sanitizer only writes the five above. Android knows the rest.
            else -> Html.fromHtml(match.value, Html.FROM_HTML_MODE_LEGACY).toString().ifEmpty { match.value }
        }
    }

    // Marking

    private class Piece(val start: Int, val end: Int, val mark: PassageMark, val inLink: Boolean)

    /**
     * Wraps every passage found in [html] in mark elements. A passage can cross elements, so it
     * becomes one mark per text node. The first carries the ID the reader scrolls to.
     */
    fun mark(html: String, body: PassageAnchor.Body, marks: List<PassageMark>): String {
        if (marks.isEmpty()) return html
        val document = read(html)
        val index = Index(document.text)
        val found = marks.distinctBy { it.anchor.key }
            .mapNotNull { mark -> locate(index, body, mark.anchor)?.let { it to mark } }
            .sortedBy { it.first.first }
        if (found.isEmpty()) return html

        val pieces = mutableListOf<Piece>()
        for (node in document.nodes) {
            // Spaces between table rows aren't text on screen, and an element there would break the table.
            if (node.text.all(::isSpace)) continue
            val here = found.filter { (range) -> range.first < node.start + node.text.length && range.last >= node.start }
            val edges = here.flatMap { (range) -> listOf(range.first, range.last + 1) }
                .map { (it - node.start).coerceIn(0, node.text.length) }.distinct().sorted()
            edges.zipWithNext { from, to ->
                // Where highlights overlap, the shorter one shows, so neither disappears.
                val mark = here.filter { (range) -> node.start + from in range }
                    .minByOrNull { (range) -> range.last - range.first } ?: return@zipWithNext
                pieces += Piece(node.source[from], node.source[to], mark.second, node.inLink)
            }
        }

        val last = pieces.associateBy { it.mark }
        val started = mutableSetOf<PassageMark>()
        val result = StringBuilder(html.length + pieces.size * 96)
        var at = 0
        for (piece in pieces) {
            val key = piece.mark.anchor.key
            result.append(html, at, piece.start).append("<mark class=\"paper-passage\" data-passage=\"").append(key).append('"')
            if (started.add(piece.mark)) result.append(" id=\"").append(ELEMENT).append(key).append('"')
            result.append('>').append(html, piece.start, piece.end).append("</mark>")
            // A link can't sit inside another link. The Highlights sheet lists its notes too.
            if (piece.mark.hasNotes && last[piece.mark] === piece && !piece.inLink) {
                result.append("<a class=\"paper-note\" href=\"").append(LINK).append(key).append("\" aria-label=\"Edit note\"></a>")
            }
            at = piece.end
        }
        return result.append(html, at, html.length).toString()
    }

    /** Prefix of the ID on the first mark of a passage. */
    const val ELEMENT = "paper-passage-"

    /** Tapping a note marker opens this address. The reader catches it before anything loads. */
    const val LINK = "https://appassets.androidplatform.net/reader/passage/"
}
