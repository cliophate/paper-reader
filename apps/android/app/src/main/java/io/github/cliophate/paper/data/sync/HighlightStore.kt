package io.github.cliophate.paper.data.sync

import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.HighlightCreate
import io.github.cliophate.paper.data.api.HighlightTransport
import io.github.cliophate.paper.data.api.LibraryAnnotation
import io.github.cliophate.paper.data.api.LibraryAnnotationPage
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperJson
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.ReaderHighlight
import io.github.cliophate.paper.data.api.userMessage
import io.github.cliophate.paper.data.local.HighlightCacheRow
import io.github.cliophate.paper.data.local.HighlightDao
import io.github.cliophate.paper.data.local.HighlightEditRow
import io.github.cliophate.paper.data.local.OfflineStore
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.serializer

@Serializable
data class HighlightRetry(val firstFailure: Long, val lastFailure: Long, val attempts: Int, val rejection: String? = null) {
    /** Null once the server has refused the change. It then waits for the owner. */
    val due: Long? get() = if (rejection != null) null else lastFailure + minOf(120_000L, 1_000L shl minOf(attempts, 7))

    fun issue(now: Long): String? = when {
        rejection != null -> "Couldn't save the highlight change. $rejection"
        attempts >= 8 || now - firstFailure >= 300_000 -> "A highlight change is still waiting to sync."
        else -> null
    }

    companion object {
        fun after(error: Throwable, previous: HighlightRetry?, now: Long) = HighlightRetry(
            firstFailure = previous?.firstFailure ?: now,
            lastFailure = now,
            attempts = (previous?.attempts ?: 0) + 1,
            rejection = error.userMessage.takeIf { (error as? PaperError)?.isRejection == true },
        )
    }
}

/** The names are part of the queue saved on the device, so they outlive a renamed class. */
@Serializable
sealed interface HighlightAction {
    /** With [remove] set, the highlight is deleted as soon as the server says which ID it got. */
    @Serializable
    @SerialName("create")
    data class Create(val create: HighlightCreate, val remove: Boolean = false) : HighlightAction

    @Serializable
    @SerialName("note")
    data class Note(val row: LibraryAnnotation, val create: Boolean, val remove: Boolean = false) : HighlightAction

    /** Deletes a highlight with its notes, or one note when it has a [parentId]. */
    @Serializable
    @SerialName("delete")
    data class Delete(val id: Long, val revision: Long, val parentId: Long? = null) : HighlightAction
}

/** One queued change. Its [id] is also the UUID that keeps a repeated create from adding a second row. */
@Serializable
data class HighlightEdit(
    val id: String,
    val entryId: String,
    val action: HighlightAction,
    val retry: HighlightRetry? = null,
    val source: LibraryAnnotation? = null,
) {
    /** Stands in for the server's ID until the receipt arrives. The server only assigns positive ones. */
    val localId: Long get() = localId(id)

    private val creates: Boolean
        get() = action is HighlightAction.Create || (action as? HighlightAction.Note)?.create == true

    fun createsRow(row: Long) = creates && localId == row

    fun dependsOn(row: Long) = (action as? HighlightAction.Note)?.row?.let { it.id == row || it.parentId == row } == true

    /** Shows this change in [rows]. With a [receipt], the rows are the server's copy after it landed. */
    fun apply(rows: MutableList<LibraryAnnotation>, receipt: Long? = null) {
        fun bump(id: Long?, by: Long) {
            val index = rows.indexOfFirst { it.id == id }
            if (index >= 0) rows[index] = rows[index].run { copy(revision = revision?.plus(by)) }
        }
        when (action) {
            is HighlightAction.Create -> {
                if (action.remove && receipt == null) return
                val id = receipt ?: localId
                if (rows.any { it.id == id }) return
                rows.add(0, (source ?: LibraryAnnotation(id, entryId)).copy(id = id, anchor = action.create.anchor, revision = 1))
            }
            is HighlightAction.Delete -> {
                rows.removeAll { it.id == action.id || it.parentId == action.id }
                bump(action.parentId, 1)
            }
            is HighlightAction.Note -> {
                if (action.remove && receipt == null) {
                    // Adding the note and deleting it again each change the highlight's revision.
                    bump(action.row.parentId, 2)
                    return
                }
                // The highlight can be missing from a cached page.
                if (source != null && source.id == action.row.parentId && rows.none { it.id == source.id }) rows += source
                val item = if (action.create) action.row.copy(id = receipt ?: localId) else action.row
                val index = rows.indexOfFirst { it.id == item.id }
                if (index >= 0) {
                    val saved = rows[index]
                    if (saved.revision == item.revision && saved.note == item.note) return
                    if (receipt != null && (saved.revision ?: 0) >= (item.revision ?: 0)) return
                    rows[index] = item
                } else {
                    rows.add(0, item)
                }
                bump(item.parentId, 1)
            }
        }
    }

    companion object {
        fun localId(id: String): Long = -id.replace("-", "").take(15).toLong(16) - 1
    }
}

/** What the note editor works on. [newHighlight] is set while the passage isn't highlighted yet. */
data class NoteTarget(
    val anchor: PassageAnchor,
    val source: LibraryAnnotation,
    val notes: List<LibraryAnnotation>,
    val newHighlight: HighlightCreate? = null,
) {
    val parent: Long get() = source.id
}

data class HighlightState(
    val pending: List<HighlightEdit> = emptyList(),
    val annotations: Map<String, List<LibraryAnnotation>> = emptyMap(),
    val loadIssues: Map<String, String> = emptyMap(),
    val storageIssue: String? = null,
    /** Goes up with every change made here, so the library can show it. */
    val version: Int = 0,
) {
    fun applying(items: List<LibraryAnnotation>): List<LibraryAnnotation> =
        items.toMutableList().also { rows -> pending.forEach { it.apply(rows) } }

    fun rows(entryId: String): List<LibraryAnnotation> = annotations[entryId].orEmpty().toMutableList().also { rows ->
        pending.forEach { if (it.entryId == entryId) it.apply(rows) }
    }

    /** Highlights in reading order, each with its newest note first. */
    fun highlights(entryId: String): List<ReaderHighlight> {
        val rows = rows(entryId)
        val notes = rows.filter { it.parentId != null }.groupBy { it.parentId }
        return rows.mapNotNull { row ->
            row.anchor?.takeIf { row.parentId == null }?.let { ReaderHighlight(row.id, it, notes[row.id].orEmpty()) }
        }.sortedWith(compareBy({ it.anchor.position.start }, { it.anchor.position.end }))
    }

    private fun head(entryId: String) = pending.firstOrNull { it.entryId == entryId }

    fun issue(entryId: String, now: Long): String? =
        storageIssue ?: head(entryId)?.retry?.issue(now) ?: loadIssues[entryId]

    /** The first change that needs the owner's attention, in one article or in any. */
    fun failing(now: Long, entryId: String? = null): HighlightEdit? = pending.distinctBy { it.entryId }
        .firstOrNull { (entryId == null || it.entryId == entryId) && it.retry?.issue(now) != null }
}

/**
 * Highlights and notes, with the changes the server hasn't confirmed on top. Changes to one
 * article go out in order. A refused change waits without holding up other articles.
 */
class HighlightStore(
    private val dao: HighlightDao,
    private val api: HighlightTransport,
    private val scope: CoroutineScope,
    private val network: Flow<Boolean>,
    private val onExpired: () -> Unit,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private class Wake(val expedite: Boolean = false, val retryEntry: String? = null)

    private val mutable = MutableStateFlow(HighlightState())
    val state: StateFlow<HighlightState> = mutable.asStateFlow()

    private val gate = Mutex()
    private val replaying = Mutex()
    private val wakes = Channel<Wake>(Channel.BUFFERED)
    private var loaded = false
    private var inFlight: String? = null
    private var worker: Job? = null
    @Volatile private var available = true

    /** Server IDs by local ID, for screens that still hold the local one. */
    private val receipts = mutableMapOf<Long, Long>()

    /** The latest request per article. Losing its token makes a slower reply stale. */
    private val requests = mutableMapOf<String, Any>()

    suspend fun open() = gate.withLock {
        if (loaded) return@withLock
        try {
            val edits = dao.edits().map { PaperJson.decodeFromString(HighlightEdit.serializer(), it.data) }
            loaded = true
            mutable.update { it.copy(pending = edits, storageIssue = null, version = it.version + 1) }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            mutable.update { it.copy(storageIssue = "Paper couldn't read the highlight changes saved on this device.") }
        }
    }

    fun start() {
        if (worker?.isActive == true) return
        worker = scope.launch {
            launch {
                network.distinctUntilChanged().collect {
                    available = it
                    if (it) wake()
                }
            }
            var timer: Job? = null
            for (wake in wakes) {
                timer?.cancel()
                if (!available) continue
                replay(wake.expedite, wake.retryEntry).forEach { refresh(it) }
                val due = heads().mapNotNull { if (it.retry == null) now() else it.retry.due }.minOrNull() ?: continue
                timer = launch {
                    delay(maxOf(1_000, due - now()))
                    wakes.trySend(Wake())
                }
            }
        }
    }

    /** Tries waiting changes again without sitting out their delay. */
    fun wake() {
        wakes.trySend(Wake(expedite = true))
    }

    fun retryChange(entryId: String) {
        wakes.trySend(Wake(retryEntry = entryId))
    }

    // Changes

    /** Saves the queue [edit] returns. A null result means there was nothing to change. */
    private suspend fun change(edit: (List<HighlightEdit>) -> List<HighlightEdit>?): Boolean {
        val saved = gate.withLock { edit(state.value.pending)?.let { save(it) } ?: false }
        if (saved) wakes.trySend(Wake())
        return saved
    }

    private suspend fun save(edits: List<HighlightEdit>): Boolean {
        if (!loaded) return false
        return try {
            dao.replaceEdits(edits.mapIndexed { index, edit ->
                HighlightEditRow(index, edit.id, edit.entryId, PaperJson.encodeToString(HighlightEdit.serializer(), edit))
            })
            mutable.update { it.copy(pending = edits, storageIssue = null, version = it.version + 1) }
            true
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            mutable.update { it.copy(storageIssue = "Paper couldn't save the highlight change on this device. Try again.") }
            false
        }
    }

    suspend fun add(anchor: PassageAnchor, article: Article): Boolean = add(anchor, source(article))

    private suspend fun add(anchor: PassageAnchor, source: LibraryAnnotation): Boolean {
        val id = UUID.randomUUID().toString()
        val create = HighlightAction.Create(HighlightCreate(source.entryId, anchor, id))
        return change { pending ->
            // Highlighting the same passage twice would only leave two marks to remove.
            if (state.value.rows(source.entryId).any { it.parentId == null && it.anchor == anchor }) null
            else pending + HighlightEdit(id, source.entryId, create, source = source)
        }
    }

    /** Removes a highlight with its notes, or a single note. */
    suspend fun remove(shown: LibraryAnnotation): Boolean = change { pending ->
        val id = shown.id
        val entryId = shown.entryId
        val local = pending.firstOrNull { it.entryId == entryId && it.createsRow(id) }
        if (local != null) {
            // The server may have accepted the create already, so its ID has to come back first.
            val action = when (val current = local.action) {
                is HighlightAction.Create -> current.copy(remove = true)
                is HighlightAction.Note -> current.copy(remove = true)
                is HighlightAction.Delete -> current
            }
            pending.mapNotNull { if (it.id == local.id) it.copy(action = action) else it.takeUnless { edit -> edit.dependsOn(id) } }
        } else {
            val target = resolve(id)
            // The library also lists articles whose highlights were never opened here.
            val row = listOfNotNull(state.value.rows(entryId).firstOrNull { it.id == target }, shown.copy(id = target))
                .maxBy { it.revision ?: 0 }
            val revision = row.revision ?: return@change null
            if (pending.any { (it.action as? HighlightAction.Delete)?.id == target }) return@change null
            pending + HighlightEdit(newId(), entryId, HighlightAction.Delete(target, revision, row.parentId), source = row)
        }
    }

    /** Puts back a removed highlight. Its notes only return if the delete never left this device. */
    suspend fun undoRemoval(highlight: ReaderHighlight, source: LibraryAnnotation): Boolean {
        val entryId = source.entryId
        val target = resolve(highlight.id)
        val canceled = change { pending ->
            val index = pending.indexOfFirst { edit ->
                edit.entryId == entryId && when (val action = edit.action) {
                    is HighlightAction.Create -> action.remove && edit.localId == highlight.id
                    is HighlightAction.Delete -> action.id == target && edit.retry == null && edit.id != inFlight
                    is HighlightAction.Note -> false
                }
            }
            if (index < 0) return@change null
            val edit = pending[index]
            if (edit.action is HighlightAction.Create) {
                pending.toMutableList().also { it[index] = edit.copy(action = edit.action.copy(remove = false)) }
            } else {
                pending - edit
            }
        }
        return canceled || add(highlight.anchor, source)
    }

    /** The highlight on exactly this passage, or a draft that becomes one when its note is saved. */
    fun noteTarget(anchor: PassageAnchor, article: Article): NoteTarget {
        val rows = state.value.rows(article.id)
        rows.firstOrNull { it.parentId == null && it.anchor == anchor }?.let { return target(it, rows) }
        val create = HighlightCreate(article.id, anchor, newId())
        val row = source(article).copy(id = HighlightEdit.localId(create.clientId), anchor = anchor, revision = 1)
        return NoteTarget(anchor, row, emptyList(), create)
    }

    fun noteTarget(id: Long, entryId: String): NoteTarget? {
        val rows = state.value.rows(entryId)
        return rows.firstOrNull { it.id == resolve(id) && it.anchor != null }?.let { target(it, rows) }
    }

    private fun target(row: LibraryAnnotation, rows: List<LibraryAnnotation>) =
        NoteTarget(row.anchor!!, row, rows.filter { it.parentId == row.id })

    suspend fun saveNote(text: String, target: NoteTarget, editing: LibraryAnnotation?): Boolean {
        val value = text.trim()
        if (value.isEmpty() || text.length > PassageAnchor.MAX_NOTE) return false
        val revision = if (editing == null) 0 else editing.revision ?: return false
        val entryId = target.source.entryId
        return change { pending ->
            val parent = target.source.copy(id = resolve(target.parent), anchor = target.anchor, parentId = null, note = "")
            val row = (editing ?: target.source).copy(
                id = editing?.let { resolve(it.id) } ?: 0,
                parentId = parent.id, anchor = null, note = value, revision = revision + 1,
            )
            val edit = HighlightEdit(newId(), entryId, HighlightAction.Note(row, create = editing == null), source = parent)
            // Both land together, so closing the editor never leaves an empty highlight.
            val mark = target.newHighlight?.let {
                HighlightEdit(it.clientId, entryId, HighlightAction.Create(it), source = parent)
            }
            pending + listOfNotNull(mark, edit)
        }
    }

    /** Gives up on a change that keeps failing, along with notes that depended on it. */
    suspend fun cancelFailedChange(entryId: String): Boolean = change { pending ->
        val edit = pending.firstOrNull { it.entryId == entryId }
        if (edit == null || edit.id == inFlight || edit.retry?.issue(now()) == null) null
        else pending.filter { it.id != edit.id && !it.dependsOn(edit.localId) }
    }

    private fun source(article: Article) = LibraryAnnotation(
        id = 0, entryId = article.id, createdAt = Instant.ofEpochMilli(now()).toString(), title = article.summary.title,
        author = article.author, publishedAt = Instant.ofEpochMilli(article.summary.timestamp).toString(), url = article.url,
    )

    private fun newId() = UUID.randomUUID().toString()
    private fun resolve(id: Long): Long = synchronized(receipts) { receipts[id] ?: id }
    private fun heads(): List<HighlightEdit> = state.value.pending.distinctBy { it.entryId }

    // Sending

    /**
     * Sends what is due and returns the articles that changed on the server. Only one pass runs at
     * a time. With [wait] this one starts after it, otherwise it leaves the work to that pass.
     */
    suspend fun replay(expedite: Boolean = false, retryEntry: String? = null, wait: Boolean = false): Set<String> {
        open()
        if (!loaded) return emptySet()
        if (wait) replaying.lock() else if (!replaying.tryLock()) return emptySet()
        val updated = mutableSetOf<String>()
        val blocked = mutableSetOf<String>()
        try {
            while (true) {
                val edit = gate.withLock {
                    heads().firstOrNull { edit ->
                        val due = edit.retry?.due
                        edit.entryId !in blocked &&
                            (edit.retry == null || edit.entryId == retryEntry || (due != null && (expedite || due <= now())))
                    }.also { inFlight = it?.id }
                } ?: return updated
                val created = try {
                    send(edit)
                } catch (_: PaperError.ExpiredSignIn) {
                    onExpired()
                    return updated
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    blocked += edit.entryId
                    val retry = HighlightRetry.after(error, edit.retry, now())
                    val saved = gate.withLock {
                        inFlight = null
                        save(state.value.pending.map { if (it.id == edit.id) it.copy(retry = retry) else it })
                    }
                    if (saved) continue else return updated
                }
                if (!gate.withLock { settle(edit, created) }) return updated
                updated += edit.entryId
            }
        } finally {
            inFlight = null
            replaying.unlock()
        }
    }

    private suspend fun send(edit: HighlightEdit): Long? {
        when (val action = edit.action) {
            is HighlightAction.Create -> return api.createHighlight(action.create)
            is HighlightAction.Delete -> api.deleteAnnotation(action.id, action.revision)
            is HighlightAction.Note -> {
                val row = action.row
                val parent = row.parentId?.takeIf { it > 0 } ?: throw PaperError.InvalidResponse()
                if (action.create) return api.createNote(edit.entryId, parent, row.note, edit.id)
                val revision = row.revision?.takeIf { row.id > 0 } ?: throw PaperError.InvalidResponse()
                api.editNote(edit.entryId, row.id, revision - 1, row.note)
            }
        }
        return null
    }

    /** Takes a finished change off the queue and points the ones behind it at the server's ID. */
    private suspend fun settle(sent: HighlightEdit, created: Long?): Boolean {
        val pending = state.value.pending
        // It may have been marked for removal while the request was running.
        val current = pending.firstOrNull { it.id == sent.id } ?: return true
        val next = pending.mapNotNull { edit ->
            val action = edit.action
            when {
                edit.id == sent.id -> {
                    val note = action as? HighlightAction.Note
                    val removing = (action as? HighlightAction.Create)?.remove == true || note?.remove == true
                    if (created == null || !removing) null
                    else edit.copy(action = HighlightAction.Delete(created, 1, note?.row?.parentId), retry = null)
                }
                created != null && action is HighlightAction.Note && edit.dependsOn(sent.localId) -> edit.copy(
                    action = action.copy(
                        row = action.row.copy(
                            id = if (action.row.id == sent.localId) created else action.row.id,
                            parentId = if (action.row.parentId == sent.localId) created else action.row.parentId,
                        ),
                    ),
                    source = edit.source?.let { if (it.id == sent.localId) it.copy(id = created) else it },
                )
                else -> edit
            }
        }
        if (!save(next)) return false
        if (created != null) synchronized(receipts) { receipts[sent.localId] = created }
        // A list requested before this change landed no longer counts.
        requests.remove(sent.entryId)
        val rows = state.value.annotations[sent.entryId].orEmpty().toMutableList()
        current.apply(rows, created)
        cache(sent.entryId, rows)
        inFlight = null
        return true
    }

    // Loading

    suspend fun refresh(entryId: String) {
        open()
        val request = Any()
        gate.withLock { requests[entryId] = request }
        try {
            if (entryId !in state.value.annotations) {
                saved(entryId)?.let { rows -> gate.withLock { if (requests[entryId] === request) cache(entryId, rows) } }
            }
            val rows = api.annotations(entryId)
            gate.withLock {
                if (requests[entryId] !== request) return
                cache(entryId, rows)
                mutable.update { it.copy(loadIssues = it.loadIssues - entryId) }
                put("$ENTRY$entryId", rows)
                dao.trimCache(ENTRY, CACHED_ARTICLES)
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: PaperError.ExpiredSignIn) {
            onExpired()
        } catch (error: Exception) {
            // Being offline is normal. Only a refusal is worth a message.
            if ((error as? PaperError)?.isRejection == true) {
                mutable.update { it.copy(loadIssues = it.loadIssues + (entryId to "Couldn't load highlights. ${error.userMessage}")) }
            }
        } finally {
            gate.withLock { if (requests[entryId] === request) requests.remove(entryId) }
        }
    }

    private fun cache(entryId: String, rows: List<LibraryAnnotation>) = mutable.update { state ->
        val kept = LinkedHashMap(state.annotations).apply {
            remove(entryId)
            put(entryId, rows)
        }
        val pinned = state.pending.map { it.entryId }.toSet()
        while (kept.size > CACHED_ARTICLES) kept.remove(kept.keys.firstOrNull { it !in pinned && it != entryId } ?: break)
        state.copy(annotations = kept)
    }

    private suspend fun saved(entryId: String): List<LibraryAnnotation>? = read<List<LibraryAnnotation>>("$ENTRY$entryId")
        ?: savedLibrary()?.let { page -> page.includingParents(page.items.filter { it.entryId == entryId }) }

    suspend fun savedLibrary(): LibraryAnnotationPage? = read(LIBRARY)
    suspend fun saveLibrary(page: LibraryAnnotationPage) = put(LIBRARY, page)

    private suspend inline fun <reified T> read(name: String): T? = dao.cached(name)?.let {
        try {
            PaperJson.decodeFromString(serializer<T>(), OfflineStore.gunzip(it).decodeToString())
        } catch (_: IllegalArgumentException) {
            null
        }
    }

    private suspend inline fun <reified T> put(name: String, value: T) = dao.putCached(
        HighlightCacheRow(name, now(), OfflineStore.gzip(PaperJson.encodeToString(serializer<T>(), value).toByteArray())),
    )

    private companion object {
        const val CACHED_ARTICLES = 100
        const val ENTRY = "entry:"
        const val LIBRARY = "library"
    }
}
