package io.github.cliophate.paper.data.api

sealed interface Stream {
    data object All : Stream
    data object Starred : Stream
    data class Category(val id: String) : Stream
    data class Feed(val id: String) : Stream
    data class View(val id: String) : Stream
    data class Label(val id: Int) : Stream

    val kind: String
        get() = when (this) {
            All -> "all"
            Starred -> "starred"
            is Category -> "category"
            is Feed -> "feed"
            is View -> "view"
            is Label -> "label"
        }

    private val identifier: String?
        get() = when (this) {
            All, Starred -> null
            is Category -> id
            is Feed -> id
            is View -> id
            is Label -> id.toString()
        }

    val query: List<Pair<String, String>>
        get() = listOfNotNull("kind" to kind, identifier?.let { "id" to it })

    val body: Map<String, String> get() = query.toMap()

    /** The order endpoint requires an ID even for the streams that have none. */
    val orderBody: Map<String, String> get() = body + ("id" to (identifier ?: kind))
}

enum class ReadFilter(val title: String) {
    Unread("Unread"), Starred("Starred"), All("All"), Read("Read"), Offline("Offline");

    fun includes(entry: Entry): Boolean = when (this) {
        Unread -> !entry.read
        Starred -> entry.starred
        Read -> entry.read
        All, Offline -> true
    }

    companion object {
        /** The bar above the list. Read and Offline live in its menu. */
        val PRIMARY = listOf(Unread, Starred, All)
    }
}

/** What the article list shows. Starred is a filter over All, so one state has one spelling. */
class StoryFilter private constructor(
    val stream: Stream,
    val query: String,
    val readFilter: ReadFilter,
    val recent: Boolean,
) {
    /** The global Starred endpoint also includes stars from inactive feeds. */
    val requestStream: Stream
        get() = if (stream == Stream.All && readFilter == ReadFilter.Starred) Stream.Starred else stream

    val searchQuery: String
        get() {
            val state = when {
                readFilter == ReadFilter.Read -> "is:read"
                readFilter == ReadFilter.Starred && stream != Stream.All -> "is:starred"
                else -> return query
            }
            return if (query.isEmpty()) state else "$state ($query)"
        }

    /** The server counts these before Paper asks to mark them read. */
    val requiresPreview: Boolean
        get() = stream is Stream.View || stream is Stream.Label || searchQuery.isNotEmpty() ||
            readFilter == ReadFilter.Starred

    val supportsOffline: Boolean get() = !recent && query.isEmpty() && stream !is Stream.View

    val canMarkRead: Boolean get() = !recent && readFilter != ReadFilter.Offline && readFilter != ReadFilter.Read

    fun copy(
        stream: Stream = this.stream,
        query: String = this.query,
        readFilter: ReadFilter = this.readFilter,
    ) = of(stream, query, readFilter)

    override fun equals(other: Any?) = other is StoryFilter && stream == other.stream && query == other.query &&
        readFilter == other.readFilter && recent == other.recent

    override fun hashCode() = listOf(stream, query, readFilter, recent).hashCode()
    override fun toString() = "StoryFilter($stream, $readFilter, query=$query, recent=$recent)"

    companion object {
        val Recent = StoryFilter(Stream.All, "", ReadFilter.All, recent = true)

        fun of(stream: Stream, query: String = "", readFilter: ReadFilter = ReadFilter.All) = StoryFilter(
            stream = if (stream == Stream.Starred) Stream.All else stream,
            query = query.trim(),
            readFilter = if (stream == Stream.Starred) ReadFilter.Starred else readFilter,
            recent = false,
        )
    }
}
