import { createHash, randomUUID } from 'node:crypto'
import type { PaperDatabase } from './db.js'
import { ReaderError } from './greader-auth.js'

export function saveLibraryUrl(db: PaperDatabase, backendId: string, input: { url?: unknown; title?: unknown; clientId?: unknown }) {
  db.assertLocalBackend(backendId)
  const url = typeof input.url === 'string' && input.url.length <= 8192 ? URL.parse(input.url) : null
  if (!url || !['https:', 'http:'].includes(url.protocol) || url.username || url.password) throw new ReaderError('A valid article URL is required.')
  const title = input.title ?? url.href
  if (typeof title !== 'string' || title.length > 8192) throw new ReaderError('Send a title of up to 8192 characters.')
  const key = input.clientId
  if (key !== undefined && (typeof key !== 'string' || !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(key))) {
    throw new ReaderError('Send a valid clientId UUID.')
  }
  const clientId = key?.toLowerCase()
  return db.transaction(() => {
    const sql = db.greaderDatabase
    const fingerprint = createHash('sha256').update(JSON.stringify([url.href, title])).digest('hex')
    if (clientId) {
      const receipt = sql.prepare('SELECT fingerprint, entry_id FROM library_save_receipts WHERE client_id = ?').get(clientId)
      if (receipt) {
        if (receipt.fingerprint !== fingerprint) throw new ReaderError('This clientId was already used with a different library save.', 409)
        return { id: String(receipt.entry_id), created: false }
      }
    }
    const now = Date.now()
    const id = 'paper:article:' + randomUUID()
    // A local identity supports article edits without scheduling a feed fetch.
    const feedId = db.identities.subscription(backendId, 'paper:library')
    db.identities.adoptArticle(backendId, feedId, id)
    db.upsertEntries([{ id, feedId, feedTitle: 'Saved links', feedUrl: '', title, url: url.href,
      contentHtml: '', author: '', excerpt: '', publishedAt: '', timestamp: now, read: true, starred: true,
      thumbnailUrl: '', readingMinutes: 0, kind: 'article' }])
    if (clientId) sql.prepare('INSERT INTO library_save_receipts VALUES (?, ?, ?)').run(clientId, fingerprint, id)
    return { id, created: true }
  })
}
