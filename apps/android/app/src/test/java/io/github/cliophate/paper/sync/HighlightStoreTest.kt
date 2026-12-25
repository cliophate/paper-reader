package io.github.cliophate.paper.sync

import androidx.room.Room
import io.github.cliophate.paper.context
import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.HighlightCreate
import io.github.cliophate.paper.data.api.HighlightTransport
import io.github.cliophate.paper.data.api.LibraryAnnotation
import io.github.cliophate.paper.data.api.LibraryAnnotationPage
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.local.OfflineStore
import io.github.cliophate.paper.data.local.PaperDatabase
import io.github.cliophate.paper.data.sync.HighlightEdit
import io.github.cliophate.paper.data.sync.HighlightRetry
import io.github.cliophate.paper.data.sync.HighlightStore
import io.github.cliophate.paper.eventually
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The cases in apps/ios/Tests/HighlightTests.swift, plus deleting single notes. */
@RunWith(RobolectricTestRunner::class)
class HighlightStoreTest {
    private class Server : HighlightTransport {
        val log = mutableListOf<String>()
        val clients = mutableListOf<String>()
        var rows = listOf<LibraryAnnotation>()
        /** Errors for the next calls, oldest first. Null lets one through. */
        val failures = ArrayDeque<Exception?>()
        var before: suspend () -> Unit = {}
        private val ids = ArrayDeque(listOf(42L, 75L, 90L, 91L))

        private suspend fun call(text: String) {
            log += text
            before()
            failures.removeFirstOrNull()?.let { throw it }
        }

        override suspend fun annotations(entryId: String): List<LibraryAnnotation> {
            call("list $entryId")
            return rows.filter { it.entryId == entryId }
        }

        override suspend fun createHighlight(create: HighlightCreate): Long {
            clients += create.clientId
            call("highlight ${create.entryId}")
            return ids.removeFirst()
        }

        override suspend fun createNote(entryId: String, parentId: Long, note: String, clientId: String): Long {
            clients += clientId
            call("note $parentId $note")
            return ids.removeFirst()
        }

        override suspend fun editNote(entryId: String, id: Long, revision: Long, note: String) = call("edit $id:$revision $note")
        override suspend fun deleteAnnotation(id: Long, revision: Long) = call("delete $id:$revision")
    }

    private val database = Room.inMemoryDatabaseBuilder(context, PaperDatabase::class.java).allowMainThreadQueries().build()
    private val server = Server()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val network = MutableStateFlow(true)
    private var now = 1_000_000L
    private var expired = false

    /** Opening another store on the same database is a relaunch. */
    private fun launch() = HighlightStore(database.highlights(), server, scope, network, { expired = true }) { now }
        .also { runBlocking { it.open() } }

    private val store = launch()
    private val anchor = PassageAnchor(PassageAnchor.Body.feed, PassageAnchor.Quote("bird", "Blue ", "."), PassageAnchor.Position(5, 9))

    private fun article(id: String = "fixture") = Article(
        Entry(id, "f", "F", "", "Title", excerpt = "", timestamp = 0, read = false, starred = false, readingMinutes = 1),
        "Alex Example", "https://example.org/$id", "<p>Blue bird.</p>",
    )

    private fun HighlightStore.shown(entry: String = "fixture") = state.value.highlights(entry)
    private fun HighlightStore.row(id: Long, entry: String = "fixture") = state.value.rows(entry).first { it.id == id }
    private val HighlightStore.pending get() = state.value.pending.size

    @After fun close() {
        scope.cancel()
        database.close()
    }

    @Test fun `a create survives a relaunch and keeps its client ID`() = runBlocking {
        server.failures += PaperError.Server(503)
        assertTrue(store.add(anchor, article()))
        assertFalse("The same passage twice is one highlight", store.add(anchor, article()))
        val local = store.shown().single()
        assertTrue(local.id < 0)
        store.replay()
        assertEquals(1, store.pending)
        assertNull("One failure isn't worth a message", store.state.value.issue("fixture", now))

        val restored = launch()
        assertEquals(listOf(local), restored.shown())
        restored.replay()
        assertEquals("The delay still counts after a relaunch", 1, restored.pending)
        restored.replay(expedite = true)
        assertEquals(0, restored.pending)
        assertEquals(42L, restored.shown().single().id)
        assertEquals(2, server.clients.size)
        assertEquals(server.clients[0], server.clients[1])
        assertEquals(local.id, HighlightEdit.localId(server.clients[0]))
        assertEquals(0, launch().pending)
    }

    @Test fun `removing an unconfirmed highlight waits for its ID`() = runBlocking {
        server.failures += listOf(null, PaperError.Unreachable())
        store.add(anchor, article())
        assertTrue(store.remove(store.row(store.shown().single().id)))
        assertTrue(store.shown().isEmpty())
        store.replay()
        assertEquals(1, store.pending)
        assertTrue(store.shown().isEmpty())
        val restored = launch()
        restored.replay(expedite = true)
        assertEquals(0, restored.pending)
        assertEquals(listOf("highlight fixture", "delete 42:1", "delete 42:1"), server.log)
    }

    @Test fun `retries back off, and a refusal waits for the owner`() {
        val first = HighlightRetry.after(PaperError.Unreachable(), null, 100_000)
        val second = HighlightRetry.after(PaperError.Server(503), first, 102_000)
        assertEquals(102_000L, first.due)
        assertEquals(106_000L, second.due)
        assertNull(second.issue(399_000))
        assertNotNull(second.issue(400_000))
        val repeated = (3..8).fold(second) { retry, _ -> HighlightRetry.after(PaperError.Unreachable(), retry, 110_000) }
        assertEquals(230_000L, repeated.due)
        assertNotNull(repeated.issue(110_000))
        for (status in listOf(400, 404, 409)) {
            val retry = HighlightRetry.after(PaperError.Server(status, "fixture"), null, 0)
            assertNull(retry.due)
            assertTrue(retry.issue(0)!!.contains("fixture"))
        }
        for (status in listOf(408, 425, 429, 500, 503)) assertNotNull(HighlightRetry.after(PaperError.Server(status), null, 0).due)
    }

    @Test fun `a refused change doesn't block another article`() = runBlocking {
        server.failures += PaperError.Server(409, "fixture conflict")
        store.add(anchor, article())
        store.add(anchor, article("other"))
        assertEquals(setOf("other"), store.replay())
        assertTrue(store.state.value.issue("fixture", now)!!.contains("fixture conflict"))
        assertEquals("fixture", store.state.value.failing(now)?.entryId)
        assertTrue(store.replay(expedite = true).isEmpty())
        assertEquals(setOf("fixture"), store.replay(retryEntry = "fixture"))
        assertNull(store.state.value.issue("fixture", now))
    }

    @Test fun `discarding a refused highlight takes its notes along`() = runBlocking {
        server.failures += PaperError.Server(400, "No")
        assertTrue(store.saveNote("Remember", store.noteTarget(anchor, article()), null))
        assertFalse("Nothing has failed yet", store.cancelFailedChange("fixture"))
        store.replay()
        assertTrue(store.cancelFailedChange("fixture"))
        assertEquals(0, store.pending)
        assertTrue(store.shown().isEmpty())
    }

    @Test fun `undo cancels an unsent delete and recreates a sent one`() = runBlocking {
        store.add(anchor, article())
        store.replay()
        val highlight = store.shown().single()
        val row = store.row(42)
        store.remove(row)
        assertFalse("Already on its way", store.remove(row))
        assertTrue(store.undoRemoval(highlight, row))
        assertEquals(0, store.pending)
        assertEquals(42L, store.shown().single().id)

        store.remove(row)
        store.replay()
        assertTrue(store.shown().isEmpty())
        assertTrue(store.undoRemoval(highlight, row))
        store.replay()
        assertEquals(listOf("highlight fixture", "delete 42:1", "highlight fixture"), server.log)
        assertNotEquals(server.clients[0], server.clients[1])
        assertEquals(anchor, store.shown().single().anchor)
    }

    @Test fun `queued notes follow the IDs the server gives out`() = runBlocking {
        val draft = store.noteTarget(anchor, article())
        assertNotNull(draft.newHighlight)
        assertEquals("Opening the editor changes nothing", 0, store.pending)
        assertFalse(store.saveNote("   ", draft, null))
        assertFalse(store.saveNote("x".repeat(32_001), draft, null))
        assertTrue(store.saveNote(" One ", draft, null))
        val noted = store.noteTarget(anchor, article())
        assertNull("The passage is highlighted now", noted.newHighlight)
        assertEquals("One", noted.notes.single().note)
        assertTrue(store.saveNote("Two", noted, noted.notes.single()))
        assertEquals("Two", store.shown().single().notes.single().note)

        server.failures += listOf(null, PaperError.Unreachable())
        store.replay()
        val restored = launch()
        assertEquals("Two", restored.shown().single().notes.single().note)
        restored.replay(expedite = true)
        assertEquals(0, restored.pending)
        assertEquals(listOf("highlight fixture", "note 42 One", "note 42 One", "edit 75:1 Two"), server.log)
        assertEquals("A lost reply can't add the note twice", server.clients[1], server.clients[2])
        restored.remove(restored.row(42))
        restored.replay()
        assertEquals("Adding and editing a note each change the highlight", "delete 42:3", server.log.last())
    }

    @Test fun `deleting one note keeps the highlight and its revision right`() = runBlocking {
        val target = store.noteTarget(anchor, article())
        store.saveNote("Keep", target, null)
        store.saveNote("Drop", store.noteTarget(anchor, article()).copy(notes = emptyList()), null)
        store.replay()
        val drop = store.shown().single().notes.first { it.note == "Drop" }
        store.saveNote("Dropped", store.noteTarget(42, "fixture")!!, drop)
        store.remove(store.row(drop.id))
        assertEquals(listOf("Keep"), store.shown().single().notes.map { it.note })
        store.replay()
        assertEquals("delete ${drop.id}:2", server.log.last())
        store.remove(store.row(42))
        store.replay()
        assertEquals("Two notes, one edit and one delete", "delete 42:5", server.log.last())
    }

    @Test fun `deleting a note before the server has it`() = runBlocking {
        store.add(anchor, article())
        store.replay()
        store.saveNote("Oops", store.noteTarget(42, "fixture")!!, null)
        val note = store.shown().single().notes.single()
        store.remove(note)
        assertTrue(store.shown().single().notes.isEmpty())
        store.remove(store.row(42))
        store.replay()
        assertEquals(listOf("highlight fixture", "note 42 Oops", "delete 75:1", "delete 42:3"), server.log)
        assertEquals(0, store.pending)
    }

    @Test fun `removal during the request still reaches the server`() = runBlocking {
        val sending = CompletableDeferred<Unit>()
        val finish = CompletableDeferred<Unit>()
        server.before = {
            sending.complete(Unit)
            finish.await()
        }
        store.add(anchor, article())
        val replay = scope.launch { store.replay() }
        sending.await()
        val row = store.row(store.shown().single().id)
        store.remove(row)
        finish.complete(Unit)
        replay.join()
        assertEquals(listOf("highlight fixture", "delete 42:1"), server.log)
        assertTrue(store.shown().isEmpty())
    }

    @Test fun `loaded highlights are kept for later and drop a stale reply`() = runBlocking {
        server.rows = listOf(LibraryAnnotation(7, "fixture", anchor = anchor, revision = 3))
        store.refresh("fixture")
        assertEquals(7L, store.shown().single().id)

        val offline = launch()
        server.failures += PaperError.Unreachable()
        offline.refresh("fixture")
        assertEquals("From the last copy", 7L, offline.shown().single().id)
        assertNull("Being offline is no error", offline.state.value.issue("fixture", now))
        server.failures += PaperError.Server(400, "Broken")
        offline.refresh("fixture")
        assertEquals("Couldn't load highlights. Broken", offline.state.value.issue("fixture", now))

        // The list was requested before the delete landed, so its answer still has the row.
        server.before = {
            if (server.log.last().startsWith("list")) {
                server.before = {}
                store.remove(store.row(7))
                store.replay()
            }
        }
        store.refresh("fixture")
        assertEquals("delete 7:3", server.log.last())
        assertTrue(store.shown().isEmpty())
    }

    @Test fun `the library's copy fills in for an article that was never opened`() = runBlocking {
        val note = LibraryAnnotation(9, "fixture", parentId = 7, note = "Hm", revision = 1)
        store.saveLibrary(LibraryAnnotationPage(listOf(note), mapOf(7L to anchor)))
        server.failures += PaperError.Unreachable()
        store.refresh("fixture")
        assertEquals("Hm", store.shown().single().notes.single().note)
        assertTrue("A highlight from the library can go without opening its article", store.remove(LibraryAnnotation(50, "x", anchor = anchor, revision = 2)))
        assertFalse("Its revision is unknown", store.remove(store.row(7)))
    }

    @Test fun `clearing offline data keeps changes that weren't sent`() = runBlocking {
        val offline = OfflineStore(database)
        store.saveLibrary(LibraryAnnotationPage())
        store.add(anchor, article())
        offline.clear()
        val restored = launch()
        assertNull(restored.savedLibrary())
        assertEquals(1, restored.pending)
    }

    @Test fun `the worker sends changes by itself and after reconnecting`() {
        network.value = false
        store.start()
        runBlocking { store.add(anchor, article()) }
        Thread.sleep(100)
        assertTrue(server.log.isEmpty())
        network.value = true
        eventually { store.pending == 0 && "list fixture" in server.log }
        server.failures += PaperError.ExpiredSignIn()
        runBlocking { store.add(anchor, article("other")) }
        eventually { expired }
        assertEquals("The change isn't lost", 1, store.pending)
    }

    @Test fun `local IDs never collide with the server's`() {
        assertEquals(-1L, HighlightEdit.localId("00000000-0000-0000-0000-000000000000"))
        repeat(100) { assertTrue(HighlightEdit.localId(UUID.randomUUID().toString()) < 0) }
    }
}
