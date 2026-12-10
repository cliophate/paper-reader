import type { DatabaseSync } from 'node:sqlite'
import type { ArticleLabel, LabelSummary } from '../shared/article-labels.js'
import { transaction } from './transaction.js'
import { ReaderError } from './greader-auth.js'
import { folderNameKey } from './organization.js'

export const LABEL = 'user/-/label/'

export function labelName(stream: string) {
  const wire = stream.replace(/^user\/paper\//, 'user/-/')
  if (!wire.startsWith(LABEL)) throw new ReaderError('Expected a label stream.')
  return wire.slice(LABEL.length).normalize('NFC')
}

function checkTitle(db: DatabaseSync, title: string, id?: string | number) {
  if (!title || title !== title.trim() || title.length > 120 || /[\u0000-\u001f]/.test(title)) {
    throw new ReaderError('Use a label name of 1 to 120 characters without control characters or surrounding spaces.')
  }
  const key = folderNameKey(title)
  if (key === 'uncategorized' || db.prepare('SELECT title FROM folders').all().some(row => folderNameKey(String(row.title)) === key)) {
    throw new ReaderError('A feed folder already uses this name.', 409)
  }
  const existing = db.prepare('SELECT id FROM article_labels WHERE title_key = ?').get(key)
  if (existing && String(existing.id) !== String(id)) throw new ReaderError('An article label already uses this name.', 409)
  return key
}

function createLabel(db: DatabaseSync, title: string) {
  return Number(db.prepare('INSERT INTO article_labels(title, title_key) VALUES (?, ?)').run(title, checkTitle(db, title)).lastInsertRowid)
}

export function renameLabel(db: DatabaseSync, id: string | number, title: string) {
  if (!db.prepare('UPDATE article_labels SET title = ?, title_key = ? WHERE id = ?').run(title, checkTitle(db, title, id), id).changes)
    throw new ReaderError('Label not found.', 404)
}

export function editArticleLabels(db: DatabaseSync, numbers: bigint[], labels: ReadonlyMap<string, boolean>) {
  if (!numbers.length) return
  const lookup = db.prepare('SELECT id FROM article_labels WHERE title = ?')
  const add = db.prepare('INSERT OR IGNORE INTO entry_labels(label_id, sequence) VALUES (?, ?)')
  const remove = db.prepare('DELETE FROM entry_labels WHERE label_id = ? AND sequence = ?')
  for (const [title, set] of labels) {
    let id = lookup.get(title)?.id
    if (id === undefined) {
      if (!set) { checkTitle(db, title); continue }
      id = createLabel(db, title)
    }
    const edit = set ? add : remove
    for (const number of numbers) edit.run(id, number)
  }
}

export function labelId(value: unknown) {
  const id = typeof value === 'string' && /^[1-9]\d*$/.test(value) ? Number(value) : value
  if (typeof id !== 'number' || !Number.isSafeInteger(id) || id < 1) throw new ReaderError('Invalid label ID.')
  return id
}

function titleInput(value: unknown) {
  if (typeof value !== 'string') throw new ReaderError('Enter a label name.')
  return value.normalize('NFC')
}

export class ArticleLabels {
  constructor(private readonly db: DatabaseSync) {}

  list(id?: number): LabelSummary[] {
    return this.db.prepare(`SELECT l.id, l.title, count(m.sequence) AS count,
      count(s.entry_id) AS unreadCount
      FROM article_labels l LEFT JOIN entry_labels m ON m.label_id = l.id
      LEFT JOIN entry_state s ON s.arrival_sequence = m.sequence AND s.read = 0
        AND NOT EXISTS (SELECT 1 FROM muted_entries WHERE entry_id = s.entry_id)
      ${id === undefined ? '' : 'WHERE l.id = ?'} GROUP BY l.id ORDER BY l.title COLLATE NOCASE, l.title`)
      .all(...(id === undefined ? [] : [id])).map(row => ({
        id: Number(row.id), title: String(row.title), count: Number(row.count), unreadCount: Number(row.unreadCount),
      }))
  }

  require(id: number) {
    if (!this.db.prepare('SELECT 1 FROM article_labels WHERE id = ?').get(id)) throw new ReaderError('Label not found.', 404)
    return id
  }

  save(value: unknown, id?: number) {
    return transaction(this.db, () => {
      if (id !== undefined) this.require(id)
      const title = titleInput(value)
      if (id === undefined) return this.list(createLabel(this.db, title))[0]
      renameLabel(this.db, id, title)
      return this.list(id)[0]
    })
  }

  remove(id: number) {
    if (!this.db.prepare('DELETE FROM article_labels WHERE id = ?').run(id).changes) throw new ReaderError('Label not found.', 404)
  }

  edit(entryId: string, input: { labelId?: unknown; title?: unknown }, attach: boolean) {
    if ((input.labelId === undefined) === (input.title === undefined)) throw new ReaderError('Provide a label ID or a new label name.')
    return transaction(this.db, () => {
      const entry = this.db.prepare('SELECT sequence FROM article_arrivals WHERE entry_id = ?').get(entryId)
      if (!entry) throw new ReaderError('Article not found.', 404)
      const id = input.title === undefined ? this.require(labelId(input.labelId)) : createLabel(this.db, titleInput(input.title))
      this.db.prepare(attach ? 'INSERT OR IGNORE INTO entry_labels(label_id, sequence) VALUES (?, ?)'
        : 'DELETE FROM entry_labels WHERE label_id = ? AND sequence = ?').run(id, entry.sequence)
      return this.forEntries(JSON.stringify([entryId])).get(entryId) ?? []
    })
  }

  forEntries(ids: string) {
    const labels = new Map<string, ArticleLabel[]>()
    const rows = this.db.prepare(`SELECT a.entry_id, l.id, l.title
      FROM json_each(?) wanted CROSS JOIN article_arrivals a ON a.entry_id = wanted.value
      JOIN entry_labels m ON m.sequence = a.sequence JOIN article_labels l ON l.id = m.label_id
      ORDER BY l.title COLLATE NOCASE, l.title`).all(ids)
    for (const row of rows) {
      const id = String(row.entry_id)
      const items = labels.get(id) ?? []
      items.push({ id: Number(row.id), title: String(row.title) })
      labels.set(id, items)
    }
    return labels
  }
}
