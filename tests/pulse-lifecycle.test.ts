import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { PaperDatabase } from '../src/server/db'
import { DATABASE_VERSION } from '../src/server/auth-schema'
import { PULSE_LIFECYCLE_VERSION } from '../src/server/pulse-schema'
import { PULSE_PROMPT, PULSE_REVIEW_PROMPT, PulseService as RealPulseService, comparePulseCollections, reviewPulseGroups, summarizeCollection, validatePulseBatch, type PulseModel } from '../src/server/pulse'
import { CLOSE_MAX_ARTICLES, CLOSE_MIN_AGE, CLOSE_QUIET_AFTER, dottedVersions, hasConflictingVersion, shouldClosePulseCollection, tokenizeWithVersions } from '../src/server/pulse-rules'
import { generatePulseCatchUps } from '../src/server/pulse-catch-up'
import type { PulseCollection, PulseSource } from '../src/shared/pulse'
import type { Entry } from '../src/server/types'

const DAY = 86_400_000
const accept: PulseModel = async (_prompt, input) => ({ decisions: (input as { articles: Array<{ id: string }> }).articles.map(entry => ({ entryId: entry.id, relevant: true, duplicateOf: '', excerpt: '' })) })
class PulseService extends RealPulseService {
  constructor(db: PaperDatabase, model: PulseModel, now: () => number) { super(db, model, true, now, accept, async () => ({ collections: [] })) }
}

let now: number
let directory: string
let db: PaperDatabase
beforeEach(() => { now = Date.now(); directory = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-pulse-lifecycle-')); db = new PaperDatabase(path.join(directory, 'paper.sqlite')) })
afterEach(() => { db.close(); fs.rmSync(directory, { recursive: true, force: true }) })

function article(id: string, title = `Orion 9 feature ${id} explained`, overrides: Partial<Entry> = {}): Entry {
  const publisher = /[02468]$/.test(id) ? 'two' : 'one'
  return { id, title, feedId: `feed/${publisher}`, feedTitle: publisher, feedUrl: `https://${publisher}.test/feed`, author: '', url: `https://${publisher}.test/${id}`,
    contentHtml: `<p>${title}. The release introduces this change.</p>`, excerpt: title, publishedAt: new Date(now).toISOString(), timestamp: now,
    read: false, starred: false, readingMinutes: 2, thumbnailUrl: '', kind: 'article', ...overrides }
}
function save(entries: Entry[], id = 'collection-one', headline = 'Orion 9', scope = 'The Orion 9 release and its features.', createdAt = new Date(now).toISOString()) {
  db.upsertEntries(entries)
  db.savePulseBatch([{ id, headline, scope, entryIds: entries.map(entry => entry.id) }], entries.map(entry => entry.id), createdAt)
}
const proposal = (entries: Entry[], collectionId = '', title = 'Orion 9', scope = 'Features and developments of the Orion 9 release.') =>
  ({ groups: [{ collectionId, title, scope, members: entries.map(entry => ({ entryId: entry.id, evidence: entry.title })) }] })
const many = (count: number, prefix = 'm') => Array.from({ length: count }, (_, index) => article(`${prefix}${index}`, `Orion 9 feature ${prefix}${index} explained`, { timestamp: now - DAY, publishedAt: new Date(now - DAY).toISOString() }))

describe('version-aware matching', () => {
  it('keeps dotted versions whole', () => {
    expect(tokenizeWithVersions('iOS 27.3 and 18.2.1 beat 27')).toEqual(['iOS', '27.3', 'and', '18.2.1', 'beat', '27'])
    expect(tokenizeWithVersions('27.3')).not.toContain('27')
  })

  it.each([
    ['iOS 27.3 is out', ['27.3']], ['macOS 16.4.1 and Android 17.1', ['16.4.1', '17.1']], ['v2.3 released', ['2.3']],
    ['27.3 beta 2 arrives', ['27.3']], ['iOS 27.0 is out', []], ['iOS 27 is out', []],
    ['costs $19.99', []], ['at 10.30 tonight', []], ['up 4.5% this year', []], ['a 12.5mm lens', []], ['iOS 27.3%', []],
  ])('reads versions in %j', (text, expected) => { expect([...dottedVersions(text)]).toEqual(expected) })

  it.each([
    ['iOS 27.3 beta 1 arrives', 'iOS 27 launch', 'Coverage of the iOS 27 release', true],
    ['iOS 27.3 beta 1 arrives', 'iOS 27.0 launch', 'Coverage of the iOS 27.0 release', true],
    ['Apple ships iOS 27.3 with new Siri', 'iOS 27.2', 'Release of iOS 27.2', true],
    ['iOS 27.3.1 fixes a bug', 'iOS 27.3', '', true],
    ['macOS 16.4 review', 'macOS 16', '', true],
    ['Android 17.1 brings a fix', 'Android 17 launch', '', true],
    ['Python v3.13 released', 'Python 3.12 release', '', true],
    ['iOS 27.2 hands-on', 'iOS 27.2', 'The iOS 27.2 release', false],
    ['iOS 27.3 beta 2 hands-on', 'iOS 27.3 beta', '', false],
    ['iOS 27.0 is out', 'iOS 27', '', false],
    ['Pixel 11 camera test', 'iOS 27.2', '', false],
    ['Android 17.1 beta', 'Pixel 11 launch', 'The Pixel 11 phone', false],
    ['The $19.99 case', 'iOS 27', '', false],
    ['Flight lands at 10.30', 'iOS 27', '', false],
    ['Shares up 4.5%', 'iOS 27', '', false],
    ['A 12.5mm lens', 'iOS 27', '', false],
  ])('detects a conflicting version for %j against %j', (title, collectionTitle, scope, expected) => {
    expect(hasConflictingVersion(title, collectionTitle, scope)).toBe(expected)
  })
})

describe('closing rules', () => {
  const make = () => ({ articleCount: 5, createdAt: new Date(now - 20 * DAY).toISOString(), latestPublishedAt: new Date(now - 4 * DAY).toISOString() })
  it('closes at the article cap, or when an old collection goes quiet', () => {
    expect(CLOSE_MAX_ARTICLES).toBe(40)
    expect(CLOSE_MIN_AGE).toBe(14 * DAY)
    expect(CLOSE_QUIET_AFTER).toBe(3 * DAY)
    expect(shouldClosePulseCollection({ ...make(), articleCount: 40 }, now, false)).toBe(true)
    expect(shouldClosePulseCollection({ ...make(), articleCount: 39, createdAt: new Date(now).toISOString() }, now, false)).toBe(false)
    expect(shouldClosePulseCollection(make(), now, false)).toBe(true)
    expect(shouldClosePulseCollection({ ...make(), latestPublishedAt: new Date(now - 2 * DAY).toISOString() }, now, false)).toBe(false)
    expect(shouldClosePulseCollection({ ...make(), createdAt: new Date(now - 13 * DAY).toISOString() }, now, false)).toBe(false)
  })
  it('never closes a followed collection', () => {
    expect(shouldClosePulseCollection({ ...make(), articleCount: 60 }, now, true)).toBe(false)
    expect(shouldClosePulseCollection(make(), now, true)).toBe(false)
  })
  it('ignores a collection with no dated articles', () => {
    expect(shouldClosePulseCollection({ ...make(), latestPublishedAt: '' }, now, false)).toBe(false)
  })
})

describe('closing in the service', () => {
  it('closes a collection at the article cap before choosing candidates and stops offering it', async () => {
    save(many(40))
    db.upsertEntries([article('fresh')])
    const model = vi.fn().mockResolvedValue({ groups: [] })
    const service = new PulseService(db, model, () => now)
    await service.refresh()
    expect(model.mock.calls[0][1].collections).toEqual([])
    const [collection] = service.list().collections
    expect(collection).toMatchObject({ id: 'collection-one', closed: true, articleCount: 40, active: false, quiet: true })
    expect(collection.closedAt).toBe(new Date(now).toISOString())
    expect(db.pulseCollections()[0]).toMatchObject({ closed: true })
  })

  it('closes a quiet collection older than 14 days and leaves a followed one open', async () => {
    const old = now - 4 * DAY
    for (const id of ['quiet', 'followed']) save(['1', '2', '3'].map(n => article(id + n, undefined, { timestamp: old, publishedAt: new Date(old).toISOString() })), id, id, `Scope of ${id} collection.`, new Date(now - 15 * DAY).toISOString())
    const model = vi.fn().mockResolvedValue({ groups: [] })
    const service = new PulseService(db, model, () => now)
    service.setChoice('followed', 'follow')
    db.upsertEntries([article('fresh')])
    await service.refresh()
    const byId = new Map(service.list().collections.map(item => [item.id, item]))
    expect(byId.get('quiet')).toMatchObject({ closed: true })
    expect(byId.get('followed')).toMatchObject({ followed: true, closed: false })
    expect(model.mock.calls[0][1].collections.map((item: { collectionId: string }) => item.collectionId)).toEqual(['c1'])
  })

  it('reopens a closed collection when the reader follows it', async () => {
    save(many(40))
    const service = new PulseService(db, vi.fn().mockResolvedValue({ groups: [] }), () => now)
    db.upsertEntries([article('fresh')])
    await service.refresh()
    expect(service.list().collections[0].closed).toBe(true)
    service.setChoice('collection-one', 'follow')
    expect(service.list().collections[0]).toMatchObject({ followed: true, closed: false })
  })

  it('does not offer an unfollowed archived collection to the model', async () => {
    const old = now - 31 * DAY
    save(['1', '2', '3'].map(id => article(id, undefined, { timestamp: old, publishedAt: new Date(old).toISOString() })), 'collection-one', 'Orion 9', 'The Orion 9 release and its features.', new Date(old).toISOString())
    db.upsertEntries([article('fresh')])
    const model = vi.fn().mockResolvedValue({ groups: [] })
    await new PulseService(db, model, () => now).refresh()
    expect(model.mock.calls[0][1].collections).toEqual([])
  })

  it('sends the latest article date and article count of each existing collection', async () => {
    save(['1', '2', '3'].map(id => article(id)))
    db.upsertEntries([article('fresh')])
    const model = vi.fn().mockResolvedValue({ groups: [] })
    await new PulseService(db, model, () => now).refresh()
    expect(model.mock.calls[0][1].collections[0]).toMatchObject({ articleCount: 3, latestPublishedAt: new Date(now).toISOString() })
  })

  it('defers a point-release conflict once, then scans it so it can seed a collection later', async () => {
    save(['1', '2', '3'].map(id => article(id, `iOS 27.2 feature ${id} explained`)), 'collection-one', 'iOS 27.2', 'The iOS 27.2 release and its features.')
    const conflict = article('late', 'iOS 27.3 beta 1 adds a feature')
    db.upsertEntries([conflict])
    const model = vi.fn(async (_prompt: string, input: unknown) => proposal((input as { articles: Entry[] }).articles, 'c1', 'iOS 27.2', 'x'))
    await new PulseService(db, model as unknown as PulseModel, () => now).refresh()
    // The first batch defers the article, the second scans it, and the third finds nothing left to do.
    expect(model).toHaveBeenCalledTimes(2)
    expect(db.pulseCollections()[0].articleCount).toBe(3)
    expect((await db.pulseCandidates(now - 7 * DAY, now + 60_000, false, 10)).map(entry => entry.id)).not.toContain('late')
    expect((await db.pulseCandidates(now - 7 * DAY, now + 60_000, true, 10)).map(entry => entry.id)).toContain('late')
  })
})

describe('validation of attached articles', () => {
  const existing = (overrides: Partial<PulseCollection> = {}) => {
    save(['1', '2', '3'].map(id => article(id, `iOS 27.2 feature ${id} explained`)), 'collection-one', 'iOS 27.2', 'The iOS 27.2 release and its features.')
    return [{ ...db.pulseCollections()[0], ...overrides } as unknown as PulseCollection].map(item => ({ ...summarizeCollection(item, now), ...overrides }))
  }

  it('never attaches to a closed collection and defers the article', () => {
    const collections = existing({ closed: true })
    const entry = article('new', 'iOS 27.2 feature new explained')
    const result = validatePulseBatch(proposal([entry], 'collection-one', 'iOS 27.2'), [entry], collections)
    expect(result.groups).toEqual([])
    expect([...result.deferred]).toEqual(['new'])
  })

  it('defers an article that names a different point release', () => {
    const collections = existing()
    const sameVersion = article('same', 'iOS 27.2 feature same explained')
    const other = article('other', 'iOS 27.3 beta 1 feature other explained')
    const result = validatePulseBatch(proposal([sameVersion, other], 'collection-one', 'iOS 27.2'), [sameVersion, other], collections)
    expect(result.groups).toMatchObject([{ id: 'collection-one', entryIds: ['same'] }])
    expect([...result.deferred]).toEqual(['other'])
    expect([...result.conflicts]).toEqual(['other'])
  })

  it('treats the parent major as a conflict for a dotted version', () => {
    const collections = existing({ headline: 'iOS 27', scope: 'The iOS 27 launch.' })
    const other = article('other', 'iOS 27.3 feature other explained')
    expect(validatePulseBatch(proposal([other], 'collection-one', 'iOS 27'), [other], collections).groups).toEqual([])
  })

  it('skips an article that duplicates a cached article already in the collection', () => {
    const collections = existing()
    const body = 'The company released a new build of the mobile platform with a redesigned control panel, faster app switching, and new accessibility features. '.repeat(5)
    const entry = article('copy', 'Syndicated copy of the release', { contentHtml: `<p>${body}</p>` })
    const cached = (source: PulseSource) => source.id === '1' ? { title: source.title, contentHtml: `<p>${body}</p>` } : undefined
    const kept = validatePulseBatch(proposal([entry], 'collection-one', 'iOS 27.2'), [entry], collections)
    expect(kept.groups).toHaveLength(1)
    const dropped = validatePulseBatch(proposal([entry], 'collection-one', 'iOS 27.2'), [entry], collections, cached)
    expect(dropped.groups).toEqual([])
  })

  it('shows the model published dates and asks it to reject reporting that adds nothing', async () => {
    const collections = existing()
    const model = vi.fn().mockResolvedValue({ decisions: [{ entryId: 'a1', relevant: true, duplicateOf: '', excerpt: '' }] })
    const entry = article('new', 'iOS 27.2 feature new explained')
    await reviewPulseGroups(model, [{ id: 'collection-one', headline: 'iOS 27.2', scope: 'x', entryIds: ['new'] }], [entry], collections)
    expect(model.mock.calls[0][1].groups[0].previousArticles[0]).toMatchObject({ publishedAt: expect.any(String) })
    expect(PULSE_REVIEW_PROMPT).toMatch(/different point release, beta or security incident/)
    expect(PULSE_REVIEW_PROMPT).toMatch(/only repeats reporting already in previousArticles/)
  })

  it('separates releases, betas, incidents and reviews, and bans umbrella scopes', () => {
    expect(PULSE_PROMPT).toMatch(/point release such as 27\.3/)
    expect(PULSE_PROMPT).toMatch(/beta train such as 27\.4 beta 1/)
    expect(PULSE_PROMPT).toMatch(/zero-day/)
    expect(PULSE_PROMPT).toMatch(/standalone review/)
    expect(PULSE_PROMPT).toMatch(/and subsequent developments/)
    expect(PULSE_PROMPT).toMatch(/across iOS, macOS, watchOS/)
  })
})

describe('read-aware freshness', () => {
  it('never marks a read article as new, and ranks unread active collections first', () => {
    save([article('1'), article('2', undefined, { read: true }), article('3')])
    const [collection] = db.pulseCollections()
    expect(collection.sources.filter(source => source.isNew).map(source => source.id).sort()).toEqual(['1', '3'])
    expect(collection.sources.find(source => source.id === '2')).toMatchObject({ read: true, isNew: false })
    db.visitPulseCollection('collection-one', 0)
    const service = new PulseService(db, vi.fn(), () => now)
    expect(service.list().collections[0]).toMatchObject({ newCount: 2, unreadCount: 2 })
  })

  it('ranks an active collection with unread articles ahead of a fully read one', () => {
    const make = (id: string, unreadCount: number, publications: number): PulseCollection => ({ id, headline: id, scope: 'Scope of the collection.', createdAt: '', updatedAt: '', revision: 1, seenThrough: 0,
      newCount: 0, unreadCount, publicationCount: publications, articleCount: 3, latestPublishedAt: '2026-12-01T00:00:00Z', recentArticleCount: 3, recentPublicationCount: publications,
      active: true, archived: false, quiet: false, sources: [] })
    const read = make('read', 0, 5)
    const unread = make('unread', 1, 2)
    expect([read, unread].sort(comparePulseCollections).map(item => item.id)).toEqual(['unread', 'read'])
    expect([make('a', 1, 2), make('b', 2, 3)].sort(comparePulseCollections).map(item => item.id)).toEqual(['b', 'a'])
  })
})

describe('catch-up background', () => {
  it('leaves out background articles more than 14 days older than the newest one', async () => {
    const source = (id: string, daysAgo: number, isNew: boolean): PulseSource => ({ id, sequence: 1, read: false, isNew, addedAt: '', feedId: 'f', publication: 'P', domain: 'p.test', title: id,
      url: `https://p.test/${id}`, author: '', publishedAt: new Date(now - daysAgo * DAY).toISOString(), timestamp: now - daysAgo * DAY, thumbnailUrl: '' })
    const collection = { id: 'c', headline: 'Orion', scope: 'Orion release.', sources: [source('new', 0, true), source('recent', 10, false), source('launch', 60, false)] } as unknown as PulseCollection
    const model = vi.fn().mockResolvedValue({ collections: [] })
    await generatePulseCatchUps(model, [collection], () => '')
    expect((model.mock.calls[0][1].collections[0].articles as Array<{ title: string }>).map(item => item.title)).toEqual(['new', 'recent'])
  })
})

describe('closed_at migration', () => {
  it('adds the column, closes large and quiet collections after a backup, and keeps followed and small ones', () => {
    const file = path.join(directory, 'upgrade.sqlite')
    let upgrading = new PaperDatabase(file)
    const recent = now - DAY
    const quietTime = now - 30 * DAY
    const at = (time: number) => ({ timestamp: time, publishedAt: new Date(time).toISOString() })
    const put = (id: string, count: number, time: number) => {
      const entries = Array.from({ length: count }, (_, index) => article(`${id}-${index}`, `Orion 9 feature ${id}-${index} explained`, at(time)))
      upgrading.upsertEntries(entries)
      upgrading.savePulseBatch([{ id, headline: id, scope: `Scope of ${id} collection.`, entryIds: entries.map(entry => entry.id) }], entries.map(entry => entry.id), new Date(time).toISOString())
    }
    put('large', 40, recent); put('quiet', 3, quietTime); put('followed', 3, quietTime); put('small', 3, recent); put('edge', 39, recent)
    upgrading.setStoryChoice('followed', { kind: 'follow' })
    upgrading.close()
    const raw = new DatabaseSync(file)
    raw.exec('ALTER TABLE pulse_collections DROP COLUMN closed_at; PRAGMA user_version = 41')
    raw.close()
    upgrading = new PaperDatabase(file)
    try {
      expect(PULSE_LIFECYCLE_VERSION).toBe(42)
      expect(upgrading.greaderDatabase.prepare('PRAGMA user_version').get()?.user_version).toBe(DATABASE_VERSION)
      const closed = new Map(upgrading.pulseCollections().map(item => [item.id, item.closed]))
      expect(Object.fromEntries(closed)).toEqual({ large: true, quiet: true, followed: false, small: false, edge: false })
      const backup = new DatabaseSync(`${file}.before-pulse-lifecycle-v${PULSE_LIFECYCLE_VERSION}`, { readOnly: true })
      try {
        expect(backup.prepare('PRAGMA user_version').get()?.user_version).toBe(41)
        expect(backup.prepare("SELECT 1 FROM pragma_table_info('pulse_collections') WHERE name = 'closed_at'").get()).toBeUndefined()
      } finally { backup.close() }
      upgrading.closePulseCollections(['small'], new Date(now).toISOString())
      expect(upgrading.pulseCollections().find(item => item.id === 'small')).toMatchObject({ closed: true, closedAt: new Date(now).toISOString() })
    } finally { upgrading.close() }
  })
})
