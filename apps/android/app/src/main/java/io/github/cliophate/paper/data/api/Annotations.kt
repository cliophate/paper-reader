package io.github.cliophate.paper.data.api

import kotlinx.serialization.Serializable

/** A saved passage, in the same shape the web and iPad readers write. Offsets are UTF-16 units. */
@Serializable
data class PassageAnchor(val body: Body, val quote: Quote, val position: Position) {
    @Serializable
    enum class Body { feed, full }

    @Serializable
    data class Quote(val exact: String, val prefix: String, val suffix: String)

    @Serializable
    data class Position(val start: Int, val end: Int)

    /** Names the passage in the page. It stays the same when the server assigns the highlight an ID. */
    val key: String get() = "$body-${position.start}-${position.end}"

    companion object {
        const val MAX_LENGTH = 32_000
        const val MAX_NOTE = 32_000
    }
}

/** One highlight, or a note. Notes on a highlight have a [parentId] and no [anchor]. */
@Serializable
data class LibraryAnnotation(
    val id: Long,
    val entryId: String,
    val parentId: Long? = null,
    val anchor: PassageAnchor? = null,
    val note: String = "",
    val createdAt: String = "",
    val title: String = "",
    val author: String = "",
    val publishedAt: String = "",
    val url: String? = null,
    val revision: Long? = null,
)

@Serializable
data class LibraryAnnotationPage(
    val items: List<LibraryAnnotation> = emptyList(),
    val parents: Map<Long, PassageAnchor> = emptyMap(),
    val next: Long? = null,
) {
    fun appending(page: LibraryAnnotationPage) =
        LibraryAnnotationPage(items + page.items, parents + page.parents, page.next)

    /** A search can match a note without its highlight. Exports need both. */
    fun includingParents(rows: List<LibraryAnnotation>): List<LibraryAnnotation> {
        val ids = rows.map { it.id }.toMutableSet()
        return rows + rows.mapNotNull { row ->
            val parent = row.parentId?.takeIf(ids::add) ?: return@mapNotNull null
            parents[parent]?.let { row.copy(id = parent, parentId = null, note = "", anchor = it, revision = null) }
        }
    }
}

@Serializable
data class HighlightCreate(val entryId: String, val anchor: PassageAnchor, val clientId: String)

data class ReaderHighlight(val id: Long, val anchor: PassageAnchor, val notes: List<LibraryAnnotation>)

/** The annotation calls the highlight queue makes. Tests swap in a scripted server. */
interface HighlightTransport {
    suspend fun annotations(entryId: String): List<LibraryAnnotation>
    suspend fun createHighlight(create: HighlightCreate): Long
    suspend fun createNote(entryId: String, parentId: Long, note: String, clientId: String): Long
    suspend fun editNote(entryId: String, id: Long, revision: Long, note: String)
    suspend fun deleteAnnotation(id: Long, revision: Long)
}
