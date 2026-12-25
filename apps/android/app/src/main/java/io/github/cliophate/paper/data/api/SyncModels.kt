package io.github.cliophate.paper.data.api

import kotlinx.serialization.Serializable

@Serializable
data class SyncCursor(val time: Long, val link: Long? = null)

@Serializable
data class OfflineState(
    val read: Boolean,
    val starred: Boolean,
    val stateRevision: Long? = null,
    val modifiedAtMs: Long? = null,
) {
    fun value(operation: ArticleOperation): Boolean = if (operation.isReadChange) read else starred
    fun matches(operation: ArticleOperation): Boolean = value(operation) == operation.value
    fun applying(operation: ArticleOperation): OfflineState =
        if (operation.isReadChange) copy(read = operation.value) else copy(starred = operation.value)
}

@Serializable
data class ReadingPosition(val entryId: String, val position: Double, val updatedAt: String)

/** A position to send. A null [base] means the article had no earlier visit on the server. */
@Serializable
data class ReadingEdit(val id: String, val position: Double, val updatedAt: String, val base: String? = null)

@Serializable
data class ReadingReceipt(
    val id: String,
    val status: Status,
    val position: Double? = null,
    val updatedAt: String? = null,
) {
    @Serializable
    enum class Status { saved, conflict, missing }
}

@Serializable
data class ChangePage(
    val entries: List<Change>,
    val deletedEntryIds: List<String>,
    val labels: List<PaperLabel>,
    val reset: Boolean,
    val serverTimeMs: Long,
    val cursor: Long,
    val cursorLinkNumber: Long,
    val hasMore: Boolean,
    val readingProgress: List<ReadingPosition>? = null,
) {
    @Serializable
    data class Change(
        val id: String,
        val feedId: String,
        val linkNumber: Long,
        val labelIds: List<Int>,
        val read: Boolean,
        val starred: Boolean,
        val stateRevision: Long,
        val modifiedAtMs: Long,
    )

    /** Rejects a cursor that stands still or runs ahead of the server's clock. */
    fun next(previous: SyncCursor): SyncCursor {
        val advanced = compareValuesBy(cursor to cursorLinkNumber, previous.time to (previous.link ?: 0), { it.first }, { it.second }) > 0
        if (cursor < previous.time || cursor > serverTimeMs || cursorLinkNumber < 0 || (hasMore && !advanced)) {
            throw PaperError.InvalidResponse()
        }
        return SyncCursor(cursor, if (hasMore) cursorLinkNumber else null)
    }
}

sealed interface ChangeResult {
    data class Page(val page: ChangePage, val etag: String?) : ChangeResult
    data object NotModified : ChangeResult
    data object Unsupported : ChangeResult
}

sealed interface MutationResult {
    data class Saved(val state: OfflineState) : MutationResult
    data class Conflict(val state: OfflineState) : MutationResult
    data object Missing : MutationResult
}

sealed interface NavigationResult {
    data class Updated(val navigation: NavigationSnapshot, val etag: String?) : NavigationResult
    data object NotModified : NavigationResult
}
