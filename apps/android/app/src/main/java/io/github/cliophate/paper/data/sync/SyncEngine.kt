package io.github.cliophate.paper.data.sync

import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.ArticleOperation
import io.github.cliophate.paper.data.api.ChangeResult
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.EntryPage
import io.github.cliophate.paper.data.api.MutationResult
import io.github.cliophate.paper.data.api.OfflineTransport
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.local.EditRow
import io.github.cliophate.paper.data.local.OfflineStore
import io.github.cliophate.paper.data.local.Rebuild
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope

/**
 * One pass over the offline library: pull the server's changes, send queued edits, then
 * download bodies. Each step saves its progress, so an interrupted pass picks up where it stopped.
 */
class SyncEngine(private val store: OfflineStore, private val api: OfflineTransport) {
    /**
     * With [downloads] off, only queued edits go out. Clearing the cache does that,
     * so the articles don't come straight back.
     */
    suspend fun sync(expedite: Boolean, downloads: Boolean = true, onProgress: suspend () -> Unit = {}) {
        store.prepare()
        if (!downloads) {
            replay(expedite)
            if (store.navigationNeedsRefresh()) {
                store.refreshNavigation(api)
                onProgress()
            }
            return
        }
        val before = store.checkpoint()
        val firstDownload = before == null || before.rebuild != null
        pull()
        if (store.supported != true) return
        if (firstDownload) onProgress()

        replay(expedite)
        if (store.navigationNeedsRefresh()) {
            store.refreshNavigation(api)
            onProgress()
        }
        if (store.checkpoint()?.recentReadDirty == true) refreshRecentRead()
        download(onProgress)
    }

    private suspend fun pull() {
        if (store.checkpoint() == null || store.supported != true) {
            when (val result = api.changes(null, null)) {
                ChangeResult.Unsupported -> {
                    store.supported = false
                    return
                }
                ChangeResult.NotModified -> throw PaperError.InvalidResponse()
                is ChangeResult.Page -> {
                    store.supported = true
                    if (store.checkpoint() == null) store.startRebuild(result.page)
                }
            }
        }

        var sawReset = false
        while (true) {
            val current = store.checkpoint() ?: return
            val stage = current.rebuild
            if (stage != null) {
                val (page, reversed) = windowPage(stage, current.continuation, current.count, current.reverse)
                store.rebuild(page, current, reversed)
                continue
            }
            when (val result = api.changes(current.cursor, current.etag)) {
                ChangeResult.Unsupported -> {
                    store.supported = false
                    return
                }
                ChangeResult.NotModified -> return
                is ChangeResult.Page -> if (result.page.reset) {
                    // The server no longer remembers this cursor's deletions.
                    if (sawReset) throw PaperError.InvalidResponse()
                    sawReset = true
                    store.startRebuild(result.page)
                } else {
                    store.apply(result.page, result.etag, current)
                    if (!result.page.hasMore) return
                }
            }
        }
    }

    private suspend fun windowPage(
        stage: Rebuild, continuation: String, count: Int, reverse: Boolean,
    ): Pair<EntryPage, Boolean> {
        val limit = (store.window.limit(stage) - count).coerceIn(1, OfflineStore.PAGE)
        suspend fun fetch(reverse: Boolean) = api.entries(
            stream = if (stage == Rebuild.Starred) Stream.Starred else Stream.All,
            // The server can't page backward through a search.
            search = if (stage == Rebuild.RecentRead && !reverse) "is:read" else "",
            continuation = continuation,
            limit = limit,
            unread = stage == Rebuild.Unread,
            reverse = reverse,
        )
        val page = fetch(reverse)
        // The window holds the newest articles, whichever order the owner reads in.
        return if (!reverse && continuation.isEmpty() && page.order == OfflineStore.OLDEST) fetch(true) to true
        else page to reverse
    }

    private suspend fun refreshRecentRead() {
        val limit = store.window.recentRead
        val items = mutableListOf<Entry>()
        var continuation = ""
        var reverse = false
        var pages = 0
        do {
            val (page, reversed) = windowPage(Rebuild.RecentRead, continuation, items.size, reverse)
            reverse = reversed
            items += page.items.filter { it.read }.take(limit - items.size)
            val next = if (reverse) page.previousContinuation.orEmpty() else page.continuation
            if (next.isNotEmpty() && next == continuation) throw PaperError.InvalidResponse()
            continuation = next
            pages += 1
            val maximum = if (reverse) OfflineStore.REVERSE_PAGES else (limit + OfflineStore.PAGE - 1) / OfflineStore.PAGE
        } while (continuation.isNotEmpty() && items.size < limit && pages < maximum)
        store.refreshRecentRead(items)
    }

    private suspend fun replay(expedite: Boolean) {
        val attempted = mutableSetOf<String>()
        while (true) {
            val edit = store.nextEdit(attempted, expedite) ?: return
            try {
                store.resolve(edit, send(edit))
            } catch (error: CancellationException) {
                throw error
            } catch (error: PaperError.ExpiredSignIn) {
                throw error
            } catch (error: PaperError) {
                store.recordFailure(edit, error)
                attempted += edit.entry
                if (error is PaperError.Unreachable) throw error
            }
        }
    }

    /**
     * FreshRSS and Miniflux ignore expectedRevisions, so Paper checks their live state first.
     * Standalone still checks the exact revision inside its write transaction.
     */
    private suspend fun send(edit: EditRow): MutationResult {
        val operation = edit.operation
        val base = if (edit.readChange) edit.baseRead else edit.baseStarred
        var current = api.offlineState(edit.entry) ?: return MutationResult.Missing
        repeat(MAX_ATTEMPTS) {
            if (current.matches(operation)) return MutationResult.Saved(current)
            if (current.value(operation) != base) return MutationResult.Conflict(current)
            when (val result = api.update(edit.entry, operation, current)) {
                // Something else about the article changed. Compare the edited field again.
                is MutationResult.Conflict -> current = result.state
                else -> return result
            }
        }
        if (current.matches(operation)) return MutationResult.Saved(current)
        if (current.value(operation) != base) return MutationResult.Conflict(current)
        throw PaperError.Server(503, "This article is still changing. Paper will try again.")
    }

    private suspend fun download(onProgress: suspend () -> Unit) {
        var remaining = store.window.articleRequests
        for (group in store.missingSummaries(remaining).chunked(PARALLEL)) {
            remaining -= group.size
            val articles = fetch(group)
            store.hydrate(articles, group)
            store.saveArticles(articles.filter { !it.summary.read || it.summary.starred })
            onProgress()
        }
        store.boundWindow()
        store.prune()
        for (group in store.downloadCandidates(remaining).chunked(PARALLEL)) {
            val saved = store.saveArticles(fetch(group))
            onProgress()
            if (!saved && store.usage().bytes > 0) break
        }
    }

    private suspend fun fetch(ids: List<String>): List<Article> = coroutineScope {
        ids.map { id ->
            async {
                try {
                    api.article(id)
                } catch (error: PaperError.Server) {
                    if (error.status == 404 || error.status == 410) null else throw error
                }
            }
        }.awaitAll().filterNotNull()
    }

    private companion object {
        const val MAX_ATTEMPTS = 3
        const val PARALLEL = 3
    }
}

val EditRow.operation: ArticleOperation
    get() = when {
        readChange && desired -> ArticleOperation.read
        readChange -> ArticleOperation.unread
        desired -> ArticleOperation.star
        else -> ArticleOperation.unstar
    }
