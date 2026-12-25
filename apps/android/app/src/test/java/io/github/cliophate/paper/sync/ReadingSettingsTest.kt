package io.github.cliophate.paper.sync

import io.github.cliophate.paper.FakePaper
import io.github.cliophate.paper.data.api.FullTextMode
import io.github.cliophate.paper.data.api.PaperJson
import io.github.cliophate.paper.data.api.ReaderColumn
import io.github.cliophate.paper.data.api.ReaderFont
import io.github.cliophate.paper.data.api.ReadingKey
import io.github.cliophate.paper.data.api.ReadingPreferences
import io.github.cliophate.paper.data.sync.ReadingSettings
import io.github.cliophate.paper.testPreferences
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class ReadingSettingsTest {
    @get:Rule val folder = TemporaryFolder()
    private val paper = FakePaper()
    private val preferences by lazy { testPreferences(folder.root) }
    private val settings by lazy { ReadingSettings(paper.api(), preferences) }
    @After fun close() = paper.close()

    private fun snapshot(revision: Int, vararg values: Pair<String, String>, store: String = "s", applied: String = "{}") = """{
        "storeId":"$store","revision":$revision,"generation":0,"appliedTokens":$applied,"values":{${
        values.joinToString(",") { (key, value) -> """"$key":{"value":"$value","revision":$revision,"token":"t$revision"}""" }}}}"""

    private fun serve(get: String, vararg patches: Pair<Int, String>) {
        val replies = patches.toMutableList()
        paper.intercept = { path, request ->
            if (path != "/api/settings/reading") null
            else if (request.method == "GET") FakePaper.json(get)
            else replies.removeAt(0).let { FakePaper.json(it.second, it.first) }
        }
    }

    private fun write(index: Int) = PaperJson.parseToJsonElement(paper.bodies[index].second).jsonObject

    @Test fun `reads current and legacy values`() {
        fun value(key: ReadingKey, name: String, value: String) =
            ReadingPreferences(values = mapOf(name to ReadingPreferences.Setting(value, 1, "t"))).value(key)
        assertEquals("1.5", value(ReadingKey.LineHeight, "spacing", "compact"))
        assertEquals("1.9", value(ReadingKey.LineHeight, "spacing", "spacious"))
        assertEquals("2.2", value(ReadingKey.LineHeight, "lineHeight", "2.2"))
        assertEquals("1.7", value(ReadingKey.LineHeight, "lineHeight", "9"))
        assertEquals("medium", value(ReadingKey.ColumnWidth, "width", "narrow"))
        assertEquals("extra-large", value(ReadingKey.ColumnWidth, "width", "wide"))
        assertEquals("literata", value(ReadingKey.Font, "font", "papyrus"))
        assertEquals("automatic", value(ReadingKey.MarkRead, "markRead", "sometimes"))
        assertEquals("always", value(ReadingKey.FullText("f"), "fullText:f", "always"))
    }

    @Test fun `fetches automatically only when asked or learned`() {
        assertTrue(FullTextMode.Always.shouldFetch(false))
        assertTrue(FullTextMode.Auto.shouldFetch(true))
        assertFalse(FullTextMode.Auto.shouldFetch(false))
        assertFalse(FullTextMode.Never.shouldFetch(true))
    }

    @Test fun `a change is written against the token it replaces`() = runBlocking {
        serve(snapshot(4, "font" to "inter", "markRead" to "manual"), 200 to snapshot(5, "font" to "alegreya", "markRead" to "manual"))
        settings.set(ReadingKey.Font, "alegreya")
        val body = write(0)
        assertEquals("""{"font":"t4"}""", body["base"].toString())
        assertEquals("""{"font":"alegreya"}""", body["values"].toString())
        assertEquals("edit", body["action"]!!.jsonPrimitive.content)
        assertEquals(4, body["knownRevision"]!!.jsonPrimitive.int)
        assertTrue(Regex("[a-f0-9]{32}").matches(body["device"]!!.jsonPrimitive.content))
        assertTrue(Regex("[a-f0-9]{32}").matches(body["writer"]!!.jsonPrimitive.content))
        val state = settings.current.value
        assertEquals(ReaderFont.Alegreya, state.font)
        assertTrue(state.pending.isEmpty())
        assertNull(state.issue)
    }

    @Test fun `a first value uses none as its base and sequences rise`() = runBlocking {
        serve(snapshot(0), 200 to snapshot(1, "columnWidth" to "small"), 200 to snapshot(2, "columnWidth" to "large"))
        settings.set(ReadingKey.ColumnWidth, "small")
        settings.set(ReadingKey.ColumnWidth, "large")
        assertEquals("""{"columnWidth":"none"}""", write(0)["base"].toString())
        assertEquals("""{"columnWidth":"t1"}""", write(1)["base"].toString())
        assertEquals(listOf(1, 2), listOf(0, 1).map { write(it)["sequence"]!!.jsonPrimitive.int })
        assertEquals(ReaderColumn.Large, settings.current.value.column)
    }

    @Test fun `a conflict adopts the other device's choice`() = runBlocking {
        val latest = snapshot(6, "font" to "source")
        serve(snapshot(5, "font" to "inter"), 409 to """{"error":"Changed elsewhere.","code":"reading-conflict","snapshot":$latest}""")
        settings.set(ReadingKey.Font, "alegreya")
        assertEquals(ReaderFont.SourceSans, settings.current.value.font)
        assertEquals("Changed elsewhere.", settings.current.value.issue)
        assertTrue(settings.current.value.pending.isEmpty())
    }

    @Test fun `an unexplained conflict can't loop`() = runBlocking {
        serve(snapshot(5, "font" to "inter"), 409 to """{"error":"No."}""")
        settings.set(ReadingKey.Font, "alegreya")
        assertEquals(1, paper.bodies.size)
        assertEquals(ReaderFont.Inter, settings.current.value.font)
    }

    @Test fun `the last known auto-read choice applies before the server answers`() = runBlocking {
        serve(snapshot(1, "markRead" to "manual"))
        settings.sync()
        assertFalse(settings.current.value.autoMarkRead)
        val restarted = ReadingSettings(paper.api(), preferences)
        restarted.restore()
        assertFalse(restarted.current.value.autoMarkRead)
        assertFalse(restarted.current.value.markReadKnown)
        paper.intercept = { _, _ -> FakePaper.error(503, "Down") }
        restarted.sync()
        assertTrue(restarted.current.value.markReadKnown)
        assertFalse(restarted.current.value.autoMarkRead)
    }

    @Test fun `a failed write stays pending`() = runBlocking {
        serve(snapshot(1), 503 to """{"error":"Down"}""", 200 to snapshot(2, "font" to "inter"))
        settings.set(ReadingKey.Font, "inter")
        assertEquals("Couldn't save reader settings. Down", settings.current.value.issue)
        assertEquals(ReaderFont.Inter, settings.current.value.font)
        settings.sync()
        assertTrue(settings.current.value.pending.isEmpty())
    }
}
