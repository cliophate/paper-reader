package io.github.cliophate.paper.auth

import io.github.cliophate.paper.FakePaper
import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.PaperApi
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperServer
import io.github.cliophate.paper.data.auth.Credential
import io.github.cliophate.paper.data.auth.DeviceSignIn
import io.github.cliophate.paper.data.auth.FileCredentialVault
import io.github.cliophate.paper.data.auth.Sealer
import io.github.cliophate.paper.data.auth.SessionFactory
import io.github.cliophate.paper.data.auth.SessionManager
import io.github.cliophate.paper.data.auth.SessionState
import io.github.cliophate.paper.eventually
import io.github.cliophate.paper.memoryStore
import io.github.cliophate.paper.testPreferences
import java.io.File
import javax.crypto.KeyGenerator
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class SessionManagerTest {
    @get:Rule val folder = TemporaryFolder()
    private val paper = FakePaper()
    private val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
    private val vaultFolder by lazy { folder.newFolder("session") }
    private val vault by lazy { FileCredentialVault(vaultFolder, Sealer { key }) }
    private val preferences by lazy { testPreferences(folder.root) }
    private val factory = Factory()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val sessions by lazy { manager() }

    private inner class Factory : SessionFactory {
        var wipes = 0
        var scheduled = false
        val created = mutableListOf<PaperSession>()
        override suspend fun create(api: PaperApi, onExpired: (PaperSession) -> Unit) =
            PaperSession(api, memoryStore(), preferences, flowOf(true), onExpired = onExpired).also { created += it }
        override suspend fun wipe() { wipes += 1 }
        override fun scheduleBackgroundSync() { scheduled = true }
        override fun cancelBackgroundSync() { scheduled = false }
    }

    private fun manager() = SessionManager(vault, factory, scope, connect = { server, token ->
        PaperApi(PaperServer.parse(server.address, allowLoopbackHttp = true), token)
    })

    private val signedOut get() = sessions.state.value as SessionState.SignedOut
    private val code = "c".repeat(43)

    /** Plays the browser: remembers the PKCE challenge and answers the exchange. */
    private fun approveSignIns(token: String = "synthetic-app-token") {
        paper.loginEnabled = true
        paper.tokens += token
        var challenge = ""
        paper.intercept = { path, _ ->
            val body = paper.bodies.lastOrNull { it.first == path }?.second.orEmpty()
            fun field(name: String) = Regex("\"$name\":\"([^\"]*)\"").find(body)?.groupValues?.get(1)
            when (path) {
                "/api/auth/device/start" -> {
                    challenge = field("codeChallenge")!!
                    assertEquals("Paper for Android", field("name"))
                    assertEquals(DeviceSignIn.REDIRECT_URI, field("redirectUri"))
                    FakePaper.json("""{"authorizeUrl":"/authorize?state=${field("state")}","expiresAt":${System.currentTimeMillis() + 300_000}}""")
                }
                "/api/auth/device/exchange" ->
                    if (field("code") == code && DeviceSignIn.challenge(field("codeVerifier")!!) == challenge) {
                        FakePaper.json("""{"id":"1","name":"Paper for Android","scope":"paper-app","token":"$token"}""")
                    } else {
                        FakePaper.error(400, "This code expired.")
                    }
                else -> null
            }
        }
    }

    private fun callback() = "${DeviceSignIn.REDIRECT_URI}?code=$code&state=${signedOut.approvalUrl!!.toHttpUrl().queryParameter("state")}"

    @After fun close() {
        runBlocking { factory.created.forEach { it.close() } }
        paper.close()
    }

    @Test fun `a server without login connects and says so`() = runBlocking {
        sessions.restore()
        sessions.signIn(paper.address)
        val active = sessions.state.value as SessionState.Active
        assertTrue(active.session.tokenless)
        assertTrue(active.showNoLoginNote)
        assertEquals(Credential(paper.address, null), vault.load())
        assertTrue(factory.scheduled)
        sessions.dismissNoLoginNote()
        assertFalse((sessions.state.value as SessionState.Active).showNoLoginNote)
    }

    @Test fun `browser approval signs in with PKCE`() = runBlocking {
        approveSignIns()
        sessions.signIn(paper.address)
        assertTrue(signedOut.approvalUrl!!.startsWith("${paper.address}authorize?state="))
        sessions.handleCallback(callback())
        val active = sessions.state.value as SessionState.Active
        assertEquals("synthetic-app-token", active.session.api.token)
        assertFalse(active.showNoLoginNote)
        assertEquals("synthetic-app-token", vault.load()!!.token)
        assertNull("The verifier is used once", vault.loadPending())
    }

    @Test fun `approval survives Android stopping the app`() = runBlocking {
        approveSignIns()
        sessions.signIn(paper.address)
        val callback = callback()
        val restarted = manager()
        restarted.restore()
        assertEquals(paper.address, (restarted.state.value as SessionState.SignedOut).address)
        restarted.handleCallback(callback)
        assertNotNull(restarted.session)
    }

    @Test fun `a forged callback changes nothing and the real one still works`() = runBlocking {
        approveSignIns()
        sessions.signIn(paper.address)
        val real = callback()
        sessions.handleCallback("${DeviceSignIn.REDIRECT_URI}?code=$code&state=forged")
        assertNull(sessions.session)
        assertEquals(PaperError.InvalidCallback().message, signedOut.issue)
        assertEquals(0, paper.count("/api/auth/device/exchange"))
        sessions.handleCallback(real)
        assertNotNull(sessions.session)
    }

    @Test fun `a callback nobody asked for is ignored`() = runBlocking {
        sessions.restore()
        sessions.handleCallback("${DeviceSignIn.REDIRECT_URI}?code=$code&state=x")
        assertNull(signedOut.issue)
        assertTrue(paper.requests.isEmpty())
    }

    @Test fun `cancelling forgets the request`() = runBlocking {
        approveSignIns()
        sessions.signIn(paper.address)
        val callback = callback()
        sessions.cancelSignIn()
        assertNull(signedOut.approvalUrl)
        sessions.handleCallback(callback)
        assertNull(sessions.session)
    }

    @Test fun `a token for another app is refused`() = runBlocking {
        approveSignIns()
        val approve = paper.intercept
        paper.intercept = { path, request ->
            if (path == "/api/auth/device/exchange") FakePaper.json("""{"token":"t","scope":"reader-sync"}""") else approve(path, request)
        }
        sessions.signIn(paper.address)
        sessions.handleCallback(callback())
        assertNull(sessions.session)
        assertEquals(PaperError.InvalidResponse().message, signedOut.issue)
        assertNull(vault.load())
    }

    @Test fun `a pasted token is checked before it is saved`() = runBlocking {
        paper.loginEnabled = true
        paper.tokens += "a-valid-synthetic-token"
        sessions.signInWithToken(paper.address, "two words of nonsense")
        assertEquals(PaperError.InvalidToken().message, signedOut.issue)
        sessions.signInWithToken(paper.address, "a-wrong-synthetic-token")
        assertEquals(PaperError.RejectedToken().message, signedOut.issue)
        assertNull(vault.load())
        sessions.signInWithToken(paper.address, " a-valid-synthetic-token\n")
        assertEquals("a-valid-synthetic-token", sessions.session!!.api.token)
    }

    @Test fun `expiry anywhere wipes the library and the token`() = runBlocking {
        paper.loginEnabled = true
        paper.tokens += "a-valid-synthetic-token"
        sessions.signInWithToken(paper.address, "a-valid-synthetic-token")
        val wipes = factory.wipes
        paper.tokens.clear()
        sessions.session!!.library.refresh()
        eventually { sessions.state.value is SessionState.SignedOut && factory.wipes > wipes }
        assertEquals(PaperError.ExpiredSignIn().message, signedOut.issue)
        assertEquals("The address stays for the next sign-in", paper.address, signedOut.address)
        assertNull(vault.load())
        assertFalse(factory.scheduled)
    }

    @Test fun `signing out keeps nothing`() = runBlocking {
        sessions.signIn(paper.address)
        val wipes = factory.wipes
        sessions.signOut()
        assertNull(sessions.session)
        assertNull(vault.load())
        assertEquals(wipes + 1, factory.wipes)
        assertTrue(vaultFolder.listFiles().orEmpty().isEmpty())
    }

    @Test fun `turning login on ends a tokenless session, turning it off drops the token`() = runBlocking {
        sessions.signIn(paper.address)
        paper.loginEnabled = true
        sessions.recheck()
        eventually { sessions.state.value is SessionState.SignedOut }

        paper.tokens += "a-valid-synthetic-token"
        sessions.signInWithToken(paper.address, "a-valid-synthetic-token")
        paper.loginEnabled = false
        sessions.recheck()
        assertTrue(sessions.session!!.tokenless)
        assertNull(vault.load()!!.token)
    }

    @Test fun `an unreachable server offers to reconnect without losing the session`() = runBlocking {
        vault.save(Credential(paper.address, "a-valid-synthetic-token"))
        paper.intercept = { _, _ -> FakePaper.error(502, "Bad gateway") }
        sessions.restore()
        assertTrue(signedOut.canReconnect)
        assertEquals("Bad gateway", signedOut.issue)
        paper.intercept = { _, _ -> null }
        sessions.restore()
        assertNotNull(sessions.session)
    }

    @Test fun `credentials are sealed, authenticated and bound to their file`() = runBlocking {
        vault.save(Credential("https://paper.example.org/", "synthetic-secret"))
        val file = File(vaultFolder, "credential")
        assertFalse(file.readBytes().decodeToString().contains("synthetic-secret"))
        val sealer = Sealer { key }
        val sealed = sealer.seal("x".toByteArray(), "credential")
        assertNotEquals(sealed.toList(), sealer.seal("x".toByteArray(), "credential").toList())
        assertEquals("x", sealer.open(sealed, "credential").decodeToString())
        assertThrows(java.security.GeneralSecurityException::class.java) { sealer.open(sealed, "sign-in") }

        file.writeBytes(file.readBytes().also { it[it.lastIndex] = (it.last() + 1).toByte() })
        assertNull("A tampered file reads as signed out", vault.load())
        assertFalse(file.exists())
    }
}
