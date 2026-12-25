package io.github.cliophate.paper.api

import io.github.cliophate.paper.FakePaper
import io.github.cliophate.paper.data.api.Discussion
import io.github.cliophate.paper.data.api.DiscussionEvent
import io.github.cliophate.paper.data.api.DiscussionEventParser
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperJson
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.jsonObject
import mockwebserver3.MockResponse
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class DiscussionTest {
    private val paper = FakePaper()

    @After fun close() = paper.close()

    private val running = """{"entryId":"fixture","revision":4,"messages":[{"id":"answer","role":"assistant","text":"A","status":"running"}],
        "source":{"title":"Title","kind":"feed","warning":"","paragraphs":[{"id":"P1","text":"One"}]}}""".replace("\n", "")

    @Test fun `a delta needs the next revision and a running reply`() {
        var discussion = PaperJson.decodeFromString(Discussion.serializer(), running)
        assertTrue(discussion.busy)
        fun delta(revision: Long, message: String = "answer", entry: String = "fixture") = DiscussionEvent.Delta(entry, revision, message, "B")
        for (skipped in listOf(delta(6), delta(5, "wrong"), delta(5, entry = "other"))) {
            assertEquals(discussion, discussion.applying(skipped))
        }
        discussion = discussion.applying(delta(5)).applying(delta(5))
        assertEquals("AB", discussion.messages.last().text)
        assertEquals(5, discussion.revision)
        val done = discussion.copy(messages = discussion.messages.map { it.copy(status = "complete") })
        assertEquals(done, done.applying(delta(6)))
    }

    @Test fun `the stream mixes snapshots, deltas and keepalives`() {
        val parser = DiscussionEventParser()
        val events = listOf(
            ": keepalive", "", "data: $running", "", "event: delta",
            """data: {"entryId":"fixture","revision":5,"messageId":"answer","delta":"B"}""", "", "data: null",
        ).mapNotNull(parser::line)
        assertEquals(3, events.size)
        assertEquals("A", (events[0] as DiscussionEvent.Snapshot).discussion!!.messages.single().text)
        assertEquals(DiscussionEvent.Delta("fixture", 5, "answer", "B"), events[1])
        assertNull("Someone deleted it", (events[2] as DiscussionEvent.Snapshot).discussion)
        assertThrows(PaperError.InvalidResponse::class.java) { parser.line("data: {broken") }
    }

    @Test fun `events carry the token and end as an unreachable server`() = runBlocking {
        paper.discussion = PaperJson.decodeFromString(Discussion.serializer(), running)
        paper.events = "event: delta\ndata: {\"entryId\":\"fixture\",\"revision\":5,\"messageId\":\"answer\",\"delta\":\"B\"}\n\n"
        paper.loginEnabled = true
        paper.tokens += "synthetic-token"
        val events = paper.api("synthetic-token").discussionEvents("fixture").take(2).toList()
        assertTrue(events[1] is DiscussionEvent.Delta)
        assertEquals("text/event-stream", paper.web.takeRequest().headers["Accept"])

        suspend fun failure(token: String?) = runCatching { paper.api(token).discussionEvents("fixture").toList() }.exceptionOrNull()
        assertTrue("The stream closed", failure("synthetic-token") is PaperError.Unreachable)
        assertTrue(failure("revoked") is PaperError.ExpiredSignIn)
        paper.intercept = { _, _ -> MockResponse(body = "<html>") }
        assertTrue(failure("synthetic-token") is PaperError.InvalidResponse)
    }

    @Test fun `opening reuses a saved discussion and starts one otherwise`() = runBlocking {
        val (provider, started) = paper.api().openDiscussion("a", fullText = true)
        assertEquals("OpenAI-compatible API", provider.name)
        assertEquals("a", started.entryId)
        assertEquals("""{"entryId":"a","fullText":true}""", paper.bodies.single().second)
        paper.api().openDiscussion("a", fullText = false)
        assertEquals(1, paper.bodies.size)
        paper.api().deleteDiscussion("a")
        assertEquals("DELETE /api/discussion", paper.requests.last())
        assertNull((paper.api().discussionEvents("a").first() as DiscussionEvent.Snapshot).discussion)
    }

    @Test fun `a server with discussions off says so`() {
        paper.intercept = { _, _ -> FakePaper.json("""{"enabled":false,"provider":{"provider":"openai","model":""},"discussion":null}""") }
        val error = assertThrows(PaperError.Server::class.java) { runBlocking { paper.api().openDiscussion("a", false) } }
        assertEquals("Article discussions are off.", error.message)
    }

    @Test fun `Kirby drafts return a panel link only if it is one`() = runBlocking {
        assertEquals("https://kirby.example.org/panel/1", paper.api().createKirbyNote("Title", "https://example.org/1", "Quote"))
        assertEquals("""{"title":"Title","sourceUrl":"https://example.org/1","quote":"Quote"}""", paper.bodies.last().second)
        for (value in listOf("\"\"", "\"javascript:alert(1)\"", "null")) {
            paper.intercept = { _, _ -> FakePaper.json("""{"ok":true,"result":{"panelUrl":$value}}""", 201) }
            assertNull(paper.api().createKirbyNote("Title", "https://example.org/1", "Quote"))
        }
    }

    @Test fun `Kirby and discussions stay off until the status names them`() = runBlocking {
        assertNull(paper.api().status().kirbyConfigured)
        paper.status = { PaperJson.parseToJsonElement("""{"kirbyConfigured":true,"discussionConfigured":true}""").jsonObject }
        val status = paper.api().status()
        assertEquals(listOf(true, true), listOf(status.kirbyConfigured, status.discussionConfigured))
    }
}
