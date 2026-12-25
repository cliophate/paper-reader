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

    fun foldersOf(feedId: String): List<Folder> = folders.filter { folder -> folder.feeds.any { it.id == feedId } }
}
