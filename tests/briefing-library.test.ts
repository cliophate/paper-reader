import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { BriefingLibraryService } from '../src/server/briefing-library'
import { PaperDatabase, type BriefingRecord } from '../src/server/db'
import type { Entry } from '../src/server/types'

let directory: string, db: PaperDatabase
const article = (id: string): Entry => ({ id, title: `Synthetic story ${id}`, feedId: 'feed/one', feedTitle: 'Synthetic feed',
  feedUrl: 'https://example.test/feed', author: '', url: `https://example.test/${id}`, contentHtml: '<p>Synthetic report.</p>',
  excerpt: 'Synthetic report.', publishedAt: '2026-11-14T08:00:00Z', timestamp: 1, read: false, starred: false,
  readingMinutes: 1, thumbnailUrl: '', kind: 'article' })

function seed(missing = false) {
  db.upsertEntries(['one', 'two', 'background', 'unrelated'].map(article))
  const record: BriefingRecord = { id: 'briefing', kind: 'morning', subject: 'Synthetic briefing', html: '<p>Email briefing</p>', text: 'Email briefing',
    status: 'generated', windowStart: '2026-11-14T07:00:00Z', cutoff: '2026-11-14T08:00:00Z', createdAt: '2026-11-14T08:00:00Z',
    deliveredAt: null, acknowledgedAt: null, tokenHash: '0'.repeat(64),
    selection: { news: [{ headline: 'Synthetic development', summary: 'Two sources.', entryIds: ['one', 'two'], backgroundEntryIds: ['background'] }], worthNoticing: [], social: [] } }
  db.createBriefing(record, [{ id: 'one', section: 'news' }, { id: 'two', section: 'news' },
    { id: 'one', section: 'worth-noticing' }, ...(missing ? [{ id: 'missing', section: 'news' }] : [])])
  return record
}
beforeEach(() => { directory = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-briefing-library-')); db = new PaperDatabase(path.join(directory, 'paper.sqlite')) })
afterEach(() => { db.close(); fs.rmSync(directory, { recursive: true, force: true }) })

describe('briefing acknowledgement', () => {
  it('keeps on-demand editions outside the delivery lookup and cutoff after acknowledgement', async () => {
    const record = seed()
    db.createBriefing({ ...record, id: 'later', status: 'on-demand', cutoff: '2026-11-14T09:00:00Z' }, [])
    const job = {
      id: 'scheduled', kind: 'morning', editionStart: Date.parse('2026-11-14T00:00:00Z'), editionEnd: Date.parse('2026-11-15T00:00:00Z'),
    } as Parameters<typeof db.briefingDelivery.edition>[0]
    expect(db.unreadBriefingCount()).toBe(2)
    expect(db.briefingDelivery.edition(job)).toBe(record.id)
    db.markDelivered(record.id)
    await new BriefingLibraryService(db, async () => {}).markRead('later')
    expect(db.unreadBriefingCount()).toBe(1)
    expect(db.lastDeliveredCutoff()).toBe(record.cutoff)
    expect(db.briefingDelivery.edition(job, true)).toBe(record.id)
    expect(db.briefingDelivery.edition(job)).toBe(record.id)
  })

  it('lists recent briefings with distinct source counts and feedback without loading their bodies', () => {
    const record = seed(true)
    db.createBriefing({ ...record, id: 'later', createdAt: '2026-11-15T08:00:00Z' }, [])
    db.setBriefingFeedback(record.id, 'useful')
    db.editLocalEntryState(['one'], 'read')
    const getBriefing = vi.spyOn(db, 'getBriefing')
    const feedbackQuery = vi.spyOn(db, 'getBriefingFeedback')
    const readCountQuery = vi.spyOn(db, 'briefingReadCounts')
    const library = new BriefingLibraryService(db, async () => {})
    const summaries = db.listBriefings().map(briefing => library.summary(briefing))
    expect(summaries).toMatchObject([
      { id: 'later', feedback: null, entryCount: 0, unreadCount: 0, missingCount: 0 },
      { id: record.id, feedback: 'useful', entryCount: 3, unreadCount: 1, missingCount: 1 },
    ])
    expect(summaries[1]).not.toHaveProperty('html')
    expect(summaries[1]).not.toHaveProperty('selection')
    expect(db.listBriefings(1).map(({ id }) => id)).toEqual(['later'])
    expect(getBriefing).not.toHaveBeenCalled()
    expect(feedbackQuery).not.toHaveBeenCalled()
    expect(readCountQuery).not.toHaveBeenCalled()
  })

  it('waits for the source update, deduplicates requests, and leaves background and unrelated stories unread', async () => {
    const record = seed()
    let finish!: () => void
    const write = vi.fn((ids: string[]) => new Promise<void>(resolve => { finish = () => { db.editLocalEntryState(ids, 'read'); resolve() } }))
    const library = new BriefingLibraryService(db, write)
    expect(library.summary(record)).toMatchObject({ entryCount: 2, unreadCount: 2, missingCount: 0 })
    expect(library.detail(record).sources.map(source => source.id).sort()).toEqual(['background', 'one', 'two'])
    const first = library.markRead(record.id)
    expect(library.markRead(record.id)).toBe(first)
    expect(db.getBriefing(record.id)?.acknowledgedAt).toBeNull()
    finish()
    const result = await first
    expect(write).toHaveBeenCalledOnce()
    expect(new Set(result.sourceIds)).toEqual(new Set(['one', 'two']))
    expect(result.briefing).toMatchObject({ status: 'acknowledged', entryCount: 2, unreadCount: 0, missingCount: 0 })
    expect(result.briefing.acknowledgedAt).toBeTruthy()
    expect(db.localEntry('background')?.read).toBe(false)
    expect(db.localEntry('unrelated')?.read).toBe(false)
  })

  it('preserves unread state and the unacknowledged briefing when the reader rejects a write, then allows retry', async () => {
    const record = seed()
    const write = vi.fn<(ids: string[]) => Promise<void>>().mockRejectedValueOnce(new Error('Reader unavailable'))
      .mockImplementationOnce(async ids => { db.editLocalEntryState(ids, 'read') })
    const library = new BriefingLibraryService(db, write)
    await expect(library.markRead(record.id)).rejects.toThrow('Reader unavailable')
    expect(library.summary(db.getBriefing(record.id)!)).toMatchObject({ acknowledgedAt: null, unreadCount: 2 })
    expect((await library.markRead(record.id)).briefing.unreadCount).toBe(0)
  })

  it('uses current story state even after acknowledgement and reapplies read when a story becomes unread', async () => {
    const record = seed()
    const write = vi.fn(async (ids: string[]) => { db.editLocalEntryState(ids, 'read') })
    const library = new BriefingLibraryService(db, write)
    const first = await library.markRead(record.id)
    db.editLocalEntryState(['one'], 'unread')
    expect(library.summary(db.getBriefing(record.id)!)).toMatchObject({ status: 'acknowledged', unreadCount: 1 })
    const second = await library.markRead(record.id)
    expect(second.briefing.unreadCount).toBe(0)
    expect(second.briefing.acknowledgedAt).toBe(first.briefing.acknowledgedAt)
    expect(write).toHaveBeenCalledTimes(2)
  })

  it('marks available stories and acknowledges the briefing when another source is missing', async () => {
    const record = seed(true)
    const write = vi.fn(async (ids: string[]) => { db.editLocalEntryState(ids, 'read') })
    const library = new BriefingLibraryService(db, write)
    expect(library.summary(record)).toMatchObject({ entryCount: 3, unreadCount: 2, missingCount: 1 })
    const result = await library.markRead(record.id)
    expect(new Set(write.mock.calls[0][0])).toEqual(new Set(['one', 'two']))
    expect(new Set(result.sourceIds)).toEqual(new Set(['one', 'two']))
    expect(result.briefing).toMatchObject({ entryCount: 3, unreadCount: 0, missingCount: 1 })
    expect(result.briefing.acknowledgedAt).toBeTruthy()
    expect(db.localEntry('background')?.read).toBe(false)
    expect(db.localEntry('unrelated')?.read).toBe(false)
    await expect(library.markRead('missing-briefing')).rejects.toMatchObject({ status: 404 })
  })

  it('acknowledges an edition whose sources are all unavailable without calling the writer', async () => {
    const record = seed()
    db.createBriefing({ ...record, id: 'unavailable' }, [{ id: 'missing', section: 'news' }])
    const write = vi.fn(async () => {})
    const result = await new BriefingLibraryService(db, write).markRead('unavailable')
    expect(result.briefing).toMatchObject({ entryCount: 1, unreadCount: 0, missingCount: 1 })
    expect(result.briefing.acknowledgedAt).toBeTruthy()
    expect(result.sourceIds).toEqual([])
    expect(write).not.toHaveBeenCalled()
  })

  it('does not report success if source state changes before the write finishes', async () => {
    const record = seed()
    const library = new BriefingLibraryService(db, async () => {})
    await expect(library.markRead(record.id)).rejects.toMatchObject({ status: 409 })
    expect(db.getBriefing(record.id)?.acknowledgedAt).toBeNull()
  })
})

describe('mark all briefings read', () => {
  type Raw = { db: { prepare: (sql: string) => { all(): unknown[]; run(...args: unknown[]): unknown } } }
  const raw = () => (db as unknown as Raw).db
  const rows = () => raw().prepare('SELECT id, status, acknowledged_at AS at FROM briefings ORDER BY id').all() as Array<{ id: string; status: string; at: string | null }>

  it('acknowledges every unread briefing past the list limit and leaves source articles unread', () => {
    const record = seed()
    for (let index = 0; index < 60; index++) db.createBriefing({ ...record, id: `bulk-${String(index).padStart(2, '0')}`, status: 'delivered', createdAt: `2026-11-1${index % 10}T08:00:00Z` }, [{ id: 'one', section: 'news' }])
    const total = 61
    expect(db.unreadBriefingCount()).toBe(total)
    const library = new BriefingLibraryService(db, async () => {})
    const result = library.markAllRead()
    expect(result.count).toBe(total)
    expect(Number.isNaN(Date.parse(result.acknowledgedAt))).toBe(false)
    expect(db.unreadBriefingCount()).toBe(0)
    expect(db.localEntry('one')!.read).toBe(false)
    expect(db.localEntry('two')!.read).toBe(false)
    expect(db.briefingReadCounts(record.id).unreadCount).toBe(2)
  })

  it('moves only delivered editions to acknowledged', () => {
    const record = seed()
    db.createBriefing({ ...record, id: 'delivered', status: 'delivered', cutoff: '2026-11-14T06:00:00Z' }, [])
    db.createBriefing({ ...record, id: 'on-demand', status: 'on-demand', cutoff: '2026-11-14T09:00:00Z' }, [])
    raw().prepare("UPDATE briefings SET delivered_at = ? WHERE id = 'delivered'").run('2026-11-14T06:05:00Z')
    new BriefingLibraryService(db, async () => {}).markAllRead()
    const byId = Object.fromEntries(rows().map(row => [row.id, row]))
    expect(byId.delivered.status).toBe('acknowledged')
    expect(byId['on-demand'].status).toBe('on-demand')
    expect(byId.briefing.status).toBe('generated')
    expect(Object.values(byId).every(row => row.at)).toBe(true)
    expect(db.lastDeliveredCutoff()).toBe('2026-11-14T06:00:00Z')
  })

  it('keeps an earlier acknowledgement time and returns zero when nothing is unread', () => {
    const record = seed()
    db.createBriefing({ ...record, id: 'early', status: 'acknowledged', acknowledgedAt: '2026-11-13T09:00:00Z' }, [])
    const library = new BriefingLibraryService(db, async () => {})
    expect(library.markAllRead().count).toBe(1)
    expect(rows().find(row => row.id === 'early')!.at).toBe('2026-11-13T09:00:00Z')
    expect(library.markAllRead().count).toBe(0)
    expect(rows().find(row => row.id === 'early')!.at).toBe('2026-11-13T09:00:00Z')
  })
})
