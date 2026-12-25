package io.github.cliophate.paper.sync

import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.ReadingPosition
import io.github.cliophate.paper.data.api.ReadingReceipt
import io.github.cliophate.paper.data.api.ReadingReceipt.Status
import io.github.cliophate.paper.data.local.ReadingPositions
import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReadingPositionsTest {
    private val now = Instant.parse("2026-01-02T00:00:00.123456Z")

    private fun entry(id: String, position: Double? = null, date: String? = null) = Entry(
        id, "f", "F", "", id, excerpt = "", timestamp = 1, read = false, starred = false, readingMinutes = 1,
        readingPosition = position, lastReadAt = date,
    )

    @Test fun `opening takes the newest position it can see`() {
        val list = entry("a", 0.2, "2026-01-01T00:00:00.000Z")
        val article = entry("a", 0.7, "2026-01-01T00:05:00.000Z")
        val opened = ReadingPositions().opening(list, article)
        assertEquals(0.7, opened.position(list)!!, 0.0)
        assertEquals("2026-01-01T00:05:00.000Z", opened.base("a"))
    }

    @Test fun `an unsent edit wins until the server moves past its base`() {
        val base = "2026-01-01T00:00:00.000Z"
        val positions = ReadingPositions().merging(listOf(ReadingPosition("a", 0.2, base))).saving(0.5, "a", base, now)
        assertEquals(0.5, positions.position(entry("a", 0.2, base))!!, 0.0)
        val newer = positions.merging(listOf(ReadingPosition("a", 0.9, "2026-01-01T09:00:00.000Z")))
        assertEquals(0.9, newer.position(entry("a"))!!, 0.0)
        assertEquals(0.8, positions.position(entry("a", 0.8, "2026-01-01T10:00:00.000Z"))!!, 0.0)
        assertNull(ReadingPositions().position(entry("a")))
    }

    @Test fun `keeps the last two hundred edits in order`() {
        var positions = ReadingPositions()
        repeat(205) { positions = positions.saving(0.1, "a$it", null, now) }
        positions = positions.saving(2.0, "a10", null, now)
        assertEquals(200, positions.pending.size)
        assertNull(positions.pending("a4"))
        assertEquals("a10", positions.pending.last().id)
        assertEquals("Clamped", 1.0, positions.pending.last().position, 0.0)
        assertEquals("2026-01-02T00:00:00.123Z", positions.pending.last().updatedAt)
    }

    @Test fun `a full cache keeps the open article`() {
        val updates = (0 until 200).map { ReadingPosition("a$it", 0.1, "2026-02-01T00:00:00.%03dZ".format(it)) }
        val positions = ReadingPositions().merging(updates).opening(entry("old", 0.4, "2020-01-01T00:00:00.000Z"), entry("old"))
        assertEquals(200, positions.recent.size)
        assertEquals(0.4, positions.position(entry("old"))!!, 0.0)
        assertTrue("a0" !in positions.recent)
    }

    @Test fun `scrolling during a request stacks on the saved revision`() {
        val sent = ReadingPositions().saving(0.3, "a", null, now)
        val edit = sent.pending("a")!!
        val saved = ReadingReceipt("a", Status.saved, 0.3, "2026-01-02T00:00:01.000Z")
        assertTrue(sent.reconciling(saved, edit).pending.isEmpty())

        val moved = sent.saving(0.6, "a", null, now.plusSeconds(1)).reconciling(saved, edit)
        assertEquals("2026-01-02T00:00:01.000Z", moved.pending("a")!!.base)
        assertEquals(0.6, moved.pending("a")!!.position, 0.0)
    }

    @Test fun `conflicts and missing articles drop the edit`() {
        val sent = ReadingPositions().saving(0.3, "a", null, now)
        val edit = sent.pending("a")!!
        val conflict = sent.reconciling(ReadingReceipt("a", Status.conflict, 0.9, "2026-01-02T00:00:01.000Z"), edit)
        assertTrue(conflict.pending.isEmpty())
        assertEquals(0.9, conflict.position(entry("a"))!!, 0.0)
        val missing = sent.reconciling(ReadingReceipt("a", Status.missing), edit)
        assertTrue(missing.pending.isEmpty() && missing.recent.isEmpty())
        // A receipt for an older visit says nothing about the current one.
        assertEquals(sent, sent.reconciling(ReadingReceipt("a", Status.saved, 0.3, "x"), edit.copy(base = "other")))
    }
}
