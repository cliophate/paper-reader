package io.github.cliophate.paper.api

import io.github.cliophate.paper.FakePaper
import io.github.cliophate.paper.data.api.ArticleOperation
import io.github.cliophate.paper.data.api.ChangeResult
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.LabelManagement
import io.github.cliophate.paper.data.api.MutationResult
import io.github.cliophate.paper.data.api.NavigationResult
import io.github.cliophate.paper.data.api.OfflineState
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperJson
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.ReadingEdit
import io.github.cliophate.paper.data.api.RelativeDirection
import io.github.cliophate.paper.data.api.RelativeRead
import io.github.cliophate.paper.data.api.SaveDestination
import io.github.cliophate.paper.data.api.ServerStatus
import io.github.cliophate.paper.data.api.ServerStatus.SignInMode
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.api.SyncCursor
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.jsonObject
import mockwebserver3.MockResponse
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class PaperApiTest {
    private val paper = FakePaper()
    @After fun close() = paper.close()

    private inline fun <reified T : Throwable> fails(crossinline block: suspend () -> Unit): T =
        assertThrows(T::class.java) { runBlocking { block() } }

    @Test fun `status decides how to sign in`() {
        fun mode(enabled: Boolean, tokens: Boolean? = true, pkce: Boolean? = true, version: Int = 1) =
            ServerStatus(version, ServerStatus.Auth(enabled, tokens, pkce)).signInMode()
        assertEquals(SignInMode.Tokenless, mode(false, null, null))
        assertEquals(SignInMode.DeviceFlow, mode(true))
        assertThrows(PaperError.IncompatibleServer::class.java) { mode(true, tokens = false) }
        assertThrows(PaperError.IncompatibleServer::class.java) { mode(true, pkce = null) }
        assertThrows(PaperError.IncompatibleServer::class.java) { mode(false, version = 2) }
    }

    @Test fun `sends the token, and a redirect never forwards it`() = runBlocking {
        paper.loginEnabled = true
        paper.tokens += "synthetic-token"
        paper.api("synthetic-token").status()
        assertEquals("Bearer synthetic-token", paper.web.takeRequest().headers["Authorization"])
        paper.intercept = { _, _ -> MockResponse.Builder().code(302).setHeader("Location", "${paper.address}elsewhere").build() }
        fails<PaperError.Redirect> { paper.api("synthetic-token").status() }
        assertEquals(2, paper.requests.size)
    }

    @Test fun `only Paper's own 401 ends the session`() {
        paper.loginEnabled = true
        fails<PaperError.ExpiredSignIn> { paper.api("revoked").navigation(null) }
        paper.intercept = { _, _ -> MockResponse(code = 401, body = "Proxy login") }
        assertEquals(401, fails<PaperError.Server> { paper.api("token").navigation(null) }.status)
    }

    @Test fun `reports an unreachable server and unreadable replies`() {
        paper.intercept = { _, _ -> MockResponse(body = "<html>captive portal</html>") }
        fails<PaperError.InvalidResponse> { paper.api().status() }
        val api = paper.api()
        paper.close()
        fails<PaperError.Unreachable> { api.status() }
    }

    @Test fun `navigation revalidates with its tag`() = runBlocking {
        val first = paper.api().navigation(null) as NavigationResult.Updated
        assertEquals("Coast", first.navigation.folders.single().title)
        assertEquals(NavigationResult.NotModified, paper.api().navigation(first.etag))
    }

    @Test fun `entry queries match the server's parameters`() = runBlocking {
        paper.api().entries(Stream.Feed("feed:1"), "c++", "newest|50", limit = 20, unread = true)
        val url = paper.web.takeRequest().url
        assertEquals("feed", url.queryParameter("kind"))
        assertEquals("feed:1", url.queryParameter("id"))
        assertEquals("0", url.queryParameter("includeContent"))
        assertEquals("1", url.queryParameter("unread"))
        assertEquals("c++", url.queryParameter("q"))
        assertEquals("newest|50", url.queryParameter("continuation"))
        assertNull(url.queryParameter("reverse"))
    }

    @Test fun `order requests always name a stream`() = runBlocking {
        paper.api().setOrder("oldest", Stream.All)
        assertEquals("""{"stream":{"kind":"all","id":"all"},"order":"oldest"}""", paper.bodies.last().second)
        paper.api().setOrder("newest", Stream.Label(2))
        assertEquals("""{"stream":{"kind":"label","id":"2"},"order":"newest"}""", paper.bodies.last().second)
    }

    @Test fun `an article must be the one requested`() {
        paper.add("a")
        paper.intercept = { path, _ ->
            if (path != "/api/entries/item") null
            else FakePaper.json("""{"entry":{"id":"b","feedId":"f","feedTitle":"F","feedUrl":"","title":"B","excerpt":"","timestamp":1,
                "read":false,"starred":false,"readingMinutes":1,"author":"","url":"","contentHtml":""}}""")
        }
        fails<PaperError.InvalidResponse> { paper.api().article("a") }
    }

    @Test fun `positions send an explicit null for a first visit`() = runBlocking {
        paper.api().saveReading(listOf(ReadingEdit("a", 0.5, "2026-01-01T00:00:00Z", null)))
        assertTrue(paper.bodies.last().second.contains(""""base":null"""))
    }

    @Test fun `state writes carry the expected revision and decode conflicts`() = runBlocking {
        paper.add("a")
        val saved = paper.api().update("a", ArticleOperation.star, OfflineState(read = false, starred = false, stateRevision = 1))
        assertEquals(MutationResult.Saved(OfflineState(read = false, starred = true, stateRevision = 2, modifiedAtMs = paper.clock)), saved)
        val conflict = paper.api().update("a", ArticleOperation.read, OfflineState(read = false, starred = false, stateRevision = 1))
        assertEquals(MutationResult.Conflict(OfflineState(read = false, starred = true, stateRevision = 2)), conflict)
        assertFalse(paper.stories.getValue("a").read)
    }

    @Test fun `older servers fall back to online mode`() = runBlocking {
        val older = """{"entries":[],"serverTimeMs":5,"cursor":5,"hasMore":false}"""
        paper.intercept = { _, _ -> FakePaper.json(older) }
        assertEquals(ChangeResult.Unsupported, paper.api().changes(null, null))
        paper.intercept = { _, _ -> FakePaper.error(404, "Not found") }
        assertEquals(ChangeResult.Unsupported, paper.api().changes(null, null))
        paper.intercept = { _, _ -> MockResponse.Builder().setHeader("Content-Type", "text/html").body("<html>").build() }
        assertEquals(ChangeResult.Unsupported, paper.api().changes(null, null))
        paper.intercept = { _, _ -> FakePaper.json("""{"deletedEntryIds":[]}""") }
        assertEquals(ChangeResult.Unsupported, paper.api().changes(null, null))
        paper.intercept = { _, _ -> MockResponse(body = "{") }
        fails<PaperError.InvalidResponse> { paper.api().changes(null, null) }
        Unit
    }

    @Test fun `cursors may not stand still or run ahead of the server`() = runBlocking {
        paper.add("a")
        val page = (paper.api().changes(null, null) as ChangeResult.Page).page
        assertEquals(SyncCursor(page.cursor, page.cursorLinkNumber), page.next(SyncCursor(0)))
        assertThrows(PaperError.InvalidResponse::class.java) { page.next(SyncCursor(page.cursor, page.cursorLinkNumber)) }
        assertThrows(PaperError.InvalidResponse::class.java) { page.copy(cursor = page.serverTimeMs + 1).next(SyncCursor(0)) }
        Unit
    }

    @Test fun `label paths encode an entry ID as one segment`() = runBlocking {
        assertEquals("tag%3Aexample%2F1%20%C3%A9", LabelManagement.entryPathSegment("tag:example/1 é"))
        paper.intercept = { _, _ -> FakePaper.json("""{"labels":[{"id":2,"title":"Coastal surveys"}]}""") }
        assertEquals(2, paper.api().attachLabel("tag:example/1", 2).single().id)
        assertEquals("POST /api/entries/tag%3Aexample%2F1/labels", paper.requests.last())
        paper.api().detachLabel("tag:example/1", 2)
        assertEquals("DELETE /api/entries/tag%3Aexample%2F1/labels/2", paper.requests.last())
    }

    @Test fun `integrations appear only when configured`() = runBlocking {
        val none = paper.api().status()
        assertTrue(none.destinations.isEmpty())
        assertFalse(none.hasManualWebhook("feed:1", setOf("folder:1")))
        paper.status = {
            PaperJson.parseToJsonElement(
                """{"readwiseConfigured":true,"saveDestinations":[{"id":"shelf","name":"Shelf"}],
                    "manualWebhooks":[{"feedId":"","folderId":"folder:1"}]}""",
            ).jsonObject
        }
        val status = paper.api().status()
        assertEquals(listOf("Readwise Reader", "Shelf"), status.destinations.map { it.name })
        assertTrue(status.hasManualWebhook("feed:1", setOf("folder:1")))
        assertFalse(status.hasManualWebhook("feed:2", emptySet()))
        fails<PaperError.InvalidResponse> { paper.api().save(SaveDestination("../admin", "Bad"), "https://example.org", "", emptyList()) }
        Unit
    }

    @Test fun `relative reads describe the list on screen`() {
        fun entry(id: String, snapshot: String? = null) =
            Entry(id, "f", "F", "", id, excerpt = "", timestamp = 1, read = false, starred = false, readingMinutes = 1, searchSnapshot = snapshot)
        val plain = RelativeRead.of(
            StoryFilter.of(Stream.Feed("f"), readFilter = ReadFilter.Unread), "newest", listOf(entry("a"), entry("b")), "b", RelativeDirection.above,
        )
        assertEquals("above", plain.direction)
        assertTrue(plain.unreadOnly)
        assertNull(plain.displayedIds)

        // Starred in a feed is a search on the server, so it needs the snapshot too.
        val starred = StoryFilter.of(Stream.Feed("f"), "tide", ReadFilter.Starred)
        val search = RelativeRead.of(starred, "newest", listOf(entry("a", "s1"), entry("b", "s1")), "a", RelativeDirection.below)
        assertEquals("is:starred (tide)", search.query)
        assertEquals("s1", search.snapshot)
        assertEquals(listOf("a", "b"), search.displayedIds)
        assertThrows(PaperError.Server::class.java) {
            RelativeRead.of(starred, null, listOf(entry("a")), "a", RelativeDirection.below)
        }
    }
}
