import type { DatabaseSync } from 'node:sqlite'
import { transaction } from './transaction.js'

export function migratePulseCatchUps(db: DatabaseSync) {
  transaction(db, () => db.exec(`
    CREATE TABLE IF NOT EXISTS pulse_catch_ups (
      collection_id TEXT PRIMARY KEY REFERENCES pulse_collections(id) ON DELETE CASCADE,
      revision TEXT NOT NULL,
      summary_json TEXT NOT NULL
    );
    PRAGMA user_version = 19;
  `))
}

export const STORY_CHOICES_VERSION = 27

export function migrateStoryChoices(db: DatabaseSync) {
  transaction(db, () => {
    db.exec(`
      CREATE TABLE IF NOT EXISTS pulse_story_choices (
        collection_id TEXT PRIMARY KEY REFERENCES pulse_collections(id) ON DELETE CASCADE,
        kind TEXT NOT NULL CHECK(kind IN ('follow', 'mute', 'snooze')),
        until_ms INTEGER,
        CHECK ((kind = 'snooze') = (until_ms IS NOT NULL))
      );
      CREATE TABLE IF NOT EXISTS pulse_merge_choices (
        feedback_id TEXT PRIMARY KEY REFERENCES coverage_feedback(id) ON DELETE CASCADE,
        choices_json TEXT NOT NULL
      );
    `)
    if (!db.prepare("SELECT 1 FROM pragma_table_info('pulse_story_choices') WHERE name = 'orphaned_since'").get()) {
      db.exec('ALTER TABLE pulse_story_choices ADD COLUMN orphaned_since INTEGER')
    }
    // Retire combined undo tokens from the preview before the ordinary Undo handler sees them.
    if (db.prepare("SELECT 1 FROM sqlite_schema WHERE name = 'pulse_mute_undo'").get()) {
      db.exec('DELETE FROM undo_actions WHERE token IN (SELECT token FROM pulse_mute_undo); DROP TABLE pulse_mute_undo')
    }
    db.exec(`DROP TABLE IF EXISTS pulse_pending_reads; PRAGMA user_version = ${STORY_CHOICES_VERSION}`)
  })
}

export const PULSE_LIFECYCLE_VERSION = 42
const DAY = 86_400_000
export const LEGACY_CLOSE_MAX_ARTICLES = 40
export const LEGACY_CLOSE_QUIET_AFTER = 21 * DAY

// Adds closed_at and closes legacy collections that grew too large or went quiet.
// A followed collection stays open.
export function migratePulseLifecycle(db: DatabaseSync, now = Date.now()) {
  transaction(db, () => {
    if (!db.prepare("SELECT 1 FROM pragma_table_info('pulse_collections') WHERE name = 'closed_at'").get()) {
      db.exec('ALTER TABLE pulse_collections ADD COLUMN closed_at TEXT')
    }
    db.prepare(`UPDATE pulse_collections SET closed_at = ?
      WHERE closed_at IS NULL
        AND NOT EXISTS (SELECT 1 FROM pulse_story_choices c WHERE c.collection_id = pulse_collections.id AND c.kind = 'follow')
        AND ((SELECT count(*) FROM pulse_memberships m WHERE m.collection_id = pulse_collections.id) >= ?
          OR (SELECT MAX(e.timestamp) FROM pulse_memberships m JOIN entries e ON e.id = m.entry_id WHERE m.collection_id = pulse_collections.id) < ?)`)
      .run(new Date(now).toISOString(), LEGACY_CLOSE_MAX_ARTICLES, now - LEGACY_CLOSE_QUIET_AFTER)
    db.exec(`PRAGMA user_version = ${PULSE_LIFECYCLE_VERSION}`)
  })
}
