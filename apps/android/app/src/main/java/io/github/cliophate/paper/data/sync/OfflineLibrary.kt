package io.github.cliophate.paper.data.sync

import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.ArticleLabel
import io.github.cliophate.paper.data.api.ArticleOperation
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.NavigationSnapshot
import io.github.cliophate.paper.data.api.OfflineTransport
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.userMessage
import io.github.cliophate.paper.data.local.OfflineStore
import io.github.cliophate.paper.data.local.OfflineUsage
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

data class LibraryStatus(
    val networkAvailable: Boolean = true,
    val reachable: Boolean = true,
    /** Null until the server has answered. False keeps Paper in online-only mode. */
    val supported: Boolean? = null,
    val hasLocalLists: Boolean = false,
    val navigation: NavigationSnapshot? = null,
    val usage: OfflineUsage = OfflineUsage(),
    val pendingCount: Int = 0,
    val notice: String? = null,
    val queueIssue: String? = null,
    val issue: String? = null,
    val syncing: Boolean = false,
    val lastSynced: Long? = null,
    /** Goes up whenever lists on screen should read the store again. */
    val version: Int = 0,
) {
    val online: Boolean get() = networkAvailable && reachable
}

/** Owns the offline store while a session is open, and decides when it talks to the server. */
class OfflineLibrary(
    val store: OfflineStore,
    private val api: OfflineTransport,
    private val scope: CoroutineScope,
    private val network: Flow<Boolean>,
    private val onExpired: () -> Unit,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private val engine = SyncEngine(store, api)
    private val state = MutableStateFlow(LibraryStatus())
    val status: StateFlow<LibraryStatus> = state.asStateFlow()

    private val gate = Mutex()
    private val requested = AtomicLong()
    private var started = 0L
    private var lastResult = false
    @Volatile private var running: Deferred<Boolean>? = null
    @Volatile private var expediteNext = false
    @Volatile private var paused = false
    @Volatile private var downloads = true

    private val edits = Channel<Boolean>(Channel.CONFLATED)
    private val positions = Channel<Unit>(Channel.CONFLATED)
    private var workers: Job? = null

    suspend fun open() {
        try {
            store.prepare()
            publish()
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            report(error)
        }
    }

    /** Watches the network and sends queued changes until the session closes. */
    fun start() {
        if (workers?.isActive == true) return
        workers = scope.launch {
            launch { network.collect(::networkChanged) }
            launch { sendEdits() }
            launch { sendPositions() }
        }
        if (state.value.pendingCount > 0) edits.trySend(false)
        positions.trySend(Unit)
    }

    fun stop() {
        workers?.cancel()
        workers = null
        running?.cancel()
    }

    private suspend fun networkChanged(available: Boolean) {
        val before = state.value
        state.update { it.copy(networkAvailable = available, reachable = if (available) true else it.reachable) }
        if (!available) {
            running?.cancel()
        } else if (!before.online) {
            runCatchingExpiry { refreshNavigation() }
            edits.trySend(true)
            positions.trySend(Unit)
        }
    }

    private suspend fun sendEdits() {
        var backoff = INITIAL_BACKOFF
        var timer: Job? = null
        for (expedite in edits) {
            timer?.cancel()
            if (!state.value.networkAvailable || paused || state.value.supported != true) continue
            if (expedite || state.value.pendingCount > 0) {
                val sent = refresh(expedite = expedite, resumeDownloads = false)
                backoff = if (sent) INITIAL_BACKOFF else minOf(MAX_BACKOFF, backoff * 2)
            }
            val due = store.nextAttempt() ?: continue
            timer = scope.launch {
                delay(maxOf(backoff, due - now()))
                edits.trySend(false)
            }
        }
    }

    private suspend fun sendPositions() {
        for (wake in positions) {
            while (state.value.networkAvailable) {
                val sent = runCatchingExpiry { store.replayPositions(api) }
                if (sent) break
                delay(POSITION_RETRY)
            }
        }
    }

    /**
     * Runs a sync pass and returns whether it finished. Callers that arrive during a pass
     * share the next one, so a burst of requests costs at most two.
     */
    suspend fun refresh(expedite: Boolean = false, resumeDownloads: Boolean = true): Boolean {
        if (!state.value.networkAvailable || paused) return false
        if (resumeDownloads) downloads = true
        if (expedite) expediteNext = true
        val ticket = requested.incrementAndGet()
        return gate.withLock {
            if (started >= ticket) return@withLock lastResult
            if (paused) return@withLock false
            started = requested.get()
            val urgent = expediteNext
            expediteNext = false
            // The pass belongs to the session. Leaving a screen must not cancel it.
            val pass = scope.async { pass(urgent) }
            running = pass
            lastResult = try {
                pass.await()
            } catch (error: CancellationException) {
                currentCoroutineContext().ensureActive()
                false
            } finally {
                running = null
            }
            lastResult
        }
    }

    private suspend fun pass(expedite: Boolean): Boolean {
        state.update { it.copy(syncing = true, issue = null) }
        var published = 0L
        try {
            engine.sync(expedite, downloads) {
                // Lists redraw on every publish, and downloads finish several times a second.
                if (now() - published >= PROGRESS_INTERVAL) {
                    published = now()
                    publish()
                }
            }
            state.update { it.copy(lastSynced = now()) }
            reached()
            return true
        } catch (_: PaperError.ExpiredSignIn) {
            onExpired()
        } catch (error: PaperError.Unreachable) {
            unreachable()
            if (!state.value.hasLocalLists) report(error)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            report(error)
        } finally {
            state.update { it.copy(syncing = false) }
            if (currentCoroutineContext()[Job]?.isActive == true) publish()
        }
        return false
    }

    suspend fun refreshNavigation(): NavigationSnapshot? {
        val navigation = store.refreshNavigation(api)
        publish()
        reached()
        return navigation
    }

    /** Counts first, so the sidebar settles before a long download starts. */
    suspend fun refreshAll(): Boolean {
        runCatchingExpiry { refreshNavigation() }
        return refresh(expedite = true)
    }

    suspend fun enqueue(entry: Entry, operation: ArticleOperation) {
        store.enqueue(entry, operation)
        publish()
        edits.trySend(false)
    }

    fun retryEdits() {
        scope.launch {
            store.retryFailedEdits()
            publish()
            edits.trySend(true)
        }
    }

    suspend fun savePosition(position: Double, id: String) {
        store.savePosition(position, id)
        state.update { it.copy(version = it.version + 1) }
        positions.trySend(Unit)
    }

    suspend fun recordOpened(article: Article) {
        if (state.value.supported == true && !paused && store.cacheOpened(article)) publish()
    }

    suspend fun updateLabels(labels: List<ArticleLabel>, entryId: String) {
        if (store.updateLabels(labels, entryId)) publish()
    }

    suspend fun setCap(cap: Int) {
        store.changeCap(cap)
        publish()
        if (downloads) scope.launch { refresh() }
    }

    /** Downloads stay off until the next refresh someone asks for. */
    suspend fun clear() {
        paused = true
        downloads = false
        try {
            running?.cancelAndJoin()
            store.clear()
            publish()
            state.update { it.copy(issue = null) }
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            report(error)
        } finally {
            paused = false
        }
    }

    suspend fun dismissNotice() {
        store.dismissNotice()
        publish()
    }

    fun reached() = state.update { if (it.reachable) it else it.copy(reachable = true) }
    fun unreachable() = state.update { if (it.reachable) it.copy(reachable = false) else it }
    fun expired() = onExpired()

    suspend fun publish() {
        val snapshot = store.snapshot()
        state.update {
            it.copy(
                supported = snapshot.supported, hasLocalLists = snapshot.hasLocalLists,
                navigation = snapshot.navigation, usage = snapshot.usage, pendingCount = snapshot.pendingCount,
                notice = snapshot.notice, queueIssue = snapshot.queueIssue, version = it.version + 1,
            )
        }
    }

    private suspend fun runCatchingExpiry(block: suspend () -> Unit): Boolean {
        try {
            block()
            return true
        } catch (_: PaperError.ExpiredSignIn) {
            onExpired()
        } catch (error: CancellationException) {
            throw error
        } catch (_: PaperError.Unreachable) {
            unreachable()
        } catch (error: Exception) {
            report(error)
        }
        return false
    }

    fun report(error: Throwable) = state.update { it.copy(issue = error.userMessage) }

    private companion object {
        const val INITIAL_BACKOFF = 2_000L
        const val MAX_BACKOFF = 120_000L
        const val POSITION_RETRY = 60_000L
        const val PROGRESS_INTERVAL = 350L
    }
}
