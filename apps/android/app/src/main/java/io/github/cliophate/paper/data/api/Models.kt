package io.github.cliophate.paper.data.api

import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject

val PaperJson = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
    encodeDefaults = true
}

@Serializable
data class Feed(
    val id: String,
    val title: String,
    val url: String,
    val unread: Int,
    val iconUrl: String? = null,
)

@Serializable
data class Folder(val id: String, val title: String, val unread: Int, val feeds: List<Feed>)

@Serializable
data class SavedView(val id: String, val title: String, val query: String)

@Serializable
data class PaperLabel(val id: Int, val title: String, val count: Int? = null, val unreadCount: Int? = null)

@Serializable
data class ArticleLabel(val title: String, val id: Int? = null)

@Serializable
data class Entry(
    val id: String,
    val feedId: String,
    val feedTitle: String,
    val feedUrl: String,
    val title: String,
    val displayTitle: String? = null,
    val excerpt: String,
    val timestamp: Long,
    val read: Boolean,
    val starred: Boolean,
    val readingMinutes: Int,
    val kind: String? = null,
    val linkNumber: Long? = null,
    val stateRevision: Long? = null,
    val modifiedAtMs: Long? = null,
    val labels: List<ArticleLabel>? = null,
    val url: String? = null,
    val thumbnailUrl: String? = null,
    val searchSnapshot: String? = null,
    val readingPosition: Double? = null,
    val lastReadAt: String? = null,
) {
    val headline: String get() = displayTitle?.takeIf { it.isNotEmpty() } ?: title
    val originalUrl: String? get() = readerLink(url)?.toString()
    val imageUrl: String? get() = readerLink(thumbnailUrl, base = url)?.takeIf { it.isHttps }?.toString()

    fun applying(operation: ArticleOperation): Entry =
        if (operation.isReadChange) copy(read = operation.value) else copy(starred = operation.value)
}

@Serializable
data class EntryPage(
    val items: List<Entry>,
    val continuation: String,
    val order: String? = null,
    val previousContinuation: String? = null,
)

@Serializable
data class FullArticle(
    val contentHtml: String,
    val byline: String,
    val excerpt: String,
    val readingMinutes: Int,
)

/** On the wire an article is its list entry with these fields beside it. */
@Serializable
private data class ArticleFields(
    val author: String,
    val url: String,
    val contentHtml: String,
    val fullText: Boolean = false,
    val labels: List<ArticleLabel>? = null,
    val feedBody: FullArticle? = null,
)

@Serializable(with = ArticleSerializer::class)
data class Article(
    val summary: Entry,
    val author: String,
    val url: String,
    val contentHtml: String,
    val fullText: Boolean = false,
    val labels: List<ArticleLabel> = emptyList(),
    val feedBody: FullArticle? = null,
) {
    val id: String get() = summary.id
    val originalUrl: String? get() = readerLink(url)?.toString()
    val supportsFullText: Boolean get() = summary.kind == "article" && originalUrl != null

    fun replacingContent(full: FullArticle): Article {
        val feed = feedBody ?: FullArticle(contentHtml, author, summary.excerpt, summary.readingMinutes)
        return copy(
            summary = summary.copy(
                excerpt = full.excerpt.ifEmpty { feed.excerpt },
                readingMinutes = full.readingMinutes,
            ),
            author = feed.byline.ifEmpty { full.byline },
            contentHtml = full.contentHtml,
            fullText = true,
            feedBody = feed,
        )
    }

    /** The article as the feed published it, once a full-text body has replaced it. */
    val feedVersion: Article?
        get() = feedBody?.let {
            copy(
                summary = summary.copy(excerpt = it.excerpt, readingMinutes = it.readingMinutes),
                author = it.byline,
                contentHtml = it.contentHtml,
                fullText = false,
                feedBody = null,
            )
        }

    fun withLabels(labels: List<ArticleLabel>) = copy(labels = labels, summary = summary.copy(labels = labels))
}

object ArticleSerializer : KSerializer<Article> {
    override val descriptor: SerialDescriptor = JsonElement.serializer().descriptor

    override fun deserialize(decoder: Decoder): Article {
        val input = decoder as JsonDecoder
        val element = input.decodeJsonElement()
        val fields = input.json.decodeFromJsonElement(ArticleFields.serializer(), element)
        return Article(
            summary = input.json.decodeFromJsonElement(Entry.serializer(), element),
            author = fields.author,
            url = fields.url,
            contentHtml = fields.contentHtml,
            fullText = fields.fullText,
            labels = fields.labels.orEmpty(),
            feedBody = fields.feedBody,
        )
    }

    override fun serialize(encoder: Encoder, value: Article) {
        val output = encoder as JsonEncoder
        val fields = with(value) { ArticleFields(author, url, contentHtml, fullText, labels, feedBody) }
        val summary = output.json.encodeToJsonElement(Entry.serializer(), value.summary).jsonObject
        val rest = output.json.encodeToJsonElement(ArticleFields.serializer(), fields).jsonObject
        output.encodeJsonElement(JsonObject(summary + rest))
    }
}

@Serializable
enum class ArticleOperation {
    read, unread, star, unstar;

    val isReadChange: Boolean get() = this == read || this == unread
    val value: Boolean get() = this == read || this == star
}

@Serializable
data class SaveDestination(val id: String, val name: String)

@Serializable
data class WebhookTarget(val feedId: String, val folderId: String)

@Serializable
data class ServerStatus(
    val apiVersion: Int,
    val auth: Auth,
    val features: Features? = null,
    val serverVersion: String? = null,
    val readwiseConfigured: Boolean? = null,
    val kirbyConfigured: Boolean? = null,
    val discussionConfigured: Boolean? = null,
    val saveDestinations: List<SaveDestination>? = null,
    val manualWebhooks: List<WebhookTarget>? = null,
) {
    @Serializable
    data class Auth(
        val enabled: Boolean,
        val bearerTokens: Boolean? = null,
        val pkceDeviceFlow: Boolean? = null,
    )

    @Serializable
    data class Features(val saveLibraryUrl: Boolean? = null)

    enum class SignInMode { Tokenless, DeviceFlow }

    fun signInMode(): SignInMode {
        if (apiVersion != 1) throw PaperError.IncompatibleServer()
        if (!auth.enabled) return SignInMode.Tokenless
        if (auth.bearerTokens != true || auth.pkceDeviceFlow != true) throw PaperError.IncompatibleServer()
        return SignInMode.DeviceFlow
    }

    /** Readwise first, then the owner's destinations. Unconfigured ones never appear. */
    val destinations: List<SaveDestination>
        get() = listOfNotNull(SaveDestination(READWISE, "Readwise Reader").takeIf { readwiseConfigured == true }) +
            saveDestinations.orEmpty()

    fun hasManualWebhook(feedId: String, folderIds: Set<String>): Boolean = manualWebhooks.orEmpty().any {
        (it.feedId.isEmpty() || it.feedId == feedId) && (it.folderId.isEmpty() || it.folderId in folderIds)
    }

    companion object {
        const val READWISE = "readwise"
    }
}

@Serializable
data class DeviceAuthorization(val authorizeUrl: String, val expiresAt: Long)

@Serializable
data class AppToken(val token: String, val scope: String)

@Serializable
data class ReadPreview(val count: Int, val token: String)

@Serializable
data class ReadReceipt(val count: Int, val undoToken: String? = null, val ids: List<String>? = null)

enum class RelativeDirection { above, below }

@Serializable
data class RelativeRead(
    val stream: Map<String, String>,
    val anchorId: String,
    val direction: String,
    val unreadOnly: Boolean,
    val query: String,
    val order: String?,
    val snapshot: String?,
    val displayedIds: List<String>?,
    val after: String = "",
    val before: String = "",
) {
    companion object {
        // MAX_DISPLAYED_SEARCH_IDS in the server search parser.
        private const val MAX_DISPLAYED_IDS = 4096

        fun of(
            filter: StoryFilter,
            order: String?,
            entries: List<Entry>,
            anchorId: String,
            direction: RelativeDirection,
        ): RelativeRead {
            val anchor = entries.firstOrNull { it.id == anchorId }
                ?: throw PaperError.Server(409, "The list changed. Choose an article again.")
            val searching = filter.searchQuery.isNotEmpty()
            if (searching && entries.size > MAX_DISPLAYED_IDS) {
                throw PaperError.Server(400, "Narrow the search before marking above or below.")
            }
            if (searching && anchor.searchSnapshot.isNullOrEmpty()) {
                throw PaperError.Server(409, "The results changed. Refresh the search.")
            }
            return RelativeRead(
                stream = filter.requestStream.body,
                anchorId = anchorId,
                direction = direction.name,
                unreadOnly = filter.readFilter == ReadFilter.Unread,
                query = filter.searchQuery,
                order = order,
                snapshot = if (searching) anchor.searchSnapshot else null,
                displayedIds = if (searching) entries.map { it.id } else null,
            )
        }
    }
}

enum class ReportIssue(val title: String) {
    content("Missing or broken content"),
    media("Image or video problem"),
    metadata("Title, author, or feed metadata"),
    social("Social post rendering"),
    other("Something else");

    companion object {
        fun defaultFor(kind: String?) = if (kind == null || kind == "article") content else social
    }
}

@Serializable
data class ReportClient(
    val location: String,
    val viewport: String,
    val userAgent: String,
    val theme: String,
    val fullText: Boolean,
)
