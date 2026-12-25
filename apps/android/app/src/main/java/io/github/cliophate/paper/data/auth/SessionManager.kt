package io.github.cliophate.paper.data.auth

import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.PaperApi
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperServer
import io.github.cliophate.paper.data.api.ServerStatus.SignInMode
import io.github.cliophate.paper.data.api.userMessage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

sealed interface SessionState {
    data object Restoring : SessionState

    data class SignedOut(
        val address: String = "",
        val issue: String? = null,
        val working: Boolean = false,
        /** The approval page to open. It stays set until the callback arrives or the owner cancels. */
        val approvalUrl: String? = null,
        /** A saved session the server hasn't confirmed yet. */
        val canReconnect: Boolean = false,
    ) : SessionState

    data class Active(val session: PaperSession, val showNoLoginNote: Boolean = false) : SessionState
}

/** Creates sessions and removes what they leave on the device. */
interface SessionFactory {
    suspend fun create(api: PaperApi, onExpired: (PaperSession) -> Unit): PaperSession
    /** Deletes every cached library. Only called after its session has closed. */
    suspend fun wipe()
    fun scheduleBackgroundSync()
    fun cancelBackgroundSync()
}

class SessionManager(
    private val vault: CredentialVault,
    private val factory: SessionFactory,
    private val scope: CoroutineScope,
    private val connect: (PaperServer, String?) -> PaperApi = { server, token -> PaperApi(server, token) },
    private val now: () -> Long = System::currentTimeMillis,
) {
    private val mutable = MutableStateFlow<SessionState>(SessionState.Restoring)
    val state: StateFlow<SessionState> = mutable.asStateFlow()
    private val gate = Mutex()

    val session: PaperSession? get() = (mutable.value as? SessionState.Active)?.session

    // Launch

    suspend fun restore() = gate.withLock {
        if (session != null) return@withLock
        (mutable.value as? SessionState.SignedOut)?.let {
            // Background sync also lands here. Leave a half-finished sign-in alone.
            if (!it.canReconnect) return@withLock
            mutable.value = it.copy(issue = null, working = true, canReconnect = false)
        }
        val saved = try {
            vault.load()
        } catch (error: PaperError) {
            mutable.value = SessionState.SignedOut(issue = error.userMessage, canReconnect = true)
            return@withLock
        }
        if (saved == null) {
            // Finishes a sign-out that Android interrupted.
            factory.wipe()
            val pending = vault.loadPending()
            mutable.value = SessionState.SignedOut(address = pending?.server.orEmpty())
            return@withLock
        }
        val server = try {
            PaperServer.parse(saved.server)
        } catch (error: PaperError) {
            forget(error.userMessage)
            return@withLock
        }
        val api = connect(server, saved.token)
        val session = factory.create(api, ::expire)
        session.open()
        if (session.library.status.value.let { it.hasLocalLists && it.navigation != null }) {
            // Saved articles open without waiting for the server.
            activate(session)
            return@withLock
        }
        try {
            val status = api.status()
            val mode = status.signInMode()
            session.updateStatus(status)
            if (mode == SignInMode.DeviceFlow && api.token == null) throw PaperError.ExpiredSignIn()
            if (mode == SignInMode.Tokenless && api.token != null) {
                session.close()
                adoptTokenless(server)
            } else {
                activate(session)
            }
        } catch (_: PaperError.ExpiredSignIn) {
            session.close()
            forget(PaperError.ExpiredSignIn().userMessage)
        } catch (error: PaperError) {
            session.close()
            mutable.value = SessionState.SignedOut(saved.server, error.userMessage, canReconnect = true)
        }
    }

    /** The owner can turn login on or off while Paper is closed. Runs whenever Paper comes to the front. */
    suspend fun recheck() {
        val session = session ?: return
        try {
            val status = session.api.status()
            val mode = status.signInMode()
            if (this.session !== session) return
            session.updateStatus(status)
            if (mode == SignInMode.Tokenless && !session.tokenless) {
                gate.withLock {
                    if (this.session !== session) return
                    session.close()
                    adoptTokenless(session.api.server)
                }
            } else if (mode == SignInMode.DeviceFlow && session.tokenless) {
                expire(session)
            }
        } catch (_: PaperError.ExpiredSignIn) {
            expire(session)
        } catch (_: PaperError) {
            // Keep the session if the server is temporarily unreachable.
        }
    }

    // Sign-in

    suspend fun signIn(address: String) = attempt(address) {
        val server = PaperServer.parse(address)
        val api = connect(server, null)
        val mode = try {
            api.status().signInMode()
        } catch (_: PaperError.ExpiredSignIn) {
            // A server with login can require a session for /api/status.
            // Paper checks its capabilities again once it has a token.
            SignInMode.DeviceFlow
        }
        if (mode == SignInMode.Tokenless) {
            adopt(api)
            return@attempt
        }
        val verifier = DeviceSignIn.randomString()
        val state = DeviceSignIn.randomString()
        val request = api.startSignIn(DeviceSignIn.challenge(verifier), state)
        if (request.expiresAt <= now()) throw PaperError.ExpiredRequest()
        val url = server.authorizationUrl(request.authorizeUrl)
        vault.savePending(PendingSignIn(server.address, verifier, state, request.expiresAt))
        mutable.value = SessionState.SignedOut(server.address, approvalUrl = url.toString())
    }

    /** Finishes browser approval. A link that doesn't match leaves the pending request alone. */
    suspend fun handleCallback(callback: String) {
        if (session != null) return
        val pending = vault.loadPending() ?: return
        attempt(pending.server) {
            val code = DeviceSignIn.code(callback, pending.state)
            // One callback, one attempt. The server also accepts each code once.
            vault.savePending(null)
            val api = connect(PaperServer.parse(pending.server), null)
            finish(api.withToken(api.exchange(code, pending.verifier).token))
        }
    }

    suspend fun signInWithToken(address: String, token: String) = attempt(address) {
        val value = token.trim()
        if (!TOKEN.matches(value)) throw PaperError.InvalidToken()
        try {
            finish(connect(PaperServer.parse(address), value))
        } catch (_: PaperError.ExpiredSignIn) {
            throw PaperError.RejectedToken()
        }
    }

    suspend fun cancelSignIn(issue: String? = null) = gate.withLock {
        vault.savePending(null)
        (mutable.value as? SessionState.SignedOut)?.let {
            mutable.value = SessionState.SignedOut(it.address, issue)
        }
        Unit
    }

    private suspend fun finish(api: PaperApi) {
        val mode = api.status().signInMode()
        // Prove the token opens the library before saving it.
        if (mode == SignInMode.DeviceFlow) api.navigation(null)
        adopt(if (mode == SignInMode.Tokenless) api.withToken(null) else api)
    }

    private suspend fun attempt(address: String, block: suspend () -> Unit) = gate.withLock {
        if (session != null) return@withLock
        mutable.value = SessionState.SignedOut(address, working = true)
        try {
            block()
        } catch (error: CancellationException) {
            mutable.value = SessionState.SignedOut(address)
            throw error
        } catch (error: PaperError) {
            mutable.value = SessionState.SignedOut(address, error.userMessage)
        }
    }

    private suspend fun adoptTokenless(server: PaperServer) = adopt(connect(server, null))

    private suspend fun adopt(api: PaperApi) {
        // Another login or server must never see the previous library.
        factory.wipe()
        val session = factory.create(api, ::expire)
        session.open()
        vault.savePending(null)
        vault.save(Credential(api.server.address, api.token))
        activate(session, showNoLoginNote = api.token == null)
    }

    private fun activate(session: PaperSession, showNoLoginNote: Boolean = false) {
        session.start()
        factory.scheduleBackgroundSync()
        mutable.value = SessionState.Active(session, showNoLoginNote)
    }

    fun dismissNoLoginNote() {
        (mutable.value as? SessionState.Active)?.let { mutable.value = it.copy(showNoLoginNote = false) }
    }

    // Sign-out

    suspend fun signOut(message: String? = null) = gate.withLock { forget(message) }

    /** The server rejected the token. Nothing it protected may stay on the device. */
    private fun expire(session: PaperSession) {
        scope.launch {
            gate.withLock {
                if (this@SessionManager.session === session) forget(PaperError.ExpiredSignIn().userMessage)
            }
        }
    }

    private suspend fun forget(message: String?) {
        val current = session
        val address = current?.api?.server?.address ?: (mutable.value as? SessionState.SignedOut)?.address.orEmpty()
        factory.cancelBackgroundSync()
        vault.clear()
        mutable.value = SessionState.SignedOut(address, message)
        current?.close()
        factory.wipe()
    }

    private companion object {
        val TOKEN = Regex("[\\x21-\\x7e]{16,512}")
    }
}
