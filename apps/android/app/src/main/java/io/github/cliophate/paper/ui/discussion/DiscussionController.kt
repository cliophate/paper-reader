package io.github.cliophate.paper.ui.discussion

import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.Discussion
import io.github.cliophate.paper.data.api.DiscussionEvent
import io.github.cliophate.paper.data.api.DiscussionQuestion
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.userMessage
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.plus

data class DiscussionTarget(val entryId: String, val fullText: Boolean, val quote: String = "")

data class DiscussionState(
    val target: DiscussionTarget,
    val provider: Discussion.Provider? = null,
    val discussion: Discussion? = null,
    val question: String = "",
    val quote: String = target.quote,
    val sending: Boolean = false,
    val reconnecting: Boolean = false,
    val issue: String? = null,
) {
    val tooLong: Boolean get() = question.length > Discussion.MAX_QUESTION || quote.length > Discussion.MAX_QUOTE
    val canSend: Boolean get() = !sending && !tooLong && question.isNotBlank() && discussion?.busy == false

    /** The conversation still uses the text it was started with. */
    val differentVersion: Boolean
        get() = discussion != null && discussion.source.kind != (if (target.fullText) "fulltext" else "feed")
}

/** One open discussion. It follows the server's event stream while the sheet is on screen. */
class DiscussionController(private val session: PaperSession, dispatcher: CoroutineDispatcher = Dispatchers.Default) {
    private val scope: CoroutineScope = session.scope + dispatcher.limitedParallelism(1)
    private val api get() = session.api

    private val mutable = MutableStateFlow<DiscussionState?>(null)

    /** Null while no discussion is open. */
    val state: StateFlow<DiscussionState?> = mutable.asStateFlow()

    private var connection: Job? = null
    private var question: DiscussionQuestion? = null

    fun open(target: DiscussionTarget) {
        question = null
        mutable.value = DiscussionState(target)
    }

    fun close() {
        disconnect()
        mutable.value = null
    }

    /** The sheet calls this while it is visible, so no connection stays open in the background. */
    fun connect() {
        if (connection?.isActive == true) return
        val target = mutable.value?.target ?: return
        connection = scope.launch { follow(target) }
    }

    fun disconnect() {
        connection?.cancel()
        connection = null
    }

    private suspend fun follow(target: DiscussionTarget) {
        guarded {
            if (mutable.value?.discussion == null) {
                change { it.copy(issue = null) }
                val (provider, discussion) = api.openDiscussion(target.entryId, target.fullText)
                change { it.copy(provider = provider, discussion = discussion) }
            }
            while (mutable.value?.discussion != null) {
                try {
                    api.discussionEvents(target.entryId).collect(::receive)
                } catch (error: PaperError.ExpiredSignIn) {
                    throw error
                } catch (_: PaperError) {
                    change { it.copy(reconnecting = it.discussion != null) }
                }
                delay(RECONNECT)
            }
        }
    }

    private fun receive(event: DiscussionEvent) = change { state ->
        when (event) {
            is DiscussionEvent.Delta -> state.copy(reconnecting = false, discussion = state.discussion?.applying(event))
            is DiscussionEvent.Snapshot -> if (event.discussion == null) {
                state.copy(
                    reconnecting = false, discussion = null,
                    issue = "This discussion was deleted. Open it again to start over.",
                )
            } else {
                accepting(state.copy(reconnecting = false), event.discussion)
            }
        }
    }

    /** A reply to a request can be older than what the stream already delivered. */
    private fun accepting(state: DiscussionState, next: Discussion): DiscussionState {
        val current = state.discussion
        return if (next.entryId != state.target.entryId || current == null || current.revision > next.revision) state
        else state.copy(discussion = next)
    }

    fun setQuestion(value: String) = change { if (it.sending) it else it.copy(question = value) }
    fun removeQuote() = change { if (it.sending) it else it.copy(quote = "") }

    fun send() {
        val current = mutable.value?.takeIf { it.canSend } ?: return
        change { it.copy(sending = true, issue = null) }
        val body = question?.takeIf { it.question == current.question && it.quote == current.quote }
            ?: DiscussionQuestion(current.target.entryId, UUID.randomUUID().toString(), current.question, current.quote)
        question = body
        scope.launch {
            guarded {
                val next = api.ask(body)
                question = null
                change { if (it.target === current.target) accepting(it, next).copy(question = "", quote = "") else it }
            }
            change { if (it.target === current.target) it.copy(sending = false) else it }
        }
    }

    fun stop() {
        val entryId = mutable.value?.target?.entryId ?: return
        scope.launch { guarded { api.stopDiscussion(entryId) } }
    }

    fun delete() {
        val current = mutable.value?.takeIf { !it.sending } ?: return
        change { it.copy(sending = true, issue = null) }
        scope.launch {
            guarded {
                api.deleteDiscussion(current.target.entryId)
                if (mutable.value?.target === current.target) close()
            }
            change { if (it.target === current.target) it.copy(sending = false) else it }
        }
    }

    private fun change(transform: (DiscussionState) -> DiscussionState) = mutable.update { it?.let(transform) }

    private suspend fun guarded(block: suspend () -> Unit) {
        try {
            block()
        } catch (error: CancellationException) {
            throw error
        } catch (_: PaperError.ExpiredSignIn) {
            session.library.expired()
        } catch (error: Exception) {
            change { it.copy(issue = error.userMessage) }
        }
    }

    private companion object {
        const val RECONNECT = 2_000L
    }
}
