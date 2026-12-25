package io.github.cliophate.paper.data

import io.github.cliophate.paper.data.api.PaperApi
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.ServerStatus
import io.github.cliophate.paper.data.local.AppPreferences
import io.github.cliophate.paper.data.local.OfflineStore
import io.github.cliophate.paper.data.sync.HighlightStore
import io.github.cliophate.paper.data.sync.OfflineLibrary
import io.github.cliophate.paper.data.sync.ReadingSettings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.job
import kotlinx.coroutines.launch

/** Everything that lives exactly as long as one connection to one server. */
class PaperSession(
    val api: PaperApi,
    store: OfflineStore,
    val preferences: AppPreferences,
    network: Flow<Boolean>,
    dispatcher: CoroutineDispatcher = Dispatchers.Default,
    private val onExpired: (PaperSession) -> Unit,
) {
    // A full disk or a damaged database is a message, not a crash.
    private val failures = CoroutineExceptionHandler { _, error -> library.report(error) }
    val scope: CoroutineScope = CoroutineScope(SupervisorJob() + dispatcher + failures)
    val library: OfflineLibrary = OfflineLibrary(store, api, scope, network, { onExpired(this) })
    val readingSettings = ReadingSettings(api, preferences)
    val highlights = HighlightStore(
        store.highlights, api, scope, library.status.map { it.networkAvailable }, { onExpired(this) },
    )

    private val statusState = MutableStateFlow<ServerStatus?>(null)

    /** Configured integrations. Null while unknown, so their actions stay hidden. */
    val serverStatus: StateFlow<ServerStatus?> = statusState.asStateFlow()

    val tokenless: Boolean get() = api.token == null

    suspend fun open() {
        library.store.articleCap = preferences.settings.first().articleCap
        readingSettings.restore()
        library.open()
        highlights.open()
    }

    fun start() {
        library.start()
        highlights.start()
    }

    fun updateStatus(status: ServerStatus) {
        statusState.value = status
    }

    /** Coming to the foreground refreshes everything another device may have changed. */
    suspend fun refresh() {
        launchSafely { readingSettings.sync(refresh = true) }
        highlights.wake()
        library.refreshAll()
    }

    /** Runs work that must outlive the screen that asked for it. Expiry always ends the session. */
    fun launchSafely(onError: (Exception) -> Unit = {}, block: suspend () -> Unit) = scope.launch {
        try {
            block()
        } catch (_: PaperError.ExpiredSignIn) {
            onExpired(this@PaperSession)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            if (error is PaperError.Unreachable) library.unreachable()
            onError(error)
        }
    }

    /** Waits for running work first. Anything still using the database after this would crash. */
    suspend fun close() {
        library.stop()
        scope.coroutineContext.job.cancelAndJoin()
        library.store.close()
    }
}
