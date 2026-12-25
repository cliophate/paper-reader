package io.github.cliophate.paper.data.api

import kotlinx.serialization.Serializable

/** Unread changes that have not reached the server's counts yet. */
class UnreadDeltas {
    val feeds = mutableMapOf<String, Int>()
    val labels = mutableMapOf<Int, Int>()

    fun add(delta: Int, feed: String, labelIds: Collection<Int>) {
        feeds[feed] = (feeds[feed] ?: 0) + delta
        labelIds.toSet().forEach { labels[it] = (labels[it] ?: 0) + delta }
    }
}

@Serializable
data class NavigationSnapshot(
    val unread: Int,
    val starred: Int,
    val folders: List<Folder>,
    val uncategorized: List<Feed>,
    val savedViews: List<SavedView>,
    val labels: List<PaperLabel>? = null,
) {
    /** A feed can sit in several folders. Each feed appears once here. */
    val feeds: List<Feed> get() = (folders.flatMap { it.feeds } + uncategorized).distinctBy { it.id }

    fun adjusting(
        unreadByFeed: Map<String, Int>,
        unreadByLabel: Map<Int, Int> = emptyMap(),
        starredDelta: Int = 0,
    ): NavigationSnapshot {
        if (unreadByFeed.isEmpty() && unreadByLabel.isEmpty() && starredDelta == 0) return this
        fun adjust(feed: Feed) = feed.copy(unread = maxOf(0, feed.unread + (unreadByFeed[feed.id] ?: 0)))
        return copy(
            unread = maxOf(0, unread + feeds.sumOf { unreadByFeed[it.id] ?: 0 }),
            starred = maxOf(0, starred + starredDelta),
            folders = folders.map { folder ->
                val feeds = folder.feeds.map(::adjust)
                folder.copy(unread = feeds.sumOf { it.unread }, feeds = feeds)
            },
            uncategorized = uncategorized.map(::adjust),
            labels = labels?.map { label ->
                val delta = unreadByLabel[label.id]
                if (label.unreadCount == null || delta == null) label
                else label.copy(unreadCount = maxOf(0, label.unreadCount + delta))
            },
        )
    }

    fun title(stream: Stream): String = when (stream) {
        Stream.All -> "All"
        Stream.Starred -> "Starred"
        is Stream.Category -> folders.firstOrNull { it.id == stream.id }?.title ?: "Folder"
        is Stream.Feed -> feeds.firstOrNull { it.id == stream.id }?.title ?: "Feed"
        is Stream.Label -> labels?.firstOrNull { it.id == stream.id }?.title ?: "Label"
        is Stream.View -> savedViews.firstOrNull { it.id == stream.id }?.title ?: "Saved view"
    }

    /** Null when the server doesn't count this stream. */
    fun unreadCount(stream: Stream): Int? = when (stream) {
        Stream.All -> unread
        is Stream.Category -> folders.firstOrNull { it.id == stream.id }?.unread
        is Stream.Feed -> feeds.firstOrNull { it.id == stream.id }?.unread
        is Stream.Label -> labels?.firstOrNull { it.id == stream.id }?.unreadCount
        Stream.Starred, is Stream.View -> null
    }

    /** The next folder or feed with unread articles, in sidebar order, starting over at the end. */
    fun nextUnread(after: Stream): Stream? {
        if (after == Stream.All) return null
        val loose = uncategorized.map { Stream.Feed(it.id) to it.unread }
        val sources: List<Pair<Stream, Int>> = if (after is Stream.Category) {
            folders.map { Stream.Category(it.id) to it.unread } + loose
        } else {
            folders.flatMap { it.feeds }.map { Stream.Feed(it.id) to it.unread } + loose
        }
        val start = sources.indexOfFirst { it.first == after } + 1
        return (sources.drop(start) + sources.take(start)).firstOrNull { it.first != after && it.second > 0 }?.first
    }

    fun foldersOf(feedId: String): List<Folder> = folders.filter { folder -> folder.feeds.any { it.id == feedId } }

    /** Zeroes unread counts for a whole stream as soon as Mark all read succeeds. */
    fun clearingUnread(stream: Stream): NavigationSnapshot {
        val byFeed = mutableMapOf<String, Int>()
        val byLabel = mutableMapOf<Int, Int>()
        when (stream) {
            Stream.All -> {
                feeds.forEach { if (it.unread > 0) byFeed[it.id] = -it.unread }
                labels?.forEach { label -> label.unreadCount?.takeIf { it > 0 }?.let { byLabel[label.id] = -it } }
            }
            is Stream.Category -> folders.firstOrNull { it.id == stream.id }?.feeds
                ?.forEach { if (it.unread > 0) byFeed[it.id] = -it.unread }
            is Stream.Feed -> feeds.firstOrNull { it.id == stream.id }
                ?.takeIf { it.unread > 0 }?.let { byFeed[it.id] = -it.unread }
            is Stream.Label -> labels?.firstOrNull { it.id == stream.id }?.unreadCount
                ?.takeIf { it > 0 }?.let { byLabel[stream.id] = -it }
            Stream.Starred, is Stream.View -> return this
        }
        return adjusting(byFeed, byLabel)
    }
}
