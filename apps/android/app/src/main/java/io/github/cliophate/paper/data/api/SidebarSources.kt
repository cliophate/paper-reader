package io.github.cliophate.paper.data.api

/**
 * The folders and feeds the sidebar shows for a filter. Unread and Starred leave out sources
 * with nothing in them. While [stars] is null the counts are unknown, so everything stays.
 */
class SidebarSources(navigation: NavigationSnapshot, filter: ReadFilter, stars: Map<Stream, Int>?) {
    val folders: List<Folder>
    val feeds: List<Feed>

    /** Counts to show beside a source. A stream without an entry has no count. */
    val counts: Map<Stream, Int>

    val isEmpty: Boolean get() = folders.isEmpty() && feeds.isEmpty()

    init {
        val totals = mutableMapOf<Stream, Int>()
        // A feed can belong to several folders. The sidebar shows it under the first.
        val seen = mutableSetOf<String>()

        fun visible(feeds: List<Feed>) = feeds.filter { feed ->
            if (!seen.add(feed.id)) return@filter false
            val key = Stream.Feed(feed.id)
            val count = when (filter) {
                ReadFilter.Unread -> feed.unread
                ReadFilter.Starred -> stars?.let { it[key] ?: 0 }
                else -> null
            }
            if (count != null) totals[key] = count
            count != 0
        }

        folders = navigation.folders.mapNotNull { folder ->
            val members = visible(folder.feeds)
            val count = when (filter) {
                ReadFilter.Unread -> if (members.isEmpty()) 0 else minOf(folder.unread, folder.feeds.distinctBy { it.id }.sumOf { it.unread })
                ReadFilter.Starred -> stars?.let { counts ->
                    folder.feeds.distinctBy { it.id }.sumOf { counts[Stream.Feed(it.id)] ?: 0 }
                }
                else -> null
            }
            if (count != null) totals[Stream.Category(folder.id)] = count
            if (count != null && count <= 0) null else folder.copy(feeds = members)
        }
        feeds = visible(navigation.uncategorized)
        counts = totals
    }
}

/** Counts the navigation snapshot doesn't carry. */
data class SidebarCounts(
    /** Starred articles by feed and label. [Stream.All] holds the total. Null while unknown. */
    val stars: Map<Stream, Int>? = null,
    /** By saved view ID. */
    val views: Map<String, ViewCount> = emptyMap(),
) {
    companion object {
        const val PAGE = 250

        /**
         * Uses this device's stars when it has them all. A large library can have more, and a
         * source must not disappear because of a partial copy, so those are paged from the server.
         */
        suspend fun starred(
            api: OfflineTransport,
            total: Int,
            online: Boolean,
            cached: suspend () -> Map<Stream, Int>,
            projected: suspend (List<Entry>) -> List<Entry>,
        ): Map<Stream, Int> {
            if (total == 0) return emptyMap()
            val saved = cached()
            if (saved[Stream.All] == total || !online) return saved
            val counts = mutableMapOf<Stream, Int>()
            val seen = mutableSetOf<String>()
            val cursors = mutableSetOf<String>()
            var cursor = ""
            do {
                val page = api.entries(Stream.Starred, continuation = cursor, limit = PAGE)
                for (entry in projected(page.items)) {
                    if (entry.starred && seen.add(entry.id)) count(counts, entry.feedId, entry.labels.orEmpty().mapNotNull { it.id })
                }
                cursor = page.continuation
                if (cursor.isNotEmpty() && !cursors.add(cursor)) throw PaperError.InvalidResponse()
            } while (cursor.isNotEmpty())
            return counts
        }

        fun count(counts: MutableMap<Stream, Int>, feed: String, labels: Collection<Int>) {
            (listOf(Stream.All, Stream.Feed(feed)) + labels.map { Stream.Label(it) }).forEach {
                counts[it] = (counts[it] ?: 0) + 1
            }
        }

        /** The counts endpoint only covers Unread. Other filters look at one page of each view. */
        suspend fun views(
            api: PaperApi,
            views: List<SavedView>,
            filter: ReadFilter,
            projected: suspend (List<Entry>) -> List<Entry>,
        ): Map<String, ViewCount> {
            if (filter == ReadFilter.Unread) return api.unreadViewCounts()
            return views.mapNotNull { view ->
                val request = StoryFilter.of(Stream.View(view.id), readFilter = filter)
                val page = try {
                    api.entries(request.requestStream, request.searchQuery, limit = PAGE)
                } catch (_: PaperError.Server) {
                    // One stale view shouldn't hide the counts of the others.
                    return@mapNotNull null
                }
                view.id to ViewCount(projected(page.items).count(filter::includes), page.continuation.isNotEmpty())
            }.toMap()
        }
    }
}

/** What to look for once the reader reaches the end of a list: the folders after it in the sidebar. */
data class FolderRequest(
    val current: String,
    val filter: StoryFilter,
    val candidates: List<Candidate>,
    val online: Boolean,
) {
    data class Candidate(val id: String, val title: String)

    companion object {
        fun of(
            current: String, filter: StoryFilter, navigation: NavigationSnapshot, stars: Map<Stream, Int>?, online: Boolean,
        ): FolderRequest? {
            if (filter.query.isNotEmpty() || filter.recent || filter.readFilter == ReadFilter.Offline) return null
            val folders = navigation.folders
            val start = when (val stream = filter.stream) {
                is Stream.Category -> folders.indexOfFirst { it.id == stream.id }.also { if (it < 0) return null } + 1
                is Stream.Feed -> folders.indexOfFirst { folder -> folder.feeds.any { it.id == stream.id } } + 1
                is Stream.Label, is Stream.View -> 0
                Stream.All, Stream.Starred -> return null
            }
            val candidates = folders.drop(start).filter { folder ->
                when (filter.readFilter) {
                    ReadFilter.Unread -> folder.unread > 0
                    ReadFilter.Starred -> stars == null || folder.feeds.any { (stars[Stream.Feed(it.id)] ?: 0) > 0 }
                    else -> true
                }
            }.map { Candidate(it.id, it.title) }
            return if (candidates.isEmpty()) null else FolderRequest(current, filter, candidates, online)
        }
    }
}
