package io.github.cliophate.paper.data.local

import androidx.room.withTransaction
import androidx.sqlite.db.SimpleSQLiteQuery
import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.ArticleLabel
import io.github.cliophate.paper.data.api.ArticleOperation
import io.github.cliophate.paper.data.api.ChangePage
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.EntryPage
import io.github.cliophate.paper.data.api.MutationResult
import io.github.cliophate.paper.data.api.NavigationResult
import io.github.cliophate.paper.data.api.NavigationSnapshot
import io.github.cliophate.paper.data.api.OfflineState
import io.github.cliophate.paper.data.api.OfflineTransport
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperJson
import io.github.cliophate.paper.data.api.PaperLabel
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.ReadingReceipt
import io.github.cliophate.paper.data.api.SidebarCounts
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.api.SyncCursor
import io.github.cliophate.paper.data.api.UnreadDeltas
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.zip.GZIPInputStream
import java.util.zip.GZIPOutputStream
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.serializer

/** How much of the library this device mirrors. Summaries are cheap, bodies follow the article cap. */
data class OfflineWindow(
    val unread: Int = 5_000,
    val starred: Int = 2_000,
    val recentRead: Int = 500,
    val articleRequests: Int = 300,
) {
    fun limit(stage: Rebuild) = when (stage) {
        Rebuild.Unread -> unread
        Rebuild.Starred -> starred
        Rebuild.RecentRead -> recentRead
    }
}

@Serializable
enum class Rebuild { Unread, Starred, RecentRead }

/** Where sync resumes. While [rebuild] is set, the first download is still paging through lists. */
@Serializable
data class Checkpoint(
    val cursor: SyncCursor,
    val etag: String? = null,
    val rebuild: Rebuild? = null,
    val continuation: String = "",
    val count: Int = 0,
    val pages: Int = 0,
    val reverse: Boolean = false,
    val recentReadDirty: Boolean = false,
)

data class OfflineUsage(val articles: Int = 0, val bytes: Long = 0)

data class OfflineSnapshot(
    val supported: Boolean?,
    val hasLocalLists: Boolean,
    val navigation: NavigationSnapshot?,
    val usage: OfflineUsage,
    val pendingCount: Int,
    val notice: String?,
    val queueIssue: String?,
)

data class ListCursor(val stamp: Long, val link: Long, val id: String) {
    constructor(entry: Entry) : this(entry.timestamp, entry.linkNumber ?: 0, entry.id)
}

@Serializable
private data class Notices(val messages: List<String> = emptyList(), val count: Int = 0) {
    fun adding(message: String) = Notices(if (messages.size < 3) messages + message else messages, count + 1)

    val text: String?
        get() {
            if (messages.isEmpty()) return null
            val more = count - messages.size
            return (messages + listOfNotNull("$more more article changes need attention.".takeIf { more > 0 }))
                .joinToString("\n\n")
        }
}

@Serializable
private data class FullTextLearning(val articles: Map<String, List<String>> = emptyMap()) {
    fun learned(feedId: String) = (articles[feedId]?.size ?: 0) >= 3

    fun recording(feedId: String, articleId: String): FullTextLearning {
        val seen = articles[feedId].orEmpty()
        return if (seen.size >= 3 || articleId in seen) this else copy(articles = articles + (feedId to seen + articleId))
    }
}

/** The offline library for one server. Every read-modify-write runs in a Room transaction. */
class OfflineStore(
    private val database: PaperDatabase,
    val window: OfflineWindow = OfflineWindow(),
    private val byteLimit: Long = BYTE_LIMIT,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private val dao = database.library()

    /** Highlights and notes share this database, so signing out removes them too. */
    val highlights: HighlightDao get() = database.highlights()

    @Volatile var supported: Boolean? = null
    @Volatile var articleCap = DEFAULT_CAP
    @Volatile private var prepared = false
    @Volatile private var navigationRequest: UUID? = null
    @Volatile private var navigationGeneration = 0

    /**
     * The revision the reader opened. A background sync can bring a newer position
     * before the visit ends, and the server must still see that as a conflict.
     */
    private val readingBases = ConcurrentHashMap<String, String>()

    suspend fun prepare() {
        if (prepared) return
        boundWindow()
        if (checkpoint() != null) supported = true
        prepared = true
    }

    suspend fun changeCap(cap: Int) {
        articleCap = cap
        prune()
    }

    // Settings

    suspend fun checkpoint(): Checkpoint? = setting(CHECKPOINT)
    suspend fun labels(): List<PaperLabel> = setting(LABELS) ?: emptyList()
    suspend fun navigation(): NavigationSnapshot? = setting(NAVIGATION)
    suspend fun navigationNeedsRefresh(): Boolean = setting<Boolean>(NAVIGATION_DIRTY) == true
    suspend fun recentReading(): List<Entry>? = setting(RECENT)
    suspend fun saveRecentReading(entries: List<Entry>) = set(RECENT, entries)
    suspend fun notice(): String? = setting<Notices>(NOTICES)?.text
    suspend fun dismissNotice() = dao.deleteSettings(listOf(NOTICES))
    suspend fun learnedFullText(feedId: String) = setting<FullTextLearning>(LEARNING)?.learned(feedId) == true

    suspend fun recordManualFullText(entry: Entry) = database.withTransaction {
        set(LEARNING, (setting<FullTextLearning>(LEARNING) ?: FullTextLearning()).recording(entry.feedId, entry.id))
    }

    private suspend fun addNotice(message: String) = set(NOTICES, (setting<Notices>(NOTICES) ?: Notices()).adding(message))

    private suspend fun markNavigationDirty() {
        set(NAVIGATION_DIRTY, true)
        navigationGeneration += 1
    }

    suspend fun refreshNavigation(api: OfflineTransport): NavigationSnapshot? {
        val request = UUID.randomUUID()
        navigationRequest = request
        val generation = navigationGeneration
        val response = api.navigation(setting(NAVIGATION_ETAG))
        database.withTransaction {
            // A later request or a cleared cache owns the row now.
            if (navigationRequest != request) return@withTransaction
            if (response is NavigationResult.Updated) {
                set(NAVIGATION, response.navigation)
                if (response.etag != null) set(NAVIGATION_ETAG, response.etag)
                else dao.deleteSettings(listOf(NAVIGATION_ETAG))
            }
            if (navigationGeneration == generation) dao.deleteSettings(listOf(NAVIGATION_DIRTY))
        }
        return navigation()
    }

    suspend fun snapshot(): OfflineSnapshot = database.withTransaction {
        val checkpoint = checkpoint()
        val supported = supported ?: if (checkpoint == null) null else true
        val navigation = navigation()?.let { countingEdits(it) }
        val heads = dao.queueHeads()
        OfflineSnapshot(
            supported = supported,
            hasLocalLists = supported == true && checkpoint != null,
            navigation = navigation,
            usage = usage(),
            pendingCount = dao.editCount(),
            notice = notice(),
            queueIssue = heads.firstNotNullOfOrNull { edit ->
                edit.rejection ?: "An article change is still waiting to sync.".takeIf { RetryPolicy.isStuck(edit, now()) }
            },
        )
    }

    /** The server counts a queued change only once it arrives. */
    private suspend fun countingEdits(navigation: NavigationSnapshot): NavigationSnapshot {
        if (dao.editCount() == 0) return navigation
        val deltas = UnreadDeltas()
        dao.readDeltas().forEach { deltas.add(it.delta, it.feed, parseLabelIds(it.labelIds).orEmpty()) }
        return navigation.adjusting(deltas.feeds, deltas.labels, dao.starredDelta())
    }

    // First download

    suspend fun startRebuild(page: ChangePage) {
        if (page.serverTimeMs <= 0) throw PaperError.InvalidResponse()
        database.withTransaction {
            dao.deleteAllEntries()
            dao.deleteSettings(listOf(ORDER_ALL, ORDER_STARRED))
            mergeReading(page)
            set(LABELS, page.labels)
            set(CHECKPOINT, Checkpoint(SyncCursor(page.serverTimeMs), rebuild = Rebuild.Unread))
            markNavigationDirty()
        }
    }

    /** Stores one page of the first download and moves the checkpoint past it. */
    suspend fun rebuild(page: EntryPage, checkpoint: Checkpoint, reversed: Boolean) {
        val stage = checkpoint.rebuild ?: throw PaperError.InvalidResponse()
        val continuation = if (reversed) page.previousContinuation.orEmpty() else page.continuation
        if (continuation.isNotEmpty() && continuation == checkpoint.continuation) throw PaperError.InvalidResponse()
        val limit = window.limit(stage)
        val items = page.items.filter {
            when (stage) {
                Rebuild.Unread -> !it.read
                Rebuild.Starred -> it.starred
                Rebuild.RecentRead -> it.read
            }
        }.take(maxOf(0, limit - checkpoint.count))
        val count = checkpoint.count + items.size
        val pages = checkpoint.pages + 1
        val pageLimit = if (stage == Rebuild.RecentRead && reversed) REVERSE_PAGES else (limit + PAGE - 1) / PAGE
        val finished = continuation.isEmpty() || count >= limit || pages >= pageLimit
        val next = if (finished) {
            Checkpoint(cursor = checkpoint.cursor, etag = checkpoint.etag, rebuild = Rebuild.entries.getOrNull(stage.ordinal + 1))
        } else {
            checkpoint.copy(continuation = continuation, count = count, pages = pages, reverse = reversed)
        }
        database.withTransaction {
            if (stage != Rebuild.RecentRead) {
                set(if (stage == Rebuild.Unread) ORDER_ALL else ORDER_STARRED, page.order ?: NEWEST)
            }
            items.forEach { saveSummary(it, visible = stage != Rebuild.Starred) }
            set(CHECKPOINT, next)
        }
    }

    // Incremental changes

    suspend fun apply(page: ChangePage, etag: String?, checkpoint: Checkpoint) {
        val cursor = page.next(checkpoint.cursor)
        database.withTransaction {
            mergeReading(page)
            var recentReadDirty = checkpoint.recentReadDirty
            page.deletedEntryIds.chunked(BATCH).forEach { dao.deleteEntries(it) }
            resolveMissingEdits(page.deletedEntryIds)
            val known = page.entries.map { it.id }.chunked(BATCH).flatMap { dao.knownIds(it) }.toSet()
            for (change in page.entries) {
                if (change.id !in known) {
                    if (change.read && !change.starred) {
                        // Changes carry no publication date, so the recent list has to be fetched again.
                        recentReadDirty = true
                        continue
                    }
                    dao.insertEntry(
                        EntryRow(
                            id = change.id, feed = change.feedId, link = change.linkNumber,
                            read = change.read, starred = change.starred,
                            revision = change.stateRevision, modified = change.modifiedAtMs,
                            labelIds = formatLabelIds(change.labelIds),
                        ),
                    )
                } else {
                    dao.updateChange(
                        change.id, change.feedId, change.linkNumber, change.read, change.starred,
                        change.stateRevision, change.modifiedAtMs, formatLabelIds(change.labelIds),
                    )
                }
            }
            set(LABELS, page.labels)
            pruneWindow()
            set(CHECKPOINT, Checkpoint(cursor, etag = if (page.hasMore) null else etag, recentReadDirty = recentReadDirty))
            markNavigationDirty()
        }
    }

    suspend fun refreshRecentRead(items: List<Entry>) = database.withTransaction {
        val checkpoint = checkpoint() ?: return@withTransaction
        for (entry in items) {
            saveSummary(entry, visible = true)
            dao.updateState(entry.id, entry.read, entry.starred, entry.stateRevision, entry.modifiedAtMs, ifOlder = true)
        }
        pruneWindow()
        set(CHECKPOINT, checkpoint.copy(recentReadDirty = false))
    }

    suspend fun boundWindow() = database.withTransaction { pruneWindow() }

    private suspend fun pruneWindow() {
        dao.pruneSummaries(read = true, keep = window.recentRead)
        dao.pruneSummaries(read = false, keep = window.unread)
        dao.pruneStubs(starred = true, keep = window.starred)
        dao.pruneStubs(starred = false, keep = window.unread)
        dao.pruneReadStubs()
    }

    // Lists

    suspend fun entries(
        stream: Stream,
        readFilter: ReadFilter,
        limit: Int,
        after: ListCursor? = null,
    ): List<Entry> = database.withTransaction {
        val where = mutableListOf("summary IS NOT NULL")
        val arguments = mutableListOf<Any>()
        if (readFilter != ReadFilter.Starred && readFilter != ReadFilter.Offline) where += "visible = 1"
        fun inFeeds(ids: Collection<String>) {
            // Navigation can change independently of entry state. The unary plus keeps
            // SQLite scanning in sort order instead of sorting every feed's rows.
            where += "+feed IN (${ids.joinToString(",") { "?" }})"
            arguments.addAll(ids)
        }
        var order = NEWEST
        when (stream) {
            Stream.All -> {
                val feeds = navigation()?.feeds.orEmpty().map { it.id }
                if (feeds.size <= MAX_FEEDS) inFeeds(feeds)
                order = setting(ORDER_ALL) ?: NEWEST
            }
            Stream.Starred -> {
                where += "local_starred = 1"
                order = setting(ORDER_STARRED) ?: NEWEST
            }
            is Stream.Feed -> {
                where += "feed = ?"
                arguments += stream.id
            }
            is Stream.Category -> {
                inFeeds(navigation()?.folders?.firstOrNull { it.id == stream.id }?.feeds.orEmpty()
                    .map { it.id }.take(MAX_FEEDS))
            }
            is Stream.Label -> {
                where += "instr(label_ids, ?) > 0"
                arguments += ",${stream.id},"
            }
            is Stream.View -> return@withTransaction emptyList()
        }
        when (readFilter) {
            ReadFilter.Unread -> where += "local_read = 0"
            ReadFilter.Starred -> where += "local_starred = 1"
            ReadFilter.Read -> where += "local_read = 1"
            ReadFilter.Offline -> where += "body_bytes > 0"
            ReadFilter.All -> Unit
        }
        val direction = if (order == OLDEST) "ASC" else "DESC"
        if (after != null) {
            val sign = if (order == OLDEST) ">" else "<"
            // A read edit can remove the boundary row without changing its sort key.
            where += "(stamp $sign ? OR (stamp = ? AND (link $sign ? OR (link = ? AND id $sign ?))))"
            arguments.addAll(listOf(after.stamp, after.stamp, after.link, after.link, after.id))
        }
        arguments += limit
        val rows = dao.list(
            SimpleSQLiteQuery(
                "SELECT * FROM local_entries WHERE ${where.joinToString(" AND ")} " +
                    "ORDER BY stamp $direction, link $direction, id $direction LIMIT ?",
                arguments.toTypedArray(),
            ),
        )
        val catalog = labels()
        rows.mapNotNull { decode(it, catalog) }
    }

    /** Stars on this device by feed and label, including changes the server hasn't seen. */
    suspend fun starCounts(): Map<Stream, Int> = buildMap {
        dao.stars().forEach { SidebarCounts.count(this, it.feed, parseLabelIds(it.labelIds).orEmpty()) }
    }

    /** Feed names for a set of articles, as far as this device knows them. */
    suspend fun feedTitles(entryIds: Collection<String>): Map<String, String> {
        val names = navigation()?.feeds.orEmpty().associate { it.id to it.title }
        return entryIds.chunked(BATCH).flatMap { dao.feedsOf(it) }
            .mapNotNull { row -> names[row.feed]?.let { row.id to it } }.toMap()
    }

    /** Applies queued and synced state to entries that came from the server. */
    suspend fun projected(entries: List<Entry>): List<Entry> {
        val flags = entries.map { it.id }.chunked(BATCH).flatMap { dao.flags(it) }.associateBy { it.id }
        return entries.map { entry ->
            val local = flags[entry.id] ?: return@map entry
            if (local.read == entry.read && local.starred == entry.starred) entry
            else entry.copy(read = local.read, starred = local.starred)
        }
    }

    private fun decode(row: LocalEntryRow, catalog: List<PaperLabel>): Entry? {
        val summary = row.entry.summary ?: return null
        val entry = runCatching { PaperJson.decodeFromString(Entry.serializer(), summary) }.getOrNull() ?: return null
        return entry.copy(
            read = row.localRead,
            starred = row.localStarred,
            linkNumber = row.entry.link,
            labels = resolveLabels(row.entry.labelIds, entry.labels, catalog),
        )
    }

    private fun resolveLabels(ids: String?, saved: List<ArticleLabel>?, catalog: List<PaperLabel>): List<ArticleLabel>? {
        val wanted = parseLabelIds(ids) ?: return saved
        val current = catalog.filter { it.id in wanted }.map { ArticleLabel(it.title, it.id) }
        // The catalog can lag behind a label this device just created.
        return current + saved.orEmpty().filter { it.id in wanted && current.none { label -> label.id == it.id } }
    }

    // Article bodies

    suspend fun article(id: String): Article? = database.withTransaction {
        val row = dao.localEntries(listOf(id)).firstOrNull() ?: return@withTransaction null
        if (row.entry.bodyBytes <= 0) return@withTransaction null
        val body = ByteArrayOutputStream(row.entry.bodyBytes.toInt())
        while (true) {
            val part = dao.bodyPart(id, body.size() + 1, BODY_PART) ?: break
            body.write(part)
            if (part.size < BODY_PART) break
        }
        val article = runCatching {
            PaperJson.decodeFromString(Article.serializer(), gunzip(body.toByteArray()).decodeToString())
        }.getOrNull() ?: return@withTransaction null
        // Label edits update the summary, not the saved body.
        val labels = decode(row, labels())?.labels ?: article.labels
        article.copy(summary = article.summary.copy(read = row.localRead, starred = row.localStarred)).withLabels(labels)
    }

    suspend fun updateLabels(labels: List<ArticleLabel>, entryId: String): Boolean = database.withTransaction {
        val row = dao.entry(entryId) ?: return@withTransaction false
        val summary = row.summary?.let { PaperJson.decodeFromString(Entry.serializer(), it).copy(labels = labels) }
        dao.updateLabels(
            entryId, formatLabelIds(labels.mapNotNull { it.id }),
            summary?.let { PaperJson.encodeToString(Entry.serializer(), it) },
        ) > 0
    }

    /** Keeps an article the reader opened if it would have been downloaded anyway. */
    suspend fun cacheOpened(article: Article): Boolean {
        if (!article.fullText && !isDownloadCandidate(article.id)) return false
        return saveArticles(listOf(article))
    }

    /** False when an article didn't fit under the cap or the byte limit. */
    suspend fun saveArticles(articles: List<Article>): Boolean {
        if (articles.isEmpty()) return true
        val packed = articles.associate { it.id to gzip(PaperJson.encodeToString(Article.serializer(), it).toByteArray()) }
        return database.withTransaction {
            val rows = dao.localEntries(articles.map { it.id }).associateBy { it.entry.id }
            var pinned = dao.pinnedUsage()
            var skipped = false
            for (article in articles) {
                val row = rows[article.id]
                if (row == null) {
                    skipped = true
                    continue
                }
                val hadBody = row.entry.bodyBytes > 0
                // A background feed download may finish after a manual extraction.
                if (hadBody && row.entry.fullBody && !article.fullText) continue
                val body = packed.getValue(article.id)
                val replacesStar = row.localStarred && hadBody
                val otherStars = pinned.articles - if (replacesStar) 1 else 0
                val added = body.size - if (replacesStar) row.entry.bodyBytes else 0
                if (otherStars >= articleCap || pinned.bytes + added > byteLimit) {
                    skipped = true
                    continue
                }
                dao.putBody(BodyRow(article.id, body))
                dao.markBody(article.id, body.size.toLong(), article.fullText)
                if (row.localStarred) pinned = UsageRow(otherStars + 1, pinned.bytes + added)
            }
            trim()
            !skipped && dao.localEntries(articles.map { it.id }).all { it.entry.bodyBytes > 0 }
        }
    }

    suspend fun prune() = database.withTransaction { trim() }

    private suspend fun trim() {
        removeBodies(dao.expiredBodies())
        var usage = dao.usage()
        if (usage.articles <= articleCap && usage.bytes <= byteLimit) return
        val evicted = mutableListOf<String>()
        for (body in dao.removableBodies()) {
            if (usage.articles <= articleCap && usage.bytes <= byteLimit) break
            evicted += body.id
            usage = UsageRow(usage.articles - 1, usage.bytes - body.bytes)
        }
        removeBodies(evicted)
    }

    private suspend fun removeBodies(ids: List<String>) = ids.chunked(BATCH).forEach {
        dao.deleteBodies(it)
        dao.unmarkBodies(it)
    }

    suspend fun usage(): OfflineUsage = dao.usage().let { OfflineUsage(it.articles, it.bytes) }

    /** Stars first, then the newest unread articles, up to the article cap. */
    suspend fun downloadCandidates(limit: Int): List<String> = database.withTransaction {
        val room = maxOf(0, articleCap - dao.pinnedUsage().articles)
        val stars = dao.starsWithoutBody(room).map { it.id }
        val unread = dao.newestUnread(room - stars.size).filter { it.bytes == 0L }.map { it.id }
        (stars + unread).take(limit)
    }

    private suspend fun isDownloadCandidate(id: String): Boolean = database.withTransaction {
        val row = dao.localEntries(listOf(id)).firstOrNull() ?: return@withTransaction false
        if (row.localStarred && row.entry.bodyBytes > 0) return@withTransaction true
        val room = maxOf(0, articleCap - dao.pinnedUsage().articles)
        val stars = dao.starsWithoutBody(room).map { it.id }
        id in stars || dao.newestUnread(room - stars.size).any { it.id == id }
    }

    suspend fun missingSummaries(limit: Int): List<String> = database.withTransaction {
        val stars = dao.missingSummaries(true, minOf(limit, maxOf(0, window.starred - dao.knownStars())))
        stars + dao.missingSummaries(false, limit - stars.size)
    }

    suspend fun hydrate(articles: List<Article>, requested: List<String>) = database.withTransaction {
        val found = articles.map { it.id }.toSet()
        dao.deleteMissing(requested.filter { it !in found })
        val feeds = navigation()?.feeds.orEmpty().map { it.id }.toSet()
        for (article in articles) {
            val summary = article.summary
            dao.updateSummary(
                summary.id, summary.timestamp, summary.feedId in feeds,
                PaperJson.encodeToString(Entry.serializer(), summary), null,
            )
        }
    }

    private suspend fun saveSummary(entry: Entry, visible: Boolean) {
        val summary = PaperJson.encodeToString(Entry.serializer(), entry)
        val labelIds = entry.labels?.let { labels -> formatLabelIds(labels.mapNotNull { it.id }) }
        val inserted = dao.insertEntry(
            EntryRow(
                id = entry.id, feed = entry.feedId, stamp = entry.timestamp, link = entry.linkNumber ?: 0,
                visible = visible, read = entry.read, starred = entry.starred, revision = entry.stateRevision,
                modified = entry.modifiedAtMs, labelIds = labelIds, summary = summary,
            ),
        )
        if (inserted == -1L) dao.updateSummary(entry.id, entry.timestamp, visible, summary, labelIds)
    }

    // Queued read and star changes

    suspend fun enqueue(entry: Entry, operation: ArticleOperation) = database.withTransaction {
        if (dao.entry(entry.id) == null) saveSummary(entry, visible = false)
        val base = dao.entry(entry.id) ?: throw PaperError.InvalidResponse()
        dao.insertEdit(
            EditRow(
                entry = entry.id, readChange = operation.isReadChange, desired = operation.value,
                baseRead = base.read, baseStarred = base.starred, headline = entry.headline,
            ),
        )
        Unit
    }

    suspend fun edits(): List<EditRow> = dao.edits()

    /** The next change to send. [expedite] skips the backoff, but never resends a rejected change. */
    suspend fun nextEdit(excluding: Set<String>, expedite: Boolean): EditRow? = dao.queueHeads().firstOrNull { edit ->
        edit.entry !in excluding && edit.rejection == null &&
            (expedite || RetryPolicy.due(edit).let { it == null || it <= now() })
    }

    /** When the queue is worth trying again, or null when nothing can move. */
    suspend fun nextAttempt(): Long? =
        dao.queueHeads().filter { it.rejection == null }.minOfOrNull { RetryPolicy.due(it) ?: now() }

    suspend fun recordFailure(edit: EditRow, error: Throwable) = dao.updateEdit(RetryPolicy.failing(edit, error, now()))

    suspend fun retryFailedEdits() = database.withTransaction {
        dao.queueHeads().filter { it.attempts > 0 }.forEach {
            dao.updateEdit(it.copy(firstFailure = null, lastFailure = null, attempts = 0, rejection = null))
        }
    }

    suspend fun resolve(edit: EditRow, result: MutationResult) = database.withTransaction {
        val before = dao.entry(edit.entry)
        when (result) {
            is MutationResult.Saved -> {
                updateState(edit.entry, result.state)
                dao.deleteEdit(edit.sequence)
                // The next change to this field now starts from what the server just saved.
                dao.nextEdit(edit.entry, edit.readChange)?.let { next ->
                    dao.updateEdit(
                        if (edit.readChange) next.copy(baseRead = result.state.read)
                        else next.copy(baseStarred = result.state.starred),
                    )
                }
                if (before != null) adjustSavedNavigation(before, result.state.read, result.state.starred)
            }
            is MutationResult.Conflict -> {
                updateState(edit.entry, result.state)
                dao.deleteFieldEdits(edit.entry, edit.readChange)
                val subject = edit.headline?.let { "\"$it\"" } ?: "an article"
                val field = if (edit.readChange) "read status" else "star"
                addNotice("Paper kept the server's $field for $subject after it changed on another device.")
                if (before != null) adjustSavedNavigation(before, result.state.read, result.state.starred)
            }
            MutationResult.Missing -> {
                dao.deleteEntries(listOf(edit.entry))
                resolveMissingEdits(listOf(edit.entry))
                if (before != null) adjustSavedNavigation(before, read = true, starred = false)
            }
        }
        markNavigationDirty()
    }

    /** Keeps cached sidebar counts current between edit replay and the next navigation fetch. */
    private suspend fun adjustSavedNavigation(before: EntryRow, read: Boolean, starred: Boolean) {
        val readDelta = (if (before.read) 1 else 0) - (if (read) 1 else 0)
        val starredDelta = (if (starred) 1 else 0) - (if (before.starred) 1 else 0)
        if (readDelta == 0 && starredDelta == 0) return
        val deltas = UnreadDeltas()
        if (readDelta != 0) deltas.add(readDelta, before.feed, parseLabelIds(before.labelIds).orEmpty())
        navigation()?.adjusting(deltas.feeds, deltas.labels, starredDelta)?.let {
            set(NAVIGATION, it)
            dao.deleteSettings(listOf(NAVIGATION_ETAG))
        }
    }

    /** Mirrors a bulk change the server already made. The next sync brings its revisions. */
    suspend fun mirrorRead(ids: Collection<String>, read: Boolean, wholeStream: Stream? = null) = database.withTransaction {
        val navigation = navigation()
        if (navigation != null) {
            val updated = if (wholeStream != null && read) {
                navigation.clearingUnread(wholeStream)
            } else {
                val deltas = UnreadDeltas()
                val delta = if (read) -1 else 1
                ids.chunked(BATCH).flatMap { dao.localEntries(it) }
                    .filter { it.entry.read != read }
                    .forEach { deltas.add(delta, it.entry.feed, parseLabelIds(it.entry.labelIds).orEmpty()) }
                navigation.adjusting(deltas.feeds, deltas.labels)
            }
            if (updated != navigation) {
                set(NAVIGATION, updated)
                dao.deleteSettings(listOf(NAVIGATION_ETAG))
            }
        }
        ids.chunked(BATCH).forEach { dao.setRead(it, read) }
        markNavigationDirty()
    }

    private suspend fun updateState(id: String, state: OfflineState) =
        dao.updateState(id, state.read, state.starred, state.stateRevision, state.modifiedAtMs, ifOlder = false)

    private suspend fun resolveMissingEdits(ids: List<String>) {
        if (ids.chunked(BATCH).sumOf { dao.deleteEditsFor(it) } > 0) {
            addNotice("An article with pending changes was removed from the server.")
        }
    }

    // Reading positions

    private suspend fun readingPositions(): ReadingPositions = setting(READING) ?: ReadingPositions()

    private suspend fun mergeReading(page: ChangePage) {
        val updates = page.readingProgress?.takeIf { it.isNotEmpty() } ?: return
        set(READING, readingPositions().merging(updates))
    }

    suspend fun openPosition(entry: Entry, article: Entry): Double = database.withTransaction {
        val before = readingPositions()
        val positions = before.opening(entry, article)
        val base = positions.base(entry.id)
        if (base == null) readingBases.remove(entry.id) else readingBases[entry.id] = base
        if (positions != before) set(READING, positions)
        positions.position(entry) ?: article.readingPosition ?: 0.0
    }

    suspend fun positions(entries: List<Entry>): Map<String, Double> {
        val positions = readingPositions()
        return entries.mapNotNull { entry -> positions.position(entry)?.let { entry.id to it } }.toMap()
    }

    suspend fun pendingPositions(): Int = readingPositions().pending.size

    suspend fun savePosition(position: Double, id: String) = database.withTransaction {
        set(READING, readingPositions().saving(position, id, readingBases[id]))
    }

    suspend fun replayPositions(api: OfflineTransport) {
        while (true) {
            val sent = readingPositions().pending.take(ReadingPositions.LIMIT)
            if (sent.isEmpty()) return
            val receipts = api.saveReading(sent)
            val progressed = database.withTransaction {
                val before = readingPositions()
                val after = sent.zip(receipts).fold(before) { positions, (edit, receipt) ->
                    if (receipt.status == ReadingReceipt.Status.saved && receipt.updatedAt != null &&
                        readingBases[edit.id] == edit.base
                    ) {
                        readingBases[edit.id] = receipt.updatedAt
                    }
                    positions.reconciling(receipt, edit)
                }
                set(READING, after)
                after.pending != before.pending
            }
            if (!progressed) return
        }
    }

    /** Removes downloads and cached lists. Changes that haven't reached the server survive. */
    suspend fun clear() {
        navigationRequest = null
        database.withTransaction {
            dao.deleteAllEntries()
            highlights.clearCache()
            val positions = readingPositions().clearingCache()
            dao.deleteSettingsExcept(listOf(NOTICES))
            readingBases.clear()
            if (positions.pending.isNotEmpty()) set(READING, positions)
        }
    }

    fun close() = database.close()

    private suspend inline fun <reified T> setting(name: String): T? {
        val value = dao.setting(name) ?: return null
        // A field an older version wrote differently counts as missing, and sync fetches it again.
        return try {
            PaperJson.decodeFromString(serializer<T>(), gunzip(value).decodeToString())
        } catch (_: SerializationException) {
            null
        }
    }

    private suspend inline fun <reified T> set(name: String, value: T) =
        dao.putSetting(SettingRow(name, gzip(PaperJson.encodeToString(serializer<T>(), value).toByteArray())))

    companion object {
        const val DEFAULT_CAP = 500
        val CAPS = listOf(100, 500, 1_000)
        const val BYTE_LIMIT = 200L * 1024 * 1024
        const val NEWEST = "newest"
        const val OLDEST = "oldest"
        const val PAGE = 250

        /** On an oldest-first server, read entries come from a bounded scan of mixed pages. */
        const val REVERSE_PAGES = 4

        private const val BATCH = 250

        /** Android 10 allows 999 bound values in one statement. */
        private const val MAX_FEEDS = 900
        private const val BODY_PART = 512 * 1024
        private const val CHECKPOINT = "checkpoint"
        private const val LABELS = "labels"
        private const val NAVIGATION = "navigation"
        private const val NAVIGATION_ETAG = "navigation-etag"
        private const val NAVIGATION_DIRTY = "navigation-dirty"
        private const val NOTICES = "notices"
        private const val LEARNING = "full-text-learning"
        private const val RECENT = "recent-reading"
        private const val READING = "reading"
        private const val ORDER_ALL = "order-all"
        private const val ORDER_STARRED = "order-starred"

        fun formatLabelIds(ids: List<Int>): String = if (ids.isEmpty()) "" else ids.joinToString(",", ",", ",")

        fun parseLabelIds(value: String?): Set<Int>? =
            value?.split(',')?.mapNotNull { it.toIntOrNull() }?.toSet()

        internal fun gzip(bytes: ByteArray): ByteArray = ByteArrayOutputStream(bytes.size / 3 + 64).also { output ->
            GZIPOutputStream(output).use { it.write(bytes) }
        }.toByteArray()

        internal fun gunzip(bytes: ByteArray): ByteArray = GZIPInputStream(ByteArrayInputStream(bytes)).use { it.readBytes() }
    }
}

/** Exponential backoff to two minutes. A rejected change waits for the owner instead. */
object RetryPolicy {
    fun failing(edit: EditRow, error: Throwable, now: Long) = edit.copy(
        firstFailure = edit.firstFailure ?: now,
        lastFailure = now,
        attempts = edit.attempts + 1,
        rejection = error.message.takeIf { (error as? PaperError)?.isRejection == true },
    )

    fun due(edit: EditRow): Long? = edit.lastFailure?.let { it + minOf(120_000L, 1_000L shl minOf(edit.attempts, 7)) }

    fun isStuck(edit: EditRow, now: Long): Boolean =
        edit.attempts >= 8 || (edit.firstFailure != null && now - edit.firstFailure >= 300_000)
}
