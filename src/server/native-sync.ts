import type { DatabaseSync } from 'node:sqlite'
import { NATIVE_SYNC_VERSION } from './auth-schema.js'
import { transaction } from './transaction.js'

// Tombstones are small. Keep enough to cover a large retention purge without forcing resyncs.
export const retainedDeletions = 100_000

export function migrateNativeSync(db: DatabaseSync, upgrading: boolean) {
  transaction(db, () => {
    db.exec(`
      CREATE TABLE IF NOT EXISTS sync_deletions (
        revision INTEGER PRIMARY KEY AUTOINCREMENT, entry_id TEXT NOT NULL, sequence INTEGER NOT NULL, modified_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS sync_deletions_cursor ON sync_deletions(modified_ms, sequence);
      CREATE TABLE IF NOT EXISTS sync_history_floor (id INTEGER PRIMARY KEY CHECK(id=1), since_ms INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS library_save_receipts (client_id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL, entry_id TEXT NOT NULL);
      CREATE TRIGGER IF NOT EXISTS sync_article_deleted BEFORE DELETE ON article_arrivals BEGIN
        INSERT INTO sync_deletions(entry_id, sequence, modified_ms)
          VALUES(old.entry_id, old.sequence, CAST(unixepoch('subsec') * 1000 AS INTEGER));
        UPDATE sync_history_floor SET since_ms = max(since_ms,
          (SELECT modified_ms + 1 FROM sync_deletions WHERE revision = last_insert_rowid() - ${retainedDeletions}))
          WHERE EXISTS (SELECT 1 FROM sync_deletions WHERE revision = last_insert_rowid() - ${retainedDeletions});
        DELETE FROM sync_deletions WHERE revision <= last_insert_rowid() - ${retainedDeletions};
      END;
      PRAGMA user_version = ${NATIVE_SYNC_VERSION};
    `)
    db.prepare('INSERT OR IGNORE INTO sync_history_floor VALUES(1, ?)').run(upgrading ? Date.now() + 1 : 0)
  })
}

export function articleChanges(db: DatabaseSync, since: number, after: number, now: number, limit: number) {
  const page = db.prepare(`SELECT entry_id AS id, arrival_sequence AS linkNumber, greader_modified_ms AS modifiedAtMs,
      feed_id AS feedId, read, starred, state_revision AS stateRevision, 0 AS deleted
    FROM entry_state WHERE (greader_modified_ms, arrival_sequence) > (?, ?) AND greader_modified_ms < ?
    UNION ALL
    SELECT entry_id, sequence, modified_ms, NULL, NULL, NULL, NULL, 1 FROM sync_deletions
    WHERE (modified_ms, sequence) > (?, ?) AND modified_ms < ?
      AND NOT EXISTS (SELECT 1 FROM entries WHERE id = sync_deletions.entry_id)
    ORDER BY modifiedAtMs, linkNumber LIMIT ?`).all(since, after, now, since, after, now, limit)
  const memberships = db.prepare('SELECT label_id FROM entry_labels WHERE sequence = ? ORDER BY label_id')
  const entries = page.filter(row => !row.deleted).map(({ deleted, read, starred, ...row }) => ({
    ...row, read: Boolean(read), starred: Boolean(starred), labelIds: memberships.all(row.linkNumber).map(item => Number(item.label_id)),
  }))
  const last = page.length === limit ? page.at(-1) : undefined
  return {
    entries, deletedEntryIds: page.filter(row => row.deleted).map(row => String(row.id)),
    labels: db.prepare('SELECT id, title FROM article_labels ORDER BY id').all(),
    reset: since !== 0 && since < Number(db.prepare('SELECT since_ms FROM sync_history_floor').get()!.since_ms),
    cursor: last ? Number(last.modifiedAtMs) : now, cursorLinkNumber: last ? Number(last.linkNumber) : 0, hasMore: !!last,
  }
}
