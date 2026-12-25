package io.github.cliophate.paper.data.local

import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.ReadingEdit
import io.github.cliophate.paper.data.api.ReadingPosition
import io.github.cliophate.paper.data.api.ReadingReceipt
import java.time.Instant
import java.time.temporal.ChronoUnit
import kotlinx.serialization.Serializable

/**
 * The server's recent positions and the ones this device still has to send.
 * [pending] keeps edit order, because timestamps can tie during quick navigation.
 */
@Serializable
data class ReadingPositions(
    val recent: Map<String, ReadingPosition> = emptyMap(),
    val pending: List<ReadingEdit> = emptyList(),
) {
    fun pending(id: String): ReadingEdit? = pending.firstOrNull { it.id == id }

    /** Drops what the server can send again. Unsent positions stay. */
    fun clearingCache() = copy(recent = emptyMap())

    fun merging(updates: List<ReadingPosition>, keeping: String? = null): ReadingPositions {
        val merged = recent.toMutableMap()
        for (update in updates) {
            if (update.updatedAt > (merged[update.entryId]?.updatedAt ?: "")) merged[update.entryId] = update
        }
        if (merged.size <= LIMIT) return copy(recent = merged)
        val opened = keeping?.let(merged::remove)
        val newest = merged.values.sortedByDescending { it.updatedAt }.take(if (opened == null) LIMIT else LIMIT - 1)
        return copy(recent = (newest + listOfNotNull(opened)).associateBy { it.entryId })
    }

    /** Takes in the positions the list and the article carry before one is chosen. */
    fun opening(entry: Entry, article: Entry): ReadingPositions = merging(
        listOf(entry, article).mapNotNull { summary ->
            val position = summary.readingPosition ?: return@mapNotNull null
            val date = summary.lastReadAt ?: return@mapNotNull null
            ReadingPosition(entry.id, position, date)
        },
        keeping = entry.id,
    )

    fun position(entry: Entry): Double? {
        val serverDate = entry.lastReadAt ?: ""
        val saved = recent[entry.id]
        val latest = maxOf(serverDate, saved?.updatedAt ?: "")
        val edit = pending(entry.id)
        return when {
            edit != null && (edit.base ?: "") >= latest -> edit.position
            saved != null && saved.updatedAt >= serverDate -> saved.position
            else -> entry.readingPosition
        }
    }

    fun base(id: String): String? = recent[id]?.updatedAt ?: pending(id)?.base

    fun saving(position: Double, id: String, base: String?, now: Instant = Instant.now()): ReadingPositions {
        val edit = ReadingEdit(id, position.coerceIn(0.0, 1.0), now.truncatedTo(ChronoUnit.MILLIS).toString(), base)
        return copy(pending = (pending.filter { it.id != id } + edit).takeLast(LIMIT))
    }

    fun reconciling(receipt: ReadingReceipt, sent: ReadingEdit): ReadingPositions {
        val current = pending(sent.id)?.takeIf { it.base == sent.base } ?: return this
        val merged = if (receipt.updatedAt != null && receipt.position != null) {
            merging(listOf(ReadingPosition(sent.id, receipt.position, receipt.updatedAt)))
        } else {
            copy(recent = recent - sent.id)
        }
        // A scroll during the request belongs on top of our own successful write.
        return if (current != sent && receipt.status == ReadingReceipt.Status.saved) {
            merged.copy(pending = pending.map { if (it.id == sent.id) current.copy(base = receipt.updatedAt) else it })
        } else {
            merged.copy(pending = pending.filter { it.id != sent.id })
        }
    }

    companion object {
        const val LIMIT = 200
    }
}
