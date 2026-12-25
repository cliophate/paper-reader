package io.github.cliophate.paper.data.sync

import io.github.cliophate.paper.data.api.FullTextMode
import io.github.cliophate.paper.data.api.MARK_READ_AUTOMATIC
import io.github.cliophate.paper.data.api.MARK_READ_MANUAL
import io.github.cliophate.paper.data.api.PaperApi
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.ReaderColumn
import io.github.cliophate.paper.data.api.ReaderFont
import io.github.cliophate.paper.data.api.ReadingKey
import io.github.cliophate.paper.data.api.ReadingPreferenceConflict
import io.github.cliophate.paper.data.api.ReadingPreferenceWrite
import io.github.cliophate.paper.data.api.ReadingPreferences
import io.github.cliophate.paper.data.api.userMessage
import io.github.cliophate.paper.data.local.AppPreferences
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

data class ReadingSettingsState(
    val snapshot: ReadingPreferences = ReadingPreferences(),
    val pending: Map<ReadingKey, String> = emptyMap(),
    val loaded: Boolean = false,
    val attempted: Boolean = false,
    val cachedMarkRead: String = MARK_READ_AUTOMATIC,
    val issue: String? = null,
) {
    fun value(key: ReadingKey): String = pending[key]
        ?: if (key == ReadingKey.MarkRead && !loaded) cachedMarkRead else snapshot.value(key)

    val font: ReaderFont get() = ReaderFont.of(value(ReadingKey.Font)) ?: ReaderFont.Literata
    val lineHeight: Int get() = value(ReadingKey.LineHeight).replace(".", "").toIntOrNull() ?: 17
    val column: ReaderColumn get() = ReaderColumn.of(value(ReadingKey.ColumnWidth)) ?: ReaderColumn.Large
    val autoMarkRead: Boolean get() = value(ReadingKey.MarkRead) != MARK_READ_MANUAL

    /** Until the server answers, Paper doesn't know whether opening an article marks it read. */
    val markReadKnown: Boolean get() = loaded || attempted || ReadingKey.MarkRead in pending

    fun fullTextMode(feedId: String) = FullTextMode.of(value(ReadingKey.FullText(feedId))) ?: FullTextMode.Auto
    fun learnedFullText(feedId: String) = snapshot.values["learned:$feedId"]?.value == "on"
}

/** Font, spacing, width and auto-read, shared with the web reader through compare-and-set writes. */
class ReadingSettings(private val api: PaperApi, private val preferences: AppPreferences) {
    private val state = MutableStateFlow(ReadingSettingsState())
    val current: StateFlow<ReadingSettingsState> = state.asStateFlow()

    private val gate = Mutex()
    private val bases = mutableMapOf<ReadingKey, String>()
    private val writer = AppPreferences.newId()
    private var sequence = 0

    suspend fun restore() {
        val saved = preferences.cachedMarkRead(api.server.address) ?: return
        state.update { it.copy(cachedMarkRead = saved) }
    }

    suspend fun set(key: ReadingKey, value: String) {
        if (state.value.value(key) == value) return
        state.update { it.copy(pending = it.pending + (key to value), issue = null) }
        sync()
    }

    /** Throws only when the session expired. Other failures land in [ReadingSettingsState.issue]. */
    suspend fun sync(refresh: Boolean = false) = gate.withLock {
        try {
            if (!state.value.loaded || (refresh && state.value.pending.isEmpty())) {
                adopt(api.readingPreferences())
                state.update { it.copy(loaded = true) }
            }
            while (state.value.pending.isNotEmpty()) write(state.value.pending)
        } catch (error: PaperError.ExpiredSignIn) {
            throw error
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            state.update {
                it.copy(
                    attempted = true,
                    issue = if (it.pending.isEmpty()) it.issue else "Couldn't save reader settings. ${error.userMessage}",
                )
            }
        }
    }

    private suspend fun write(attempted: Map<ReadingKey, String>) {
        val snapshot = state.value.snapshot
        attempted.keys.forEach { key -> bases.getOrPut(key) { snapshot.token(key) } }
        sequence += 1
        val write = ReadingPreferenceWrite(
            storeId = snapshot.storeId, knownRevision = snapshot.revision, generation = snapshot.generation,
            device = preferences.deviceId(), writer = writer, sequence = sequence,
            base = attempted.keys.associate { it.name to bases.getValue(it) },
            values = attempted.entries.associate { it.key.name to it.value },
        )
        try {
            val result = api.writeReadingPreferences(write)
            if (result.storeId != snapshot.storeId || result.generation != snapshot.generation) {
                drop(state.value.pending.keys)
                state.update { it.copy(issue = "Shared reading preferences changed. Paper loaded the current settings.") }
            } else {
                // A choice made during the request stays queued on top of the one just saved.
                val settled = attempted.filter { (key, value) -> state.value.pending[key] == value }.keys
                drop(settled)
                (attempted.keys - settled).forEach { key -> result.appliedTokens?.get(key.name)?.let { bases[key] = it } }
            }
            adopt(result)
        } catch (conflict: ReadingPreferenceConflict) {
            val latest = conflict.snapshot ?: api.readingPreferences()
            val reset = conflict.code == "reading-restored" || latest.storeId != snapshot.storeId ||
                latest.generation != snapshot.generation || latest.revision < snapshot.revision
            val pending = state.value.pending
            val changed = pending.keys.filter { reset || latest.token(it) != (bases[it] ?: latest.token(it)) }.toSet()
            // Older servers can return a 409 without a matching conflict token.
            drop(changed.ifEmpty { pending.keys })
            adopt(latest)
            state.update { it.copy(issue = conflict.userMessage) }
        }
    }

    private fun drop(keys: Set<ReadingKey>) {
        keys.forEach(bases::remove)
        state.update { it.copy(pending = it.pending - keys) }
    }

    private suspend fun adopt(snapshot: ReadingPreferences) {
        state.update { it.copy(snapshot = snapshot) }
        val markRead = snapshot.value(ReadingKey.MarkRead)
        preferences.cacheMarkRead(api.server.address, markRead)
        state.update { it.copy(cachedMarkRead = markRead) }
    }
}
