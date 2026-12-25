package io.github.cliophate.paper.data.api

/** One article in the highlight library, newest highlight first. */
data class HighlightGroup(
    val entryId: String,
    val title: String,
    /** ISO 8601, when the article came out. */
    val date: String,
    val url: String?,
    val highlights: List<Highlight>,
) {
    /** With a search, [notes] only has the ones that match, unless the passage itself does. */
    data class Highlight(val id: Long, val anchor: PassageAnchor, val notes: List<LibraryAnnotation>, val source: LibraryAnnotation) {
        val shown: ReaderHighlight get() = ReaderHighlight(id, anchor, notes)
    }

    companion object {
        /** Notes without a highlight aren't listed, like on the iPad. */
        fun grouped(page: LibraryAnnotationPage, search: String = ""): List<HighlightGroup> {
            val term = search.trim().take(200).lowercase()
            val unique = page.items.asReversed().associateBy { it.id }
            return unique.values.filter { it.anchor != null || it.parentId != null }.groupBy { it.entryId }.mapNotNull { (entryId, rows) ->
                val marks = rows.groupBy { it.parentId ?: it.id }
                val highlights = marks.keys.sortedDescending().mapNotNull { id ->
                    val items = marks.getValue(id)
                    val anchor = unique[id]?.anchor ?: page.parents[id] ?: return@mapNotNull null
                    val sample = items.first()
                    val notes = items.filter { it.parentId != null }.sortedByDescending { it.id }
                    val matches = listOf(sample.title, sample.author, anchor.quote.exact).any { it.lowercase().contains(term) }
                    val shown = if (matches) notes else notes.filter { it.note.lowercase().contains(term) }
                    if (!matches && shown.isEmpty()) return@mapNotNull null
                    val source = unique[id] ?: sample.copy(id = id, parentId = null, note = "", anchor = anchor, revision = null)
                    Highlight(id, anchor, shown, source)
                }
                val newest = highlights.firstOrNull() ?: return@mapNotNull null
                val sample = marks.getValue(newest.id).first()
                HighlightGroup(entryId, sample.title, sample.publishedAt.ifEmpty { sample.createdAt }, sample.url, highlights)
            }.sortedByDescending { it.highlights.first().id }
        }
    }
}

/** Writes highlights as Markdown. The output matches src/client/annotationExport.ts character for character. */
object AnnotationExport {
    fun markdown(items: List<LibraryAnnotation>): String = items.groupBy { it.entryId }.values.joinToString("\n\n---\n\n") { rows ->
        val article = rows.first()
        val metadata = listOf(literal(article.author), literal(article.publishedAt), sourceLink(article.url))
        val passages = rows.groupBy { it.parentId ?: it.id }.values.flatMap { group ->
            val quote = group.firstNotNullOfOrNull { it.anchor }?.quote?.exact.orEmpty()
            listOf(if (quote.isEmpty()) "" else literal(quote).lines().joinToString("\n") { "> $it" }) +
                group.map { literal(it.note) }
        }
        (listOf("# " + literal(article.title.replace(Regex("[\\r\\n]+"), " "))) + metadata + passages)
            .filter { it.isNotEmpty() }.joinToString("\n\n")
    } + "\n"

    /** Escapes everything Markdown could read as formatting, and keeps spaces that would vanish. */
    private fun literal(text: String): String =
        text.replace("\r\n", "\n").replace('\r', '\n').split('\n').joinToString("\n") { line ->
            buildString {
                var leading = true
                var spaces = 0
                for (char in line) {
                    if (char == ' ') {
                        spaces += 1
                        continue
                    }
                    append((if (leading) "&#32;" else " ").repeat(spaces))
                    spaces = 0
                    if (leading && char == '\t') {
                        append("&#9;")
                        continue
                    }
                    leading = false
                    if (char.code in 33..47 || char.code in 58..64 || char.code in 91..96 || char.code in 123..126) append('\\')
                    append(char)
                }
                // Two spaces at the end of a line would be a hard break.
                if (spaces == 1) append(if (leading) "&#32;" else " ")
            }
        }

    private fun sourceLink(url: String?): String = readerLink(url)?.let { "<$it>" }.orEmpty()

    /** The rows an export of [page] should contain. [entryId] limits it to one article. */
    fun rows(page: LibraryAnnotationPage, entryId: String? = null, search: String = ""): List<LibraryAnnotation> {
        var rows = if (entryId == null) page.items else page.items.filter { it.entryId == entryId }
        if (search.isNotBlank()) {
            val found = HighlightGroup.grouped(page, search).flatMap { it.highlights }
                .flatMap { highlight -> highlight.notes.map { it.id } + highlight.id }.toSet()
            rows = rows.filter { it.id in found }
        }
        rows = page.includingParents(rows)
        return if (entryId == null && search.isBlank()) rows.sortedBy { it.entryId } else rows
    }
}
