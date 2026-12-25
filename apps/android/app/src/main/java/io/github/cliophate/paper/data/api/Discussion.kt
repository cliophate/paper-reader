package io.github.cliophate.paper.data.api

import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.nullable

/** A saved conversation about one article. The server keeps the article text it was started with. */
@Serializable
data class Discussion(
    val entryId: String,
    val revision: Long,
    val source: Source,
    val messages: List<Message>,
) {
    @Serializable
    data class Provider(val provider: String, val model: String) {
        val name: String get() = if (provider == "codex") "Codex worker" else "OpenAI-compatible API"
    }

    @Serializable
    data class Source(
        val title: String,
        val warning: String = "",
        val kind: String = "feed",
        val paragraphs: List<Paragraph> = emptyList(),
    )

    @Serializable
    data class Paragraph(val id: String, val text: String)

    @Serializable
    data class Message(
        val id: String,
        val role: String,
        val text: String,
        val status: String,
        val quote: String? = null,
        val error: String? = null,
    ) {
        val running: Boolean get() = status == "running"
    }

    val busy: Boolean get() = messages.any { it.running }

    /** Adds streamed text. A delta that skips a revision waits for the next snapshot instead. */
    fun applying(event: DiscussionEvent.Delta): Discussion {
        val last = messages.lastOrNull() ?: return this
        if (event.entryId != entryId || event.revision != revision + 1 || last.id != event.messageId || !last.running) return this
        return copy(revision = event.revision, messages = messages.dropLast(1) + last.copy(text = last.text + event.delta))
    }

    companion object {
        const val MAX_QUESTION = 4_000
        const val MAX_QUOTE = 6_000
    }
}

sealed interface DiscussionEvent {
    /** Null once someone deletes the discussion. */
    data class Snapshot(val discussion: Discussion?) : DiscussionEvent

    @Serializable
    data class Delta(val entryId: String, val revision: Long, val messageId: String, val delta: String) : DiscussionEvent
}

/** Reads Paper's event stream, which sends one JSON data line per event. Comment lines keep it alive. */
class DiscussionEventParser {
    private var delta = false

    fun line(line: String): DiscussionEvent? {
        if (line.startsWith("event:")) delta = line.substringAfter(':').trim() == "delta"
        if (!line.startsWith("data:")) return null
        val data = line.substringAfter(':').trim()
        val isDelta = delta
        delta = false
        return try {
            if (isDelta) PaperJson.decodeFromString(DiscussionEvent.Delta.serializer(), data)
            else DiscussionEvent.Snapshot(PaperJson.decodeFromString(Discussion.serializer().nullable, data))
        } catch (_: IllegalArgumentException) {
            throw PaperError.InvalidResponse()
        }
    }
}

/** A question keeps its [requestId] when it is sent again, so a lost reply never asks twice. */
@Serializable
data class DiscussionQuestion(val entryId: String, val requestId: String, val question: String, val quote: String)

@Serializable
data class ViewCount(val count: Int, val capped: Boolean = false)
