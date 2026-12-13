import { createHash } from 'node:crypto'
import type { DatabaseSync, SQLOutputValue } from 'node:sqlite'
import type { Annotation, AnnotationPage, PassageAnchor } from '../shared/annotations.js'
import { ANNOTATION_IDEMPOTENCY_VERSION } from './auth-schema.js'
import { decodeHtmlText } from './text.js'
import { transaction } from './transaction.js'
import type { ReadwiseOutbox } from './readwise-outbox.js'

export const ANNOTATIONS_VERSION = 24

export function hasAnnotations(db: DatabaseSync) {
  return Boolean(db.prepare("SELECT 1 FROM sqlite_schema WHERE type='table' AND name='annotations'").get())
}

export function migrateAnnotations(db: DatabaseSync, currentVersion: number) {
  transaction(db, () => db.exec(`
    CREATE TABLE IF NOT EXISTS annotations (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE RESTRICT,
      parent_id INTEGER REFERENCES annotations(id) ON DELETE CASCADE,
      anchor TEXT,
      note TEXT NOT NULL DEFAULT '',
      revision INTEGER NOT NULL DEFAULT 1,
      created_at TEXT NOT NULL,
      CHECK ((anchor IS NULL AND note != '') OR (anchor IS NOT NULL AND parent_id IS NULL AND note = ''))
    );
    CREATE INDEX IF NOT EXISTS annotations_entry ON annotations(entry_id, id);
    CREATE INDEX IF NOT EXISTS annotations_parent ON annotations(parent_id);
    PRAGMA user_version = ${Math.max(currentVersion, ANNOTATIONS_VERSION)};
  `))
}

export function migrateAnnotationSync(db: DatabaseSync) {
  if (!db.prepare("SELECT 1 FROM pragma_table_info('annotations') WHERE name = 'updated_at_ms'").get()) {
    db.exec(`ALTER TABLE annotations ADD COLUMN updated_at_ms INTEGER NOT NULL DEFAULT 0;
      UPDATE annotations SET updated_at_ms = COALESCE(strftime('%s', created_at) * 1000, CAST(unixepoch('subsec') * 1000 AS INTEGER));`)
  }
  db.exec(`
    CREATE INDEX IF NOT EXISTS annotations_updated ON annotations(updated_at_ms);
    CREATE TABLE IF NOT EXISTS annotation_deletions (
      id INTEGER PRIMARY KEY, entry_id TEXT NOT NULL, deleted_at_ms INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS annotation_deletions_time ON annotation_deletions(deleted_at_ms);
  `)
}

export function migrateAnnotationIdempotency(db: DatabaseSync) {
  transaction(db, () => {
    // Receipts outlive annotations, including notes removed by a cascading delete.
    db.exec(`
      CREATE TABLE IF NOT EXISTS annotation_create_receipts (
        client_id TEXT PRIMARY KEY NOT NULL,
        fingerprint TEXT NOT NULL,
        annotation_id INTEGER
      );
    `)
    if (!db.prepare("SELECT 1 FROM pragma_table_info('annotations') WHERE name = 'client_id'").get()) {
      db.exec('ALTER TABLE annotations ADD COLUMN client_id TEXT REFERENCES annotation_create_receipts(client_id)')
    }
    db.exec(`PRAGMA user_version = ${ANNOTATION_IDEMPOTENCY_VERSION}`)
  })
}

const annotationRows = `SELECT a.id, a.entry_id AS entryId, a.parent_id AS parentId,
  a.anchor, a.note, a.revision, a.created_at AS createdAt,
  e.title, COALESCE(NULLIF(e.author, ''), c.byline, '') AS author, e.url, e.published_at AS publishedAt, n.sequence AS linkNumber
  FROM annotations a JOIN entries e ON e.id = a.entry_id JOIN article_arrivals n ON n.entry_id = a.entry_id
  LEFT JOIN article_cache c ON c.url = e.url`

function annotationFromRow(row: Record<string, SQLOutputValue>): Annotation {
  return { ...row, title: decodeHtmlText(String(row.title)), author: decodeHtmlText(String(row.author)),
    anchor: row.anchor ? JSON.parse(String(row.anchor)) : null } as Annotation
}

export class AnnotationError extends Error {
  constructor(readonly status: number, message: string) { super(message) }
}

function noteText(note: unknown) {
  if (typeof note !== 'string' || !note.trim() || note.length > 32000) throw new AnnotationError(400, 'Enter a note of up to 32,000 characters.')
  return note.trim()
}

function passage(value: PassageAnchor) {
  const { body, quote, position } = value
  if (!['feed', 'full'].includes(body) || typeof quote?.exact !== 'string' || !quote.exact.trim() || quote.exact.length > 32000
    || typeof quote.prefix !== 'string' || quote.prefix.length > 64 || typeof quote.suffix !== 'string' || quote.suffix.length > 64
    || !Number.isSafeInteger(position?.start) || position.start < 0 || !Number.isSafeInteger(position.end)
    || position.end - position.start !== quote.exact.length) throw new AnnotationError(400, 'Select a passage of up to 32,000 characters.')
  return JSON.stringify({ body, quote: { exact: quote.exact, prefix: quote.prefix, suffix: quote.suffix }, position: { start: position.start, end: position.end } })
}

export const ANNOTATIONS_PER_ARTICLE = 500
const PAGE_SIZE = 50
const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i
interface AnnotationInput { entryId?: unknown; parentId?: unknown; note?: unknown; anchor?: PassageAnchor; clientId?: unknown }

export class AnnotationStore {
  constructor(private readonly db: DatabaseSync, private readonly readwise?: ReadwiseOutbox) {
    // SQLite's LIKE only folds ASCII by default.
    db.function('annotation_lower', { deterministic: true }, value => typeof value === 'string' ? value.toLowerCase() : value)
  }

  articleIds(after: string) {
    return this.db.prepare('SELECT DISTINCT entry_id FROM annotations WHERE entry_id > ? ORDER BY entry_id LIMIT ?')
      .all(after, PAGE_SIZE).map(row => String(row.entry_id))
  }

  list(entryId?: string, before = Number.MAX_SAFE_INTEGER, limit = PAGE_SIZE, query?: string): AnnotationPage {
    if (!Number.isSafeInteger(before) || before < 1 || !Number.isSafeInteger(limit) || limit < 1 || limit > PAGE_SIZE)
      throw new AnnotationError(400, 'Invalid annotation page.')
    const args: (string | number)[] = [before]
    const conditions = ['a.id < ?']
    if (entryId !== undefined) { conditions.push('a.entry_id = ?'); args.push(entryId) }
    const term = query?.trim().slice(0, 200)
    if (term) {
      const like = `%${term.toLowerCase().replace(/[\\%_]/g, '\\$&')}%`
      const fields = ['a.note', "json_extract(a.anchor, '$.quote.exact')", 'e.title', 'e.author', 'c.byline',
        "(SELECT json_extract(anchor, '$.quote.exact') FROM annotations WHERE id = a.parent_id)"]
      conditions.push(`(${fields.map(field => `annotation_lower(${field}) LIKE ? ESCAPE '\\'`).join(' OR ')})`)
      args.push(...fields.map(() => like))
    }
    const rows = this.db.prepare(`${annotationRows} WHERE ${conditions.join(' AND ')} ORDER BY a.id DESC LIMIT ?`).all(...args, limit + 1)
    const items = rows.slice(0, limit).map(annotationFromRow)
    const parents: Record<number, PassageAnchor> = {}
    if (entryId === undefined || term) {
      const missing = new Set(items.flatMap(row => row.parentId === null ? [] : [row.parentId]))
      for (const row of items) missing.delete(row.id)
      if (missing.size) {
        const anchors = this.db.prepare(`SELECT id, anchor FROM annotations WHERE id IN (${[...missing].map(() => '?').join(',')})`).all(...missing)
        for (const parent of anchors) parents[Number(parent.id)] = JSON.parse(String(parent.anchor))
      }
    }
    return { items, parents, next: rows.length > limit ? items[limit - 1].id : null }
  }

  changes(since: number) {
    return {
      updated: this.db.prepare(`${annotationRows} WHERE a.updated_at_ms >= ? ORDER BY a.updated_at_ms, a.id`).all(since).map(annotationFromRow),
      deleted: this.db.prepare(`SELECT id, entry_id AS entryId, deleted_at_ms AS deletedAtMs FROM annotation_deletions
        WHERE deleted_at_ms >= ? ORDER BY deleted_at_ms, id`).all(since),
    }
  }

  create(input: AnnotationInput) {
    return this.createWithReceipt(input).id
  }

  createWithReceipt(input: AnnotationInput) {
    if (typeof input?.entryId !== 'string' || !input.entryId) throw new AnnotationError(400, 'Choose an article.')
    const entryId = input.entryId
    const parentId = input.parentId ?? null
    const anchor = input.anchor ? passage(input.anchor) : null
    if (anchor && (parentId != null || input.note != null)) throw new AnnotationError(400, 'Save the highlight before adding its note.')
    const note = anchor ? '' : noteText(input.note)
    if (parentId !== null && (typeof parentId !== 'number' || !Number.isSafeInteger(parentId)))
      throw new AnnotationError(400, 'Choose a highlight.')
    const key = input.clientId
    if (key !== undefined && (typeof key !== 'string' || !uuid.test(key))) throw new AnnotationError(400, 'Send a valid clientId UUID.')
    const clientId = key?.toLowerCase() ?? null
    return transaction(this.db, () => {
      if (clientId !== null) {
        const fingerprint = createHash('sha256').update(JSON.stringify([entryId, parentId, anchor, note])).digest('hex')
        const claimed = this.db.prepare(`INSERT INTO annotation_create_receipts(client_id, fingerprint) VALUES (?, ?)
          ON CONFLICT(client_id) DO NOTHING`).run(clientId, fingerprint)
        if (!claimed.changes) {
          const receipt = this.db.prepare('SELECT fingerprint, annotation_id FROM annotation_create_receipts WHERE client_id = ?').get(clientId)!
          if (receipt.fingerprint !== fingerprint) throw new AnnotationError(409, 'This clientId was already used with a different annotation payload.')
          return { id: Number(receipt.annotation_id), created: false }
        }
      }
      const now = Date.now()
      if (!this.db.prepare('SELECT 1 FROM entries WHERE id = ?').get(entryId)) throw new AnnotationError(404, 'Article not found.')
      if (this.db.prepare('SELECT 1 FROM annotations WHERE entry_id = ? LIMIT 1 OFFSET ?').get(entryId, ANNOTATIONS_PER_ARTICLE - 1))
        throw new AnnotationError(409, `This article has reached its limit of ${ANNOTATIONS_PER_ARTICLE} highlights and notes.`)
      if (parentId !== null) {
        if (!this.db.prepare('UPDATE annotations SET revision = revision + 1, updated_at_ms = ? WHERE id = ? AND entry_id = ? AND anchor IS NOT NULL')
          .run(now, parentId, entryId).changes)
          throw new AnnotationError(404, 'Highlight not found in this article.')
      }
      const id = Number(this.db.prepare(`INSERT INTO annotations(entry_id, parent_id, anchor, note, created_at, updated_at_ms, client_id)
        VALUES (?, ?, ?, ?, ?, ?, ?)`).run(entryId, parentId, anchor, note, new Date(now).toISOString(), now, clientId).lastInsertRowid)
      if (clientId !== null) this.db.prepare('UPDATE annotation_create_receipts SET annotation_id = ? WHERE client_id = ?').run(id, clientId)
      const highlightId = anchor ? id : parentId
      if (highlightId !== null) this.readwise?.enqueue(highlightId)
      return { id, created: true }
    })
  }

  change(id: number, revision: unknown, edit?: { note?: unknown }) {
    if (!Number.isSafeInteger(id) || !Number.isSafeInteger(revision)) throw new AnnotationError(400, 'Send a valid annotation and revision.')
    transaction(this.db, () => {
      const now = Date.now()
      const row = this.db.prepare('SELECT revision, parent_id, anchor FROM annotations WHERE id = ?').get(id)
      if (!row) throw new AnnotationError(404, 'Annotation not found.')
      if (row.revision !== revision) throw new AnnotationError(409, 'This annotation changed. Reopen your notes before trying again.')
      if (edit) {
        if (row.anchor) throw new AnnotationError(400, 'Only notes can be edited.')
        this.db.prepare('UPDATE annotations SET note = ?, revision = revision + 1, updated_at_ms = ? WHERE id = ?').run(noteText(edit.note), now, id)
      } else {
        this.db.prepare(`INSERT INTO annotation_deletions (id, entry_id, deleted_at_ms)
          SELECT id, entry_id, ? FROM annotations WHERE id = ? OR parent_id = ?`).run(now, id, id)
        this.db.prepare('DELETE FROM annotations WHERE id = ?').run(id)
      }
      if (row.parent_id) this.db.prepare('UPDATE annotations SET revision = revision + 1, updated_at_ms = ? WHERE id = ?').run(now, row.parent_id)
      const highlightId = row.anchor ? id : row.parent_id
      if (typeof highlightId === 'number') this.readwise?.enqueue(highlightId, Boolean(row.anchor))
    })
  }
}
