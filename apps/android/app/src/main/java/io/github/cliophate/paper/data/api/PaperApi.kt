package io.github.cliophate.paper.data.api

import io.github.cliophate.paper.BuildConfig
import io.github.cliophate.paper.data.auth.DeviceSignIn
import java.io.IOException
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.DeserializationStrategy
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.MissingFieldException
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.serializer
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response

/** The calls the offline sync engine makes. Tests swap in a scripted server. */
interface OfflineTransport {
    suspend fun navigation(etag: String?): NavigationResult
    suspend fun changes(after: SyncCursor?, etag: String?): ChangeResult
    suspend fun entries(
        stream: Stream,
        search: String = "",
        continuation: String = "",
        limit: Int? = null,
        unread: Boolean = false,
        reverse: Boolean = false,
    ): EntryPage
    suspend fun article(id: String): Article
    suspend fun offlineState(id: String): OfflineState?
    suspend fun update(id: String, operation: ArticleOperation, expecting: OfflineState): MutationResult
    suspend fun saveReading(items: List<ReadingEdit>): List<ReadingReceipt>
}

class PaperApi(
    val server: PaperServer,
    val token: String? = null,
    private val client: OkHttpClient = sharedClient,
) : OfflineTransport {
    fun withToken(token: String?) = PaperApi(server, token, client)

    // Sign-in

    suspend fun startSignIn(challenge: String, state: String): DeviceAuthorization = post(
        "/api/auth/device/start",
        mapOf(
            "name" to "Paper for Android",
            "codeChallenge" to challenge,
            "redirectUri" to DeviceSignIn.REDIRECT_URI,
            "state" to state,
        ),
    )

    suspend fun exchange(code: String, verifier: String): AppToken {
        val token: AppToken = post("/api/auth/device/exchange", mapOf("code" to code, "codeVerifier" to verifier))
        if (token.scope != "paper-app" || token.token.isEmpty()) throw PaperError.InvalidResponse()
        return token
    }

    suspend fun status(): ServerStatus = get("/api/status")

    // Library

    override suspend fun navigation(etag: String?): NavigationResult = io {
        val reply = send("/api/navigation", etag = etag)
        if (reply.status == 304) NavigationResult.NotModified
        else NavigationResult.Updated(decode(reply.body), reply.etag)
    }

    override suspend fun entries(
        stream: Stream,
        search: String,
        continuation: String,
        limit: Int?,
        unread: Boolean,
        reverse: Boolean,
    ): EntryPage = get(
        "/api/entries",
        stream.query + listOfNotNull(
            "includeContent" to "0",
            "unread" to if (unread) "1" else "0",
            ("reverse" to "1").takeIf { reverse },
            ("q" to search).takeIf { search.isNotEmpty() },
            ("continuation" to continuation).takeIf { continuation.isNotEmpty() },
            limit?.let { "limit" to it.toString() },
        ),
    )

    suspend fun recentReading(): List<Entry> = get("/api/reading")

    override suspend fun article(id: String): Article {
        val article = post<_, ItemResult>("/api/entries/item", mapOf("id" to id)).entry
        if (article.id != id) throw PaperError.InvalidResponse()
        return article
    }

    suspend fun article(number: Long): Article {
        val article = get<ItemResult>("/api/entries/number/$number").entry
        if (article.summary.linkNumber != number) throw PaperError.InvalidResponse()
        return article
    }

    suspend fun setOrder(order: String, stream: Stream) {
        val result: OrderResult = post("/api/streams/order", OrderBody(stream.orderBody, order))
        if (result.order != order) throw PaperError.InvalidResponse()
    }

    // Read and star changes

    suspend fun update(id: String, operation: ArticleOperation) {
        val result: Receipt = post("/api/entries/state", StateBody(listOf(id), operation))
        if (!result.ok) throw PaperError.InvalidResponse()
    }

    suspend fun previewRead(stream: Stream, query: String): ReadPreview =
        post("/api/streams/preview-read", PreviewBody(stream.body, query))

    suspend fun confirmRead(preview: ReadPreview): ReadReceipt =
        post("/api/streams/confirm-read", mapOf("token" to preview.token))

    suspend fun markStreamRead(stream: Stream): ReadReceipt = post("/api/streams/mark-read", stream.body)

    suspend fun markRelativeRead(request: RelativeRead): ReadReceipt =
        post("/api/streams/mark-relative-read", request)

    suspend fun undoRead(token: String) {
        val result: Receipt = post("/api/undo", mapOf("token" to token))
        if (!result.ok) throw PaperError.InvalidResponse()
    }

    // Labels

    suspend fun createLabel(title: String): PaperLabel = post("/api/labels", mapOf("title" to title))

    suspend fun renameLabel(id: Int, title: String): PaperLabel = io {
        decode(send("/api/labels/$id", method = "PATCH", body = encode(mapOf("title" to title))).body)
    }

    suspend fun deleteLabel(id: Int) {
        send("/api/labels/$id", method = "DELETE")
    }

    suspend fun attachLabel(entryId: String, labelId: Int): List<ArticleLabel> =
        post<_, LabelResult>(labelPath(entryId), mapOf("labelId" to labelId)).labels

    suspend fun attachNewLabel(entryId: String, title: String): List<ArticleLabel> =
        post<_, LabelResult>(labelPath(entryId), mapOf("title" to title)).labels

    suspend fun detachLabel(entryId: String, labelId: Int): List<ArticleLabel> = io {
        decode<LabelResult>(send("${labelPath(entryId)}/$labelId", method = "DELETE").body).labels
    }

    private fun labelPath(entryId: String) = "/api/entries/${LabelManagement.entryPathSegment(entryId)}/labels"

    // Reader

    suspend fun fullArticle(article: Article, refresh: Boolean): Article {
        if (!article.supportsFullText) throw PaperError.InvalidResponse()
        val full: FullArticle = post("/api/fulltext", FullTextBody(article.url, refresh, article.id))
        if (full.contentHtml.isBlank()) throw PaperError.InvalidResponse()
        return article.replacingContent(full)
    }

    override suspend fun saveReading(items: List<ReadingEdit>): List<ReadingReceipt> {
        // The server requires an explicit null for an article with no previous visit.
        val body = buildJsonObject {
            put("items", buildJsonArray {
                items.forEach { edit ->
                    add(buildJsonObject {
                        put("id", edit.id)
                        put("position", edit.position)
                        put("updatedAt", edit.updatedAt)
                        put("base", edit.base?.let(::JsonPrimitive) ?: JsonNull)
                    })
                }
            })
        }
        val result: ReadingResult = io { decode(send("/api/reading/batch", method = "POST", body = body.toString()).body) }
        if (result.results.map { it.id } != items.map { it.id }) throw PaperError.InvalidResponse()
        return result.results
    }

    suspend fun readingPreferences(): ReadingPreferences = get("/api/settings/reading")

    suspend fun writeReadingPreferences(write: ReadingPreferenceWrite): ReadingPreferences = io {
        val reply = send("/api/settings/reading", method = "PATCH", body = encode(write), accepting = 409)
        if (reply.status == 409) {
            val conflict = runCatching { decode<PreferenceConflict>(reply.body) }.getOrNull()
            throw ReadingPreferenceConflict(
                conflict?.error ?: "Shared reading preferences changed.", conflict?.code, conflict?.snapshot,
            )
        }
        decode(reply.body)
    }

    // Integrations

    suspend fun save(destination: SaveDestination, url: String, title: String, tags: List<String>): String? {
        if (destination.id == ServerStatus.READWISE) {
            send("/api/readwise", method = "POST", body = encode(mapOf("url" to url, "title" to title)))
            return null
        }
        if (!DESTINATION_ID.matches(destination.id)) throw PaperError.InvalidResponse()
        return post<_, SaveReceipt>("/api/save/${destination.id}", SaveBody(url, title, tags)).note
    }

    suspend fun saveToLibrary(url: String, title: String?, clientId: String): String =
        post<_, IdResult>("/api/save/library", LibrarySaveBody(url, title, clientId)).id

    suspend fun sendToWebhook(entryId: String): String {
        val receipt: WebhookReceipt = post("/api/entries/send-to-webhook", mapOf("id" to entryId))
        val queued = "Queued for ${receipt.count} delivery target${if (receipt.count == 1) "" else "s"}."
        return if (receipt.message.isNullOrEmpty()) queued else "$queued ${receipt.message}"
    }

    suspend fun report(entryId: String, issue: ReportIssue, note: String, client: ReportClient) {
        send("/api/reports", method = "POST", body = encode(ReportBody(entryId, issue.name, note, client)))
    }

    // Offline sync

    @OptIn(ExperimentalSerializationApi::class)
    override suspend fun changes(after: SyncCursor?, etag: String?): ChangeResult = io {
        val query = listOfNotNull(
            "since" to (after?.time ?: 0).toString(),
            "limit" to if (after == null) "1" else "500",
            after?.link?.let { "afterLinkNumber" to it.toString() },
        )
        val reply = try {
            send("/api/sync/changes", query, etag = etag)
        } catch (error: PaperError.Server) {
            if (error.status in listOf(404, 405, 501)) return@io ChangeResult.Unsupported
            throw error
        }
        if (reply.status == 304) return@io ChangeResult.NotModified
        if (reply.contentType?.startsWith("text/html") == true) return@io ChangeResult.Unsupported
        try {
            ChangeResult.Page(PaperJson.decodeFromString(ChangePage.serializer(), reply.body), reply.etag)
        } catch (error: MissingFieldException) {
            // Older versions return changes without the deletion and label fields.
            if (error.missingFields.any { it in CHANGE_FIELDS }) ChangeResult.Unsupported
            else throw PaperError.InvalidResponse()
        } catch (_: SerializationException) {
            throw PaperError.InvalidResponse()
        } catch (_: IllegalArgumentException) {
            throw PaperError.InvalidResponse()
        }
    }

    override suspend fun offlineState(id: String): OfflineState? {
        val result: StatesResult = post("/api/entries/offline-state", mapOf("ids" to listOf(id)))
        if (id !in result.states) throw PaperError.InvalidResponse()
        return result.states[id]
    }

    override suspend fun update(
        id: String,
        operation: ArticleOperation,
        expecting: OfflineState,
    ): MutationResult = io {
        val body = StateBody(listOf(id), operation, expecting.stateRevision?.let { mapOf(id to it) })
        val reply = send("/api/entries/state", method = "POST", body = encode(body), accepting = 409)
        if (reply.status == 409) {
            val conflict: StateConflict = decode(reply.body)
            val state = conflict.states[id]
            if (conflict.code != "state-conflict" || state == null) throw PaperError.InvalidResponse()
            return@io MutationResult.Conflict(OfflineState(state.read, state.starred, state.revision))
        }
        val result: StateResult = decode(reply.body)
        if (!result.ok) throw PaperError.InvalidResponse()
        val revision = result.revisions?.get(id)
        if (revision != null) {
            return@io MutationResult.Saved(
                expecting.applying(operation).copy(stateRevision = revision, modifiedAtMs = result.modifiedAtMs),
            )
        }
        val state = offlineState(id) ?: return@io MutationResult.Missing
        if (state.matches(operation)) MutationResult.Saved(state) else MutationResult.Conflict(state)
    }

    // Transport

    private class Reply(val status: Int, val body: String, val etag: String?, val contentType: String?)

    private suspend inline fun <reified T> get(path: String, query: List<Pair<String, String>> = emptyList()): T =
        io { decode(send(path, query).body) }

    private suspend inline fun <reified B, reified T> post(path: String, body: B): T =
        io { decode(send(path, method = "POST", body = encode(body)).body) }

    private suspend fun <T> io(block: suspend () -> T): T = withContext(Dispatchers.IO) { block() }

    private inline fun <reified B> encode(body: B): String = PaperJson.encodeToString(body)

    private inline fun <reified T> decode(body: String): T = decode(serializer<T>(), body)

    private fun <T> decode(strategy: DeserializationStrategy<T>, body: String): T = try {
        PaperJson.decodeFromString(strategy, body)
    } catch (_: IllegalArgumentException) {
        throw PaperError.InvalidResponse()
    }

    private suspend fun send(
        path: String,
        query: List<Pair<String, String>> = emptyList(),
        method: String = "GET",
        body: String? = null,
        etag: String? = null,
        accepting: Int? = null,
    ): Reply {
        val request = Request.Builder()
            .url(server.endpoint(path, query))
            .method(method, body?.toRequestBody(JSON))
            .header("Accept", "application/json")
            .header("User-Agent", USER_AGENT)
        if (token != null) request.header("Authorization", "Bearer $token")
        if (etag != null) request.header("If-None-Match", etag)

        val reply = try {
            client.newCall(request.build()).await()
        } catch (error: CancellationException) {
            throw error
        } catch (_: SSLHandshakeException) {
            throw PaperError.ConnectionNotTrusted()
        } catch (_: SSLPeerUnverifiedException) {
            throw PaperError.ConnectionNotTrusted()
        } catch (_: IOException) {
            throw PaperError.Unreachable()
        }

        val status = reply.status
        if (status in 200..299 || status == accepting || (status == 304 && etag != null)) return reply
        if (status in 300..399) throw PaperError.Redirect()
        val error = runCatching { PaperJson.decodeFromString(ErrorBody.serializer(), reply.body) }.getOrNull()
        // A proxy in front of Paper can also answer 401. Only Paper's own reply ends the session.
        if (status == 401 && error?.code == "login-required") throw PaperError.ExpiredSignIn()
        throw PaperError.Server(status, error?.error)
    }

    private suspend fun Call.await(): Reply = suspendCancellableCoroutine { continuation ->
        continuation.invokeOnCancellation { cancel() }
        enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                if (continuation.isActive) continuation.resumeWithException(e)
            }

            override fun onResponse(call: Call, response: Response) {
                val reply = try {
                    response.use {
                        Reply(it.code, it.body.string(), it.header("ETag"), it.header("Content-Type"))
                    }
                } catch (error: IOException) {
                    if (continuation.isActive) continuation.resumeWithException(error)
                    return
                }
                if (continuation.isActive) continuation.resume(reply)
            }
        })
    }

    @Serializable private class ItemResult(val entry: Article)
    @Serializable private class OrderBody(val stream: Map<String, String>, val order: String)
    @Serializable private class OrderResult(val order: String)
    @Serializable private class PreviewBody(val stream: Map<String, String>, val query: String)
    @Serializable private class Receipt(val ok: Boolean)
    @Serializable private class LabelResult(val labels: List<ArticleLabel>)
    @Serializable private class FullTextBody(val url: String, val refresh: Boolean, val entryId: String)
    @Serializable private class ReadingResult(val results: List<ReadingReceipt>)
    @Serializable private class PreferenceConflict(
        val error: String, val code: String? = null, val snapshot: ReadingPreferences? = null,
    )
    @Serializable private class SaveBody(val url: String, val title: String, val tags: List<String>)
    @Serializable private class SaveReceipt(val note: String? = null)
    @Serializable private class LibrarySaveBody(val url: String, val title: String?, val clientId: String)
    @Serializable private class IdResult(val id: String)
    @Serializable private class WebhookReceipt(val count: Int, val message: String? = null)
    @Serializable private class ReportBody(
        val entryId: String, val issue: String, val note: String, val client: ReportClient,
    )
    @Serializable private class StatesResult(val states: Map<String, OfflineState?>)
    @Serializable private class StateBody(
        val ids: List<String>, val operation: ArticleOperation, val expectedRevisions: Map<String, Long>? = null,
    )
    @Serializable private class StateResult(
        val ok: Boolean, val revisions: Map<String, Long>? = null, val modifiedAtMs: Long? = null,
    )
    @Serializable private class StateConflict(val code: String, val states: Map<String, Current>) {
        @Serializable class Current(val read: Boolean, val starred: Boolean, val revision: Long)
    }
    @Serializable private class ErrorBody(val error: String? = null, val code: String? = null)

    companion object {
        const val USER_AGENT = "Paper for Android/${BuildConfig.VERSION_NAME}"
        private val JSON = "application/json".toMediaType()
        private val DESTINATION_ID = Regex("[A-Za-z0-9_-]+")
        private val CHANGE_FIELDS = setOf("reset", "deletedEntryIds", "labels", "cursorLinkNumber", "labelIds")

        // No cookies, no HTTP cache and no redirects. The token only ever goes to the server's own origin.
        val sharedClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .followRedirects(false)
                .followSslRedirects(false)
                .cookieJar(CookieJar.NO_COOKIES)
                .cache(null)
                .connectTimeout(15, TimeUnit.SECONDS)
                .readTimeout(25, TimeUnit.SECONDS)
                .writeTimeout(25, TimeUnit.SECONDS)
                .callTimeout(60, TimeUnit.SECONDS)
                .build()
        }
    }
}
