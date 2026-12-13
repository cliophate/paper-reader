import type { DatabaseSync } from 'node:sqlite'
import { READWISE_SYNC_VERSION } from './auth-schema.js'
import { decodeHtmlText } from './text.js'
import { transaction } from './transaction.js'
import type { ReadwiseSyncStatus } from '../shared/readwise.js'

export function migrateReadwiseSync(db: DatabaseSync) {
  transaction(db, () => db.exec(`
    CREATE TABLE IF NOT EXISTS readwise_sync (
      id INTEGER PRIMARY KEY CHECK(id = 1),
      token_hash TEXT NOT NULL DEFAULT '',
      verified INTEGER NOT NULL DEFAULT 0,
      enabled INTEGER NOT NULL DEFAULT 0,
      retry_at INTEGER NOT NULL DEFAULT 0,
      last_synced_at INTEGER,
      last_error TEXT,
      backfill_total INTEGER
    );
    INSERT OR IGNORE INTO readwise_sync(id) VALUES (1);
    CREATE TABLE IF NOT EXISTS readwise_outbox (
      annotation_id INTEGER PRIMARY KEY,
      revision INTEGER NOT NULL DEFAULT 1,
      pending INTEGER NOT NULL DEFAULT 1,
      deleted INTEGER NOT NULL DEFAULT 0,
      backfill INTEGER NOT NULL DEFAULT 0,
      attempts INTEGER NOT NULL DEFAULT 0,
      next_attempt_at INTEGER NOT NULL DEFAULT 0,
      create_payload TEXT,
      remote_id INTEGER,
      duplicate INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX IF NOT EXISTS readwise_outbox_due ON readwise_outbox(next_attempt_at, annotation_id) WHERE pending = 1;
    PRAGMA user_version = ${READWISE_SYNC_VERSION};
  `))
}

export interface ReadwiseHighlight {
  text: string
  title?: string
  author?: string
  source_url?: string
  source_type: 'paper'
  category: 'articles'
  note: string
  location: number
  location_type: 'offset'
  highlighted_at: string
  highlight_url: string
}

export interface ReadwiseJob {
  annotationId: number
  revision: number
  deleted: number
  attempts: number
  createPayload: string | null
  remoteId: number | null
  duplicate: number
}

interface SyncState {
  token_hash: string
  verified: number
  enabled: number
  retry_at: number
  last_synced_at: number | null
  last_error: string | null
  backfill_total: number | null
}

export function limitReadwiseText(text: string, limit = 8191) {
  return Array.from(text).slice(0, limit).join('')
}

export class ReadwiseOutbox {
  constructor(private readonly db: DatabaseSync) {}

  state() {
    return this.db.prepare('SELECT * FROM readwise_sync WHERE id = 1').get() as unknown as SyncState
  }

  status(tokenHash: string, now: number): ReadwiseSyncStatus {
    const state = this.state()
    const tokenConfigured = Boolean(tokenHash)
    const tokenVerified = tokenConfigured && state.token_hash === tokenHash && Boolean(state.verified)
    const counts = this.db.prepare(`SELECT COUNT(*) AS pending, COUNT(*) FILTER (WHERE backfill = 1) AS backfill
      FROM readwise_outbox WHERE pending = 1`).get()!
    return {
      tokenConfigured, tokenVerified, enabled: tokenVerified && Boolean(state.enabled),
      pending: Number(counts.pending),
      lastSyncedAt: state.last_synced_at === null ? null : new Date(state.last_synced_at).toISOString(),
      lastError: state.token_hash !== tokenHash ? 'Verify and save a Readwise token to resume sync.' : state.last_error,
      retryAt: state.retry_at > now ? new Date(state.retry_at).toISOString() : null,
      backfill: state.backfill_total === null ? null : {
        total: state.backfill_total, completed: state.backfill_total - Number(counts.backfill),
      },
    }
  }

  configure(tokenHash: string) {
    transaction(this.db, () => {
      // The auth endpoint does not identify the account. Never reuse remote IDs with a different token.
      if (this.state().token_hash !== tokenHash) {
        this.db.exec('DELETE FROM readwise_outbox')
        this.db.prepare(`UPDATE readwise_sync SET token_hash = ?, enabled = 0, retry_at = 0,
          last_synced_at = NULL, last_error = NULL, backfill_total = NULL WHERE id = 1`).run(tokenHash)
      }
      this.db.prepare('UPDATE readwise_sync SET verified = ?, last_error = NULL WHERE id = 1').run(Number(Boolean(tokenHash)))
    })
  }

  setEnabled(enabled: boolean) {
    this.db.prepare('UPDATE readwise_sync SET enabled = ? WHERE id = 1').run(Number(enabled))
  }

  enqueue(annotationId: number, deleted = false) {
    // Called inside the annotation transaction. Keep tracking previously queued highlights while paused.
    this.db.prepare(`INSERT INTO readwise_outbox(annotation_id, deleted)
      SELECT ?, ? WHERE EXISTS (SELECT 1 FROM readwise_outbox WHERE annotation_id = ?)
        OR (? = 0 AND (SELECT enabled FROM readwise_sync WHERE id = 1) = 1)
      ON CONFLICT(annotation_id) DO UPDATE SET revision = revision + 1, pending = 1, deleted = excluded.deleted`)
      .run(annotationId, Number(deleted), annotationId, Number(deleted))
  }

  backfill() {
    transaction(this.db, () => {
      if (this.state().backfill_total !== null) return
      this.db.exec(`INSERT INTO readwise_outbox(annotation_id, backfill)
        SELECT id, 1 FROM annotations WHERE anchor IS NOT NULL
        ON CONFLICT(annotation_id) DO UPDATE SET backfill = pending;
        UPDATE readwise_sync SET backfill_total = (SELECT COUNT(*) FROM annotations WHERE anchor IS NOT NULL) WHERE id = 1;`)
    })
  }

  due(now: number, limit: number) {
    return this.db.prepare(`SELECT annotation_id AS annotationId, revision, deleted, attempts,
      create_payload AS createPayload, remote_id AS remoteId, duplicate FROM readwise_outbox
      WHERE pending = 1 AND next_attempt_at <= ? ORDER BY next_attempt_at, annotation_id LIMIT ?`)
      .all(now, limit) as unknown as ReadwiseJob[]
  }

  note(id: number) {
    let remaining = 8191
    let note = ''
    for (const row of this.db.prepare('SELECT note FROM annotations WHERE parent_id = ? ORDER BY id').iterate(id)) {
      const part = Array.from(note ? '\n\n' + row.note : String(row.note)).slice(0, remaining)
      note += part.join('')
      remaining -= part.length
      if (!remaining) break
    }
    return note
  }

  highlight(id: number, publicUrl: string): ReadwiseHighlight {
    const row = this.db.prepare(`SELECT a.anchor, a.created_at, e.title, e.url, n.sequence,
      COALESCE(NULLIF(e.author, ''), c.byline, '') AS author
      FROM annotations a JOIN entries e ON e.id = a.entry_id JOIN article_arrivals n ON n.entry_id = a.entry_id
      LEFT JOIN article_cache c ON c.url = e.url WHERE a.id = ?`).get(id)!
    const anchor = JSON.parse(String(row.anchor))
    const link = new URL(`/a/${row.sequence}?annotation=${id}`, publicUrl)
    link.username = ''
    link.password = ''
    let sourceUrl: string | undefined
    try {
      const url = new URL(String(row.url))
      if (['http:', 'https:'].includes(url.protocol) && !url.username && !url.password && url.href.length <= 2047) sourceUrl = url.href
    } catch { /* The source URL is optional. */ }
    return {
      text: limitReadwiseText(anchor.quote.exact.trim()),
      title: limitReadwiseText(decodeHtmlText(String(row.title)), 511) || undefined,
      author: limitReadwiseText(decodeHtmlText(String(row.author)), 1024) || undefined,
      source_url: sourceUrl, source_type: 'paper', category: 'articles',
      note: this.note(id), location: anchor.position.start, location_type: 'offset',
      highlighted_at: String(row.created_at), highlight_url: link.href,
    }
  }

  rememberPayload(id: number, payload: ReadwiseHighlight) {
    this.db.prepare('UPDATE readwise_outbox SET create_payload = ? WHERE annotation_id = ?').run(JSON.stringify(payload), id)
  }

  rememberId(id: number, remoteId: number) {
    this.db.prepare('UPDATE readwise_outbox SET remote_id = ? WHERE annotation_id = ?').run(remoteId, id)
  }

  markDuplicate(id: number) {
    this.db.prepare('UPDATE readwise_outbox SET duplicate = 1 WHERE annotation_id = ?').run(id)
  }

  finish(job: ReadwiseJob, now: number) {
    transaction(this.db, () => {
      if (job.deleted) this.db.prepare('DELETE FROM readwise_outbox WHERE annotation_id = ? AND revision = ?').run(job.annotationId, job.revision)
      else this.db.prepare(`UPDATE readwise_outbox SET pending = 0, backfill = 0, attempts = 0, next_attempt_at = 0
        WHERE annotation_id = ? AND revision = ?`).run(job.annotationId, job.revision)
      this.db.prepare(`UPDATE readwise_sync SET last_synced_at = ?,
        last_error = CASE WHEN NOT EXISTS (SELECT 1 FROM readwise_outbox WHERE pending = 1 AND attempts > 0)
        THEN NULL ELSE last_error END WHERE id = 1`).run(now)
    })
  }

  fail(jobs: ReadwiseJob[], message: string, now: number, retryAt?: number) {
    transaction(this.db, () => {
      const postpone = this.db.prepare('UPDATE readwise_outbox SET attempts = attempts + 1, next_attempt_at = ? WHERE annotation_id = ?')
      for (const job of jobs) {
        const delay = Math.min(3600, 5 * 2 ** job.attempts) * 1000
        postpone.run(retryAt ?? now + delay, job.annotationId)
      }
      this.db.prepare('UPDATE readwise_sync SET last_error = ?, retry_at = MAX(retry_at, ?) WHERE id = 1').run(message, retryAt ?? 0)
    })
  }

  revoke(message: string) {
    this.db.prepare('UPDATE readwise_sync SET enabled = 0, verified = 0, last_error = ? WHERE id = 1').run(message)
  }
}
