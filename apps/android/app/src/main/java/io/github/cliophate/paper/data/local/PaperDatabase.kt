package io.github.cliophate.paper.data.local

import androidx.room.AutoMigration
import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Database
import androidx.room.DatabaseView
import androidx.room.Embedded
import androidx.room.Entity
import androidx.room.ForeignKey
import androidx.room.Index
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.RawQuery
import androidx.room.RoomDatabase
import androidx.room.Transaction
import androidx.room.Update
import androidx.sqlite.db.SupportSQLiteQuery

/** Navigation, labels, the sync checkpoint and reading positions, as compressed JSON. */
@Entity(tableName = "settings")
class SettingRow(@PrimaryKey val name: String, val value: ByteArray)

/**
 * The server's last known state of an article. Sync can learn an ID before its summary,
 * so [summary] is empty until the article is fetched. [labelIds] looks like ",2,7,".
 */
@Entity(
    tableName = "entries",
    indices = [
        Index("stamp", "link", "id"),
        Index("feed", "stamp", "link", "id"),
        Index("read", "starred", "stamp"),
        Index("body_bytes"),
    ],
)
data class EntryRow(
    @PrimaryKey val id: String,
    val feed: String,
    val stamp: Long = 0,
    val link: Long = 0,
    val visible: Boolean = false,
    val read: Boolean,
    val starred: Boolean,
    val revision: Long? = null,
    val modified: Long? = null,
    @ColumnInfo(name = "label_ids") val labelIds: String? = null,
    val summary: String? = null,
    @ColumnInfo(name = "body_bytes", defaultValue = "0") val bodyBytes: Long = 0,
    @ColumnInfo(name = "full_body", defaultValue = "0") val fullBody: Boolean = false,
)

/** Compressed article bodies stay out of the entries table so list queries never read them. */
@Entity(
    tableName = "bodies",
    foreignKeys = [
        ForeignKey(
            entity = EntryRow::class,
            parentColumns = ["id"],
            childColumns = ["entry"],
            onDelete = ForeignKey.CASCADE,
        ),
    ],
)
class BodyRow(@PrimaryKey val entry: String, val data: ByteArray)

/** Read and star changes waiting for the server, oldest first. */
@Entity(tableName = "edits", indices = [Index("entry", "read_change", "sequence")])
data class EditRow(
    @PrimaryKey(autoGenerate = true) val sequence: Long = 0,
    val entry: String,
    @ColumnInfo(name = "read_change") val readChange: Boolean,
    val desired: Boolean,
    @ColumnInfo(name = "base_read") val baseRead: Boolean,
    @ColumnInfo(name = "base_starred") val baseStarred: Boolean,
    val headline: String? = null,
    @ColumnInfo(name = "first_failure") val firstFailure: Long? = null,
    @ColumnInfo(name = "last_failure") val lastFailure: Long? = null,
    val attempts: Int = 0,
    val rejection: String? = null,
)

/** Entries as this device shows them, with the newest queued change on top. */
@DatabaseView(
    viewName = "local_entries",
    value = """
        SELECT entries.*,
            coalesce((SELECT desired FROM edits WHERE entry = entries.id AND read_change = 1
                      ORDER BY sequence DESC LIMIT 1), read) AS local_read,
            coalesce((SELECT desired FROM edits WHERE entry = entries.id AND read_change = 0
                      ORDER BY sequence DESC LIMIT 1), starred) AS local_starred
        FROM entries
        """,
)
data class LocalEntryRow(
    @Embedded val entry: EntryRow,
    @ColumnInfo(name = "local_read") val localRead: Boolean,
    @ColumnInfo(name = "local_starred") val localStarred: Boolean,
)

data class LocalFlags(
    val id: String,
    @ColumnInfo(name = "local_read") val read: Boolean,
    @ColumnInfo(name = "local_starred") val starred: Boolean,
)

data class UsageRow(val articles: Int, val bytes: Long)
data class BodySize(val id: String, @ColumnInfo(name = "body_bytes") val bytes: Long)
data class FeedLabels(val feed: String, @ColumnInfo(name = "label_ids") val labelIds: String?)
data class EntryFeed(val id: String, val feed: String)
data class ReadDelta(val feed: String, @ColumnInfo(name = "label_ids") val labelIds: String?, val delta: Int)

/**
 * minSdk 29 ships SQLite 3.22. That rules out ON CONFLICT DO UPDATE and window functions,
 * so [OfflineStore] pairs an ignored insert with an update.
 */
@Dao
interface LibraryDao {
    // Settings

    @Query("SELECT value FROM settings WHERE name = :name")
    suspend fun setting(name: String): ByteArray?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putSetting(row: SettingRow)

    @Query("DELETE FROM settings WHERE name IN (:names)")
    suspend fun deleteSettings(names: List<String>)

    @Query("DELETE FROM settings WHERE name NOT IN (:names)")
    suspend fun deleteSettingsExcept(names: List<String>)

    // Entries

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertEntry(row: EntryRow): Long

    @Query(
        """
        UPDATE entries SET stamp = :stamp, visible = max(visible, :visible), summary = :summary,
            label_ids = coalesce(label_ids, :labelIds) WHERE id = :id
        """,
    )
    suspend fun updateSummary(id: String, stamp: Long, visible: Boolean, summary: String, labelIds: String?): Int

    @Query(
        """
        UPDATE entries SET feed = :feed, link = :link, read = :read, starred = :starred,
            revision = :revision, modified = :modified, label_ids = :labelIds
        WHERE id = :id AND (modified IS NULL OR modified <= :modified)
        """,
    )
    suspend fun updateChange(
        id: String, feed: String, link: Long, read: Boolean, starred: Boolean,
        revision: Long, modified: Long, labelIds: String,
    )

    @Query(
        """
        UPDATE entries SET read = :read, starred = :starred, revision = coalesce(:revision, revision),
            modified = coalesce(:modified, modified)
        WHERE id = :id AND (:ifOlder = 0 OR modified IS NULL OR :modified IS NULL OR modified <= :modified)
        """,
    )
    suspend fun updateState(
        id: String, read: Boolean, starred: Boolean, revision: Long?, modified: Long?, ifOlder: Boolean,
    )

    @Query("UPDATE entries SET read = :read WHERE id IN (:ids)")
    suspend fun setRead(ids: List<String>, read: Boolean)

    @Query("UPDATE entries SET label_ids = :labelIds, summary = coalesce(:summary, summary) WHERE id = :id")
    suspend fun updateLabels(id: String, labelIds: String, summary: String?): Int

    @Query("SELECT * FROM entries WHERE id = :id")
    suspend fun entry(id: String): EntryRow?

    @Query("SELECT id FROM entries WHERE id IN (:ids)")
    suspend fun knownIds(ids: List<String>): List<String>

    @Query("SELECT * FROM local_entries WHERE id IN (:ids)")
    suspend fun localEntries(ids: List<String>): List<LocalEntryRow>

    @Query("SELECT id, local_read, local_starred FROM local_entries WHERE id IN (:ids)")
    suspend fun flags(ids: List<String>): List<LocalFlags>

    @RawQuery
    suspend fun list(query: SupportSQLiteQuery): List<LocalEntryRow>

    @Query("DELETE FROM entries")
    suspend fun deleteAllEntries()

    @Query("DELETE FROM entries WHERE id IN (:ids)")
    suspend fun deleteEntries(ids: List<String>)

    @Query(
        """
        DELETE FROM entries WHERE id IN (:ids) AND summary IS NULL
            AND NOT EXISTS (SELECT 1 FROM edits WHERE entry = entries.id)
        """,
    )
    suspend fun deleteMissing(ids: List<String>)

    // Window pruning. Entries with queued edits always stay, and so do cached stars.

    @Query(
        """
        DELETE FROM entries WHERE id IN (
            SELECT id FROM entries WHERE read = :read AND starred = 0 AND summary IS NOT NULL
            ORDER BY stamp DESC, link DESC, id DESC LIMIT -1 OFFSET :keep
        ) AND NOT EXISTS (SELECT 1 FROM edits WHERE entry = entries.id)
        """,
    )
    suspend fun pruneSummaries(read: Boolean, keep: Int)

    @Query(
        """
        DELETE FROM entries WHERE id IN (
            SELECT id FROM entries WHERE starred = :starred AND summary IS NULL
            ORDER BY link DESC, id DESC LIMIT -1 OFFSET :keep
        ) AND NOT EXISTS (SELECT 1 FROM edits WHERE entry = entries.id)
        """,
    )
    suspend fun pruneStubs(starred: Boolean, keep: Int)

    @Query(
        """
        DELETE FROM entries WHERE summary IS NULL AND read = 1 AND starred = 0
            AND NOT EXISTS (SELECT 1 FROM edits WHERE entry = entries.id)
        """,
    )
    suspend fun pruneReadStubs()

    // Downloads

    @Query("SELECT count(*) FROM entries WHERE starred = 1 AND summary IS NOT NULL")
    suspend fun knownStars(): Int

    @Query(
        """
        SELECT id FROM entries WHERE summary IS NULL AND starred = :starred AND (starred = 1 OR read = 0)
        ORDER BY link DESC, id DESC LIMIT :limit
        """,
    )
    suspend fun missingSummaries(starred: Boolean, limit: Int): List<String>

    @Query("SELECT count(*) AS articles, coalesce(sum(body_bytes), 0) AS bytes FROM entries WHERE body_bytes > 0")
    suspend fun usage(): UsageRow

    @Query(
        """
        SELECT count(*) AS articles, coalesce(sum(body_bytes), 0) AS bytes FROM local_entries
        WHERE body_bytes > 0 AND local_starred = 1
        """,
    )
    suspend fun pinnedUsage(): UsageRow

    @Query(
        """
        SELECT id, body_bytes FROM local_entries
        WHERE summary IS NOT NULL AND local_starred = 1 AND body_bytes = 0
        ORDER BY stamp DESC, link DESC, id DESC LIMIT :limit
        """,
    )
    suspend fun starsWithoutBody(limit: Int): List<BodySize>

    @Query(
        """
        SELECT id, body_bytes FROM local_entries
        WHERE summary IS NOT NULL AND visible = 1 AND local_starred = 0 AND local_read = 0
        ORDER BY stamp DESC, link DESC, id DESC LIMIT :limit
        """,
    )
    suspend fun newestUnread(limit: Int): List<BodySize>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putBody(row: BodyRow)

    @Query("UPDATE entries SET body_bytes = :bytes, full_body = :full WHERE id = :id")
    suspend fun markBody(id: String, bytes: Long, full: Boolean)

    /** Cursor windows hold about 2 MB, so long bodies are read in parts. */
    @Query("SELECT substr(data, :start, :length) FROM bodies WHERE entry = :id")
    suspend fun bodyPart(id: String, start: Int, length: Int): ByteArray?

    @Query("DELETE FROM bodies WHERE entry IN (:ids)")
    suspend fun deleteBodies(ids: List<String>)

    @Query("UPDATE entries SET body_bytes = 0, full_body = 0 WHERE id IN (:ids)")
    suspend fun unmarkBodies(ids: List<String>)

    /** A finished article leaves the cache, unless someone fetched its full text by hand. */
    @Query(
        """
        SELECT id FROM local_entries WHERE body_bytes > 0 AND local_starred = 0
            AND (visible = 0 OR (local_read = 1 AND full_body = 0))
        """,
    )
    suspend fun expiredBodies(): List<String>

    @Query(
        """
        SELECT id, body_bytes FROM local_entries WHERE body_bytes > 0 AND local_starred = 0
        ORDER BY local_read DESC, stamp, link, id
        """,
    )
    suspend fun removableBodies(): List<BodySize>

    @Query("SELECT feed, label_ids FROM local_entries WHERE local_starred = 1")
    suspend fun stars(): List<FeedLabels>

    @Query("SELECT id, feed FROM entries WHERE id IN (:ids)")
    suspend fun feedsOf(ids: List<String>): List<EntryFeed>

    // Queued changes

    @Insert
    suspend fun insertEdit(row: EditRow): Long

    @Update
    suspend fun updateEdit(row: EditRow)

    @Query("SELECT * FROM edits ORDER BY sequence")
    suspend fun edits(): List<EditRow>

    /** One change per article at a time, so a star never overtakes an earlier read. */
    @Query("SELECT * FROM edits WHERE sequence IN (SELECT min(sequence) FROM edits GROUP BY entry) ORDER BY sequence")
    suspend fun queueHeads(): List<EditRow>

    @Query("SELECT count(*) FROM edits")
    suspend fun editCount(): Int

    @Query("SELECT * FROM edits WHERE entry = :entry AND read_change = :readChange ORDER BY sequence LIMIT 1")
    suspend fun nextEdit(entry: String, readChange: Boolean): EditRow?

    @Query("DELETE FROM edits WHERE sequence = :sequence")
    suspend fun deleteEdit(sequence: Long)

    @Query("DELETE FROM edits WHERE entry = :entry AND read_change = :readChange")
    suspend fun deleteFieldEdits(entry: String, readChange: Boolean)

    @Query("DELETE FROM edits WHERE entry IN (:entries)")
    suspend fun deleteEditsFor(entries: List<String>): Int

    @Query(
        """
        SELECT feed, label_ids, read - local_read AS delta FROM local_entries
        WHERE id IN (SELECT entry FROM edits WHERE read_change = 1) AND read != local_read
        """,
    )
    suspend fun readDeltas(): List<ReadDelta>

    @Query(
        """
        SELECT coalesce(sum(local_starred - starred), 0) FROM local_entries
        WHERE id IN (SELECT entry FROM edits WHERE read_change = 0)
        """,
    )
    suspend fun starredDelta(): Int
}

/** Highlights and notes the server returned, for one article or for the whole library, as compressed JSON. */
@Entity(tableName = "highlight_cache")
class HighlightCacheRow(@PrimaryKey val name: String, val saved: Long, val data: ByteArray)

/** A highlight or note change waiting for the server. [position] is its place in the queue. */
@Entity(tableName = "highlight_edits")
data class HighlightEditRow(@PrimaryKey val position: Int, val id: String, val entry: String, val data: String)

@Dao
interface HighlightDao {
    @Query("SELECT data FROM highlight_cache WHERE name = :name")
    suspend fun cached(name: String): ByteArray?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putCached(row: HighlightCacheRow)

    @Query(
        """
        DELETE FROM highlight_cache WHERE name IN (
            SELECT name FROM highlight_cache WHERE name LIKE :prefix || '%'
            ORDER BY saved DESC, name LIMIT -1 OFFSET :keep
        )
        """,
    )
    suspend fun trimCache(prefix: String, keep: Int)

    @Query("DELETE FROM highlight_cache")
    suspend fun clearCache()

    @Query("SELECT * FROM highlight_edits ORDER BY position")
    suspend fun edits(): List<HighlightEditRow>

    @Query("DELETE FROM highlight_edits")
    suspend fun deleteEdits()

    @Insert
    suspend fun insertEdits(rows: List<HighlightEditRow>)

    /** A receipt can rewrite several queued changes. They have to land together or not at all. */
    @Transaction
    suspend fun replaceEdits(rows: List<HighlightEditRow>) {
        deleteEdits()
        insertEdits(rows)
    }
}

@Database(
    entities = [
        SettingRow::class, EntryRow::class, BodyRow::class, EditRow::class,
        HighlightCacheRow::class, HighlightEditRow::class,
    ],
    views = [LocalEntryRow::class],
    version = 2,
    autoMigrations = [AutoMigration(from = 1, to = 2)],
)
abstract class PaperDatabase : RoomDatabase() {
    abstract fun library(): LibraryDao
    abstract fun highlights(): HighlightDao
}
