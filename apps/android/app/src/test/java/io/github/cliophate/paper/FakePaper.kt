package io.github.cliophate.paper

import android.content.Context
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cliophate.paper.data.api.Discussion
import io.github.cliophate.paper.data.api.LibraryAnnotation
import io.github.cliophate.paper.data.api.LibraryAnnotationPage
import io.github.cliophate.paper.data.api.PaperApi
import io.github.cliophate.paper.data.api.PaperJson
import io.github.cliophate.paper.data.api.PaperServer
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.local.AppPreferences
import io.github.cliophate.paper.data.local.OfflineStore
import io.github.cliophate.paper.data.local.OfflineWindow
import io.github.cliophate.paper.data.local.PaperDatabase
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.double
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlinx.serialization.json.put
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest

/**
 * A small Paper server with synthetic articles. It follows the contracts in src/server/index.ts:
 * revision-checked state writes, change cursors, tied timestamps and conditional requests.
 */
class FakePaper : Dispatcher(), AutoCloseable {
    class Story(
        val id: String, val number: Long, val feed: String, var read: Boolean, var starred: Boolean,
        val timestamp: Long, var revision: Long = 1, var modified: Long = 0, var labels: Set<Int> = emptySet(),
        var body: String = "<p>Body of $id</p>", var kind: String = "article",
    )

    val web = MockWebServer()
    val stories = linkedMapOf<String, Story>()
    val deleted = mutableListOf<Pair<String, Long>>()
    val feeds = linkedMapOf("feed:1" to "Field Notes", "feed:2" to "Tidewatch")
    val folders = linkedMapOf("folder:1" to ("Coast" to listOf("feed:1")))
    val views = linkedMapOf<String, String>()
    val labels = linkedMapOf(2 to "Coastal surveys")

    /** Highlights and notes, oldest first, with the IDs the server gave out per client ID. */
    val annotations = CopyOnWriteArrayList<LibraryAnnotation>()
    private val receipts = mutableMapOf<String, Long>()
    private var nextAnnotation = 40L
    var annotationPage = 50

    /** Null until something opens a discussion. */
    @Volatile var discussion: Discussion? = null
    /** Raw lines for the next event stream. */
    @Volatile var events = ""
    val positions = mutableMapOf<String, Pair<Double, String>>()
    val requests = CopyOnWriteArrayList<String>()
    val bodies = CopyOnWriteArrayList<Pair<String, String>>()

    var loginEnabled = false
    var tokens = mutableSetOf<String>()
    var clock = 1_000L
    var resetBefore = 0L
    var order = "newest"
    var syncSupported = true
    var maxPage = 500
    var status: JsonObject.() -> Map<String, JsonElement> = { emptyMap() }

    /** Return a response to override one request, for example to inject a failure. */
    @Volatile var intercept: (path: String, request: RecordedRequest) -> MockResponse? = { _, _ -> null }

    init {
        web.dispatcher = this
        web.start()
    }

    val address: String get() = "http://127.0.0.1:${web.port}/"
    val server: PaperServer get() = PaperServer.parse(address, allowLoopbackHttp = true)
    fun api(token: String? = null) = PaperApi(server, token)
    override fun close() = web.close()

    fun add(
        id: String, feed: String = "feed:1", read: Boolean = false, starred: Boolean = false,
        timestamp: Long = 1_700_000_000_000 + stories.size * 60_000L, labels: Set<Int> = emptySet(),
    ) = Story(id, stories.size + 1L, feed, read, starred, timestamp, modified = ++clock, labels = labels)
        .also { stories[id] = it }

    fun edit(id: String, change: Story.() -> Unit) = stories.getValue(id).run {
        change()
        revision += 1
        modified = ++clock
    }

    fun delete(id: String) {
        stories.remove(id)
        deleted += id to ++clock
    }

    fun count(path: String) = requests.count { it.substringAfter(' ').substringBefore('?') == path }

    override fun dispatch(request: RecordedRequest): MockResponse = synchronized(this) {
        val path = request.url.encodedPath
        requests += "${request.method} ${request.target}"
        val body = request.body?.utf8().orEmpty()
        if (body.isNotEmpty()) bodies += path to body
        intercept(path, request)?.let { return it }
        val public = path.startsWith("/api/auth/device/")
        if (loginEnabled && !public && request.headers["Authorization"]?.removePrefix("Bearer ") !in tokens) {
            return error(401, "Sign in to Paper.", "login-required")
        }
        val input = runCatching { PaperJson.parseToJsonElement(body).jsonObject }.getOrDefault(JsonObject(emptyMap()))
        route(path, request, input)
    }

    private fun route(path: String, request: RecordedRequest, input: JsonObject): MockResponse {
        fun query(name: String) = request.url.queryParameter(name)
        return when {
            path == "/api/status" -> json(status())
            path == "/api/navigation" -> conditional(request, navigation())
            path == "/api/sync/changes" && !syncSupported -> error(404, "Not found")
            path == "/api/sync/changes" -> changes(request, query("since")!!.toLong(), query("afterLinkNumber")?.toLong() ?: 0, query("limit")!!.toInt())
            path == "/api/entries" -> entries(request)
            path == "/api/reading" -> json(JsonArray(stories.values.filter { it.read }.map(::summary)))
            path == "/api/reading/batch" -> json(readingBatch(input))
            path == "/api/entries/item" -> stories[input.text("id")]?.let { json(buildJsonObject { put("entry", article(it)) }) }
                ?: error(404, "Paper could not find this article")
            path == "/api/entries/offline-state" -> json(buildJsonObject {
                put("states", buildJsonObject {
                    input["ids"]!!.jsonArray.forEach { put(it.jsonPrimitive.content, stories[it.jsonPrimitive.content]?.let(::state) ?: JsonNull) }
                })
            })
            path == "/api/entries/state" -> write(input)
            path == "/api/streams/mark-read" -> {
                val ids = stories.values.filter { !it.read }.map { it.id }
                ids.forEach { edit(it) { read = true } }
                json(buildJsonObject { put("ok", true); put("count", ids.size); put("undoToken", "undo-1") })
            }
            path == "/api/undo" -> {
                stories.keys.forEach { edit(it) { read = false } }
                json(buildJsonObject { put("ok", true) })
            }
            path == "/api/streams/order" -> {
                order = input.text("order")
                json(buildJsonObject { put("ok", true); put("order", order) })
            }
            path == "/api/settings/reading" -> json(buildJsonObject {
                put("revision", 1); put("generation", 0); put("values", JsonObject(emptyMap()))
            })
            path == "/api/views/counts" -> json(buildJsonObject {
                views.keys.forEach { put(it, buildJsonObject { put("count", stories.values.count { story -> !story.read }); put("capped", false) }) }
            })
            path == "/api/annotations" && request.method == "GET" -> annotationPage(request)
            path == "/api/annotations" -> annotate(input)
            path.startsWith("/api/annotations/") -> changeAnnotation(path.substringAfterLast('/').toLong(), request, input)
            path == "/api/notes" -> json("""{"ok":true,"result":{"id":"1","panelUrl":"https://kirby.example.org/panel/1","url":""}}""", 201)
            path == "/api/discussion" && request.method == "DELETE" -> {
                discussion = null
                json(buildJsonObject { put("ok", true) })
            }
            path == "/api/discussion" && request.method == "POST" -> {
                discussion = Discussion(
                    input.text("entryId"), 1,
                    Discussion.Source("Title", kind = "feed", paragraphs = listOf(Discussion.Paragraph("P1", "The tide turns at noon."))),
                    emptyList(),
                )
                json(PaperJson.encodeToJsonElement(discussion!!))
            }
            path == "/api/discussion" -> json(buildJsonObject {
                put("enabled", true)
                put("provider", buildJsonObject { put("provider", "openai"); put("model", "test-model") })
                put("discussion", discussion?.let { PaperJson.encodeToJsonElement(it) } ?: JsonNull)
            })
            path == "/api/discussion/message" -> {
                val before = discussion!!
                val id = input.text("requestId")
                if (before.messages.none { it.id == id }) {
                    discussion = before.copy(
                        revision = before.revision + 1,
                        messages = before.messages + Discussion.Message(id, "user", input.text("question"), "complete", input.text("quote")) +
                            Discussion.Message("$id-reply", "assistant", "", "running"),
                    )
                }
                json(PaperJson.encodeToJsonElement(discussion!!))
            }
            path == "/api/discussion/stop" -> json(buildJsonObject { put("ok", true) })
            path == "/api/discussion/events" -> MockResponse.Builder().setHeader("Content-Type", "text/event-stream; charset=utf-8")
                .body("data: ${discussion?.let { PaperJson.encodeToString(Discussion.serializer(), it) } ?: "null"}\n\n$events").build()
            path == "/api/fulltext" -> json(buildJsonObject {
                put("contentHtml", "<p>Full text</p>"); put("byline", "Extracted"); put("excerpt", ""); put("readingMinutes", 9)
            })
            else -> error(404, "Not found")
        }
    }

    private fun annotationPage(request: RecordedRequest): MockResponse {
        val before = request.url.queryParameter("before")?.toLong() ?: Long.MAX_VALUE
        val entry = request.url.queryParameter("entryId")
        val term = request.url.queryParameter("q").orEmpty().lowercase()
        val rows = annotations.sortedByDescending { it.id }.filter { row ->
            row.id < before && (entry == null || row.entryId == entry) &&
                listOf(row.note, row.title, row.anchor?.quote?.exact.orEmpty()).any { it.lowercase().contains(term) }
        }
        val items = rows.take(annotationPage)
        val parents = items.mapNotNull { row -> row.parentId?.takeIf { id -> items.none { it.id == id } } }
            .associateWith { id -> annotations.first { it.id == id }.anchor!! }
        return json(PaperJson.encodeToJsonElement(
            LibraryAnnotationPage(items, parents, items.lastOrNull()?.id.takeIf { rows.size > items.size }),
        ))
    }

    private fun annotate(input: JsonObject): MockResponse {
        val client = input.text("clientId")
        receipts[client]?.let { return json(buildJsonObject { put("id", it) }) }
        val id = nextAnnotation++
        receipts[client] = id
        val parent = input["parentId"]?.jsonPrimitive?.long
        if (parent != null) {
            if (annotations.none { it.id == parent }) return error(404, "Highlight not found in this article.")
            bump(parent)
        }
        val entry = input.text("entryId")
        annotations += LibraryAnnotation(
            id, entry, parent, input["anchor"]?.let { PaperJson.decodeFromJsonElement(PassageAnchor.serializer(), it) },
            input["note"]?.jsonPrimitive?.content.orEmpty(), "2026-01-01T00:00:00.000Z", "Title of $entry", "Alex Example",
            "2026-01-01T00:00:00.000Z", "https://example.org/$entry", 1,
        )
        return json(buildJsonObject { put("id", id) }, 201)
    }

    private fun bump(id: Long) = annotations.replaceAll { if (it.id == id) it.copy(revision = it.revision!! + 1) else it }

    private fun changeAnnotation(id: Long, request: RecordedRequest, input: JsonObject): MockResponse {
        val row = annotations.firstOrNull { it.id == id } ?: return error(404, "Annotation not found.")
        val edit = request.method == "PATCH"
        val revision = if (edit) input["revision"]!!.jsonPrimitive.long else request.url.queryParameter("revision")!!.toLong()
        if (row.revision != revision) return error(409, "This annotation changed. Reopen your notes before trying again.")
        if (edit) annotations.replaceAll { if (it.id == id) it.copy(note = input.text("note"), revision = revision + 1) else it }
        else annotations.removeAll { it.id == id || it.parentId == id }
        row.parentId?.let(::bump)
        return json(buildJsonObject { put("ok", true) })
    }

    fun status(): JsonObject {
        val base = buildJsonObject {
            put("apiVersion", 1)
            put("serverVersion", "0.0.0-test")
            put("auth", buildJsonObject { put("enabled", loginEnabled); put("bearerTokens", true); put("pkceDeviceFlow", true) })
        }
        return JsonObject(base + base.status())
    }

    private fun navigation() = buildJsonObject {
        val unread = stories.values.filter { !it.read }
        put("unread", unread.size)
        put("starred", stories.values.count { it.starred })
        fun feed(id: String) = buildJsonObject {
            put("id", id); put("title", feeds[id]); put("url", "https://example.org/$id"); put("unread", unread.count { it.feed == id })
        }
        put("folders", JsonArray(folders.map { (id, folder) ->
            val (title, members) = folder
            buildJsonObject {
                put("id", id); put("title", title); put("unread", unread.count { it.feed in members })
                put("feeds", JsonArray(members.map(::feed)))
            }
        }))
        val filed = folders.values.flatMap { it.second }
        put("uncategorized", JsonArray(feeds.keys.filter { it !in filed }.map(::feed)))
        put("savedViews", JsonArray(views.map { (id, title) ->
            buildJsonObject { put("id", id); put("title", title); put("query", "") }
        }))
        put("labels", labelRows(unread))
    }

    private fun labelRows(unread: List<Story> = emptyList()) = JsonArray(labels.map { (id, title) ->
        buildJsonObject { put("id", id); put("title", title); put("unreadCount", unread.count { id in it.labels })
            put("count", stories.values.count { id in it.labels }) }
    })

    private fun changes(request: RecordedRequest, since: Long, after: Long, limit: Int): MockResponse {
        val now = clock + 1
        val rows = (stories.values.map { Triple(it.modified, it.number, it.id) } +
            deleted.map { Triple(it.second, 0L, it.first) })
            .filter { compareValuesBy(it, Triple(since, after, ""), { row -> row.first }, { row -> row.second }) > 0 }
            .sortedWith(compareBy({ it.first }, { it.second })).take(minOf(limit, maxPage))
        val more = rows.size == minOf(limit, maxPage)
        val page = buildJsonObject {
            put("entries", JsonArray(rows.mapNotNull { stories[it.third] }.map { story ->
                JsonObject(state(story) + buildJsonObject {
                    put("id", story.id); put("feedId", story.feed); put("linkNumber", story.number)
                    put("labelIds", JsonArray(story.labels.map(::JsonPrimitive)))
                })
            }))
            put("deletedEntryIds", JsonArray(rows.filter { it.third !in stories }.map { JsonPrimitive(it.third) }))
            put("labels", labelRows())
            put("reset", since != 0L && since < resetBefore)
            put("serverTimeMs", now)
            put("cursor", if (more) rows.last().first else now)
            put("cursorLinkNumber", if (more) rows.last().second else 0)
            put("hasMore", more)
        }
        // Like the server, an idle poll keeps its tag while the clock moves on.
        val content = JsonObject(page - setOf("serverTimeMs", "cursor")).toString().hashCode()
        return if (request.headers["If-None-Match"] == "\"$content\"") MockResponse(code = 304)
        else json(page).newBuilder().setHeader("ETag", "\"$content\"").build()
    }

    private fun entries(request: RecordedRequest): MockResponse {
        fun query(name: String) = request.url.queryParameter(name)
        val limit = query("limit")?.toInt() ?: 50
        val reverse = query("reverse") == "1"
        val search = query("q").orEmpty()
        val matching = stories.values.filter { story ->
            when (query("kind")) {
                "starred" -> story.starred
                "feed" -> story.feed == query("id")
                "category" -> story.feed in folders.getValue(query("id")!!).second
                "label" -> query("id")!!.toInt() in story.labels
                else -> true
            } && (query("unread") != "1" || !story.read) && (search != "is:read" || story.read) &&
                (search != "is:starred" || story.starred)
        }.sortedBy { it.timestamp }
        val listed = if ((order == "oldest") != reverse) matching else matching.reversed()
        val offset = query("continuation")?.substringAfter('|')?.toInt() ?: 0
        val page = listed.drop(offset).take(limit)
        val cursor = if (offset + page.size < listed.size) "$order|${offset + page.size}" else ""
        return json(buildJsonObject {
            put("items", JsonArray((if (reverse) page.reversed() else page).map(::summary)))
            put("continuation", if (reverse) "" else cursor)
            put("previousContinuation", if (reverse) cursor else "")
            put("order", order)
        })
    }

    private fun summary(story: Story) = buildJsonObject {
        put("id", story.id); put("feedId", story.feed); put("feedTitle", feeds[story.feed]); put("feedUrl", "https://example.org/feed")
        put("title", "Title of ${story.id}"); put("excerpt", "Excerpt"); put("timestamp", story.timestamp)
        put("read", story.read); put("starred", story.starred); put("readingMinutes", 4); put("kind", story.kind)
        put("linkNumber", story.number); put("stateRevision", story.revision); put("modifiedAtMs", story.modified)
        put("url", "https://example.org/${story.number}"); put("contentHtml", ""); put("author", "Alex Example")
        put("labels", JsonArray(story.labels.map { buildJsonObject { put("id", it); put("title", labels[it]) } }))
    }

    private fun article(story: Story) = JsonObject(summary(story) + ("contentHtml" to JsonPrimitive(story.body)))

    private fun state(story: Story) = buildJsonObject {
        put("read", story.read); put("starred", story.starred)
        put("stateRevision", story.revision); put("modifiedAtMs", story.modified)
    }

    private fun write(input: JsonObject): MockResponse {
        val id = input["ids"]!!.jsonArray.single().jsonPrimitive.content
        val story = stories[id] ?: return error(404, "Not found")
        val expected = input["expectedRevisions"]?.jsonObject?.get(id)?.jsonPrimitive?.long
        if (expected != null && expected != story.revision) {
            return json(buildJsonObject {
                put("code", "state-conflict"); put("error", "Changed")
                put("states", buildJsonObject {
                    put(id, buildJsonObject { put("read", story.read); put("starred", story.starred); put("revision", story.revision) })
                })
            }, 409)
        }
        edit(id) {
            when (input.text("operation")) {
                "read" -> read = true
                "unread" -> read = false
                "star" -> starred = true
                else -> starred = false
            }
        }
        return json(buildJsonObject {
            put("ok", true); put("revisions", buildJsonObject { put(id, story.revision) }); put("modifiedAtMs", story.modified)
        })
    }

    private fun readingBatch(input: JsonObject) = buildJsonObject {
        put("results", JsonArray(input["items"]!!.jsonArray.map { it.jsonObject }.map { item ->
            require("base" in item) { "The server rejects a position without a base" }
            val id = item.text("id")
            val current = positions[id]
            val matches = current?.second == item["base"]!!.jsonPrimitive.contentOrNull
            if (matches) positions[id] = item["position"]!!.jsonPrimitive.double to "2026-01-01T00:00:%02d.000Z".format(++clock % 60)
            val saved = positions[id]!!
            buildJsonObject {
                put("id", id); put("status", if (matches) "saved" else "conflict"); put("position", saved.first); put("updatedAt", saved.second)
            }
        }))
    }

    private fun JsonObject.text(name: String) = getValue(name).jsonPrimitive.content

    private fun conditional(request: RecordedRequest, body: JsonElement): MockResponse {
        val tag = "\"${body.hashCode()}\""
        return if (request.headers["If-None-Match"] == tag) MockResponse(code = 304)
        else json(body).newBuilder().setHeader("ETag", tag).build()
    }

    companion object {
        fun json(body: JsonElement, code: Int = 200) = MockResponse.Builder().code(code)
            .setHeader("Content-Type", "application/json").body(body.toString()).build()

        fun json(body: String, code: Int = 200) = json(PaperJson.parseToJsonElement(body), code)

        fun error(code: Int, message: String, name: String? = null) = json(buildJsonObject {
            put("error", message)
            name?.let { put("code", it) }
        }, code)
    }
}

val context: Context get() = ApplicationProvider.getApplicationContext()

fun memoryStore(window: OfflineWindow = OfflineWindow(), byteLimit: Long = OfflineStore.BYTE_LIMIT, now: () -> Long = System::currentTimeMillis) =
    OfflineStore(Room.inMemoryDatabaseBuilder(context, PaperDatabase::class.java).allowMainThreadQueries().build(), window, byteLimit, now)

fun testPreferences(directory: File, scope: CoroutineScope = CoroutineScope(Dispatchers.IO)) = AppPreferences(
    PreferenceDataStoreFactory.create(scope = scope) { File(directory, "paper.preferences_pb") },
)

/** Waits on real threads. The app's own dispatchers and sockets run underneath. */
fun eventually(timeout: Long = 10_000, message: String = "Condition never held", check: suspend () -> Boolean) = runBlocking {
    try {
        withTimeout(timeout) { while (!check()) delay(10) }
    } catch (_: kotlinx.coroutines.TimeoutCancellationException) {
        throw AssertionError(message)
    }
}
