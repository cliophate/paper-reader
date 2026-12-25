package io.github.cliophate.paper.api

import io.github.cliophate.paper.data.api.PaperArticleLink
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class PaperServerTest {
    private fun parse(address: String, debug: Boolean = false) = PaperServer.parse(address, allowLoopbackHttp = debug)

    @Test fun `accepts an HTTPS origin and normalizes it`() {
        assertEquals("https://paper.example.org/", parse(" HTTPS://Paper.example.org ").address)
        assertEquals("https://paper.example.org:8443/", parse("https://paper.example.org:8443/").address)
        assertEquals("https://[::1]/", parse("https://[::1]").address)
    }

    @Test fun `rejects anything beyond an origin`() {
        for (address in listOf(
            "", "paper.example.org", "ftp://paper.example.org", "https://", "https://user@paper.example.org",
            "https://user:secret@paper.example.org", "https://paper.example.org/library", "https://paper.example.org/?a=1",
            "https://paper.example.org?", "https://paper.example.org#top", "https://paper.example.org:99999",
            "https://paper.example.org\\@evil.example", "https://paper example.org",
        )) {
            assertThrows(address, PaperError.InvalidServer::class.java) { parse(address) }
        }
    }

    @Test fun `allows HTTP only for loopback in debug builds`() {
        assertEquals("http://127.0.0.1:8080/", parse("http://127.0.0.1:8080", debug = true).address)
        assertEquals("http://localhost/", parse("http://localhost", debug = true).address)
        for (address in listOf("http://192.168.1.4", "http://paper.example.org", "http://localhost.example.org", "http://127.0.0.2")) {
            assertThrows(address, PaperError.InvalidServer::class.java) { parse(address, debug = true) }
        }
        assertThrows(PaperError.InvalidServer::class.java) { parse("http://localhost:8080", debug = false) }
    }

    @Test fun `the approval page stays on the server`() {
        val server = parse("https://paper.example.org")
        assertEquals("https://paper.example.org/authorize?request=abc", server.authorizationUrl("/authorize?request=abc").toString())
        assertEquals("https://paper.example.org/authorize?r=1", server.authorizationUrl("authorize?r=1").toString())
        for (path in listOf(
            "https://evil.example/authorize", "//evil.example/authorize", "/authorize#x", "/other", "/authorize/../admin",
            "\\\\evil.example/authorize", "/authorized", "javascript:alert(1)",
        )) {
            assertThrows(path, PaperError.InvalidResponse::class.java) { server.authorizationUrl(path) }
        }
    }

    @Test fun `queries keep plus signs and paths keep escaped slashes`() {
        val server = parse("https://paper.example.org")
        assertEquals("https://paper.example.org/api/entries?q=c%2B%2B", server.endpoint("/api/entries", listOf("q" to "c++")).toString())
        assertEquals("https://paper.example.org/api/entries/a%2Fb/labels", server.endpoint("/api/entries/a%2Fb/labels").toString())
    }

    @Test fun `icons need HTTPS and carry no credentials`() {
        val server = parse("https://paper.example.org")
        assertEquals("https://paper.example.org/feed-icons/a.png", server.iconUrl("/feed-icons/a.png").toString())
        assertEquals("https://cdn.example.net/a.png", server.iconUrl("https://cdn.example.net/a.png").toString())
        for (value in listOf(null, "", "http://cdn.example.net/a.png", "https://user:pw@cdn.example.net/a.png", "data:image/png;base64,AA")) {
            assertNull(value, server.iconUrl(value))
        }
    }

    @Test fun `recognizes article links on this server only`() {
        val server = parse("https://paper.example.org")
        fun link(value: String) = PaperArticleLink.parse(value, server)
        val article = PaperArticleLink.ByNumber(42)
        for (path in listOf("a/42", "starred/a/42", "recent/a/42", "feed/7/a/42", "feed/7/unread/a/42", "label/2/a/42", "collection/9/a/42")) {
            assertEquals(path, article, link("https://paper.example.org/$path"))
        }
        assertEquals(article, link("https://paper.example.org:443/a/42"))
        assertEquals(PaperArticleLink.ById("local:1/2"), link("https://paper.example.org/?entry=local%3A1%2F2"))
        for (value in listOf(
            "https://paper.example.org:8443/a/42", "http://paper.example.org/a/42", "https://other.example.org/a/42",
            "https://paper.example.org/a/0", "https://paper.example.org/a/x", "https://paper.example.org/x/a/42",
            "https://paper.example.org/a/1/a/42", "https://paper.example.org/settings",
        )) {
            assertNull(value, link(value))
        }
    }
}
