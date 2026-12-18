import fs from 'node:fs/promises'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { runCodex } from '../src/server/codex.js'
import { AI_OUTAGE_NOTICE, BriefingService, singleSourceClusters, validateSelection } from '../src/server/briefing.js'
import { PaperDatabase } from '../src/server/db.js'
import { PulseService, storedPulseCollections } from '../src/server/pulse.js'
import { PaperRepository } from '../src/server/repository.js'
import { TopicService } from '../src/server/topics.js'
import { renderBriefing } from '../src/server/email.js'
import type { EntrySource } from '../src/server/backend.js'
import type { Config } from '../src/server/config.js'
import type { BriefingSelection, Entry } from '../src/server/types.js'

vi.mock('../src/server/codex.js', () => ({ runCodex: vi.fn() }))

const HOUR = 3_600_000
const all = { kind: 'all' as const, id: 'all', title: 'All articles' }
let db: PaperDatabase
let now = Date.now()

function entry(id: string, domain: string, title: string, overrides: Partial<Entry> = {}): Entry {
  const timestamp = now - 2 * HOUR
  return { id, feedId: `feed/${domain}`, feedTitle: domain, feedUrl: `https://${domain}/rss`, title, author: '', url: `https://${domain}/${id}`,
    contentHtml: `<p>${title}. The report describes what changed and who is affected, with several details for readers.</p>`, excerpt: title,
    publishedAt: new Date(timestamp).toISOString(), timestamp, read: false, starred: false, readingMinutes: 2, thumbnailUrl: '', kind: 'article', ...overrides }
}
const config = (briefing: Partial<Config['briefing']> = {}) => ({ ai: { enabled: true, provider: 'codex', briefingsEnabled: true, fallbackToOpenAi: false },
  codex: { enabled: true, shortlistModel: 'fixture-shortlist', editorModel: 'fixture-editor', configDir: '/synthetic-profile' },
  briefing: { includeReadUntil: null, unreadOnly: false, ...briefing }, publicUrl: 'http://fixture.test', timeZone: 'UTC' }) as unknown as Config

// The local database lists entries only for registered feeds, so the coverage index reads these fixtures directly.
let stored: Entry[] = []
function source(): EntrySource {
  const repository = new PaperRepository(db)
  return { navigation: repository.navigation.bind(repository), entries: async () => stored, entriesPage: async () => ({ items: stored, continuation: '' }),
    entry: repository.entry.bind(repository), entryIds: repository.entryIds.bind(repository), briefingEntries: repository.briefingEntries.bind(repository) }
}
const put = (entries: Entry[]) => { db.upsertEntries(entries); stored = [...stored, ...entries] }
beforeEach(() => { now = Date.now(); db = new PaperDatabase(':memory:'); stored = [] })
afterEach(() => { db.close(); vi.restoreAllMocks() })

describe('briefing candidates by edition window', () => {
  it('reads everything since `after`, read or not, and unread only on request', () => {
    db.upsertEntries([entry('read', 'a.test', 'Read story', { read: true }), entry('unread', 'b.test', 'Unread story')])
    const before = new Date(now + 1000)
    expect(db.briefingEntries(all, { before, unreadOnly: false }).map(item => item.id).sort()).toEqual(['read', 'unread'])
    expect(db.briefingEntries(all, { before, unreadOnly: true }).map(item => item.id)).toEqual(['unread'])
  })

  it('honors `after` and defaults to seven days', () => {
    db.upsertEntries([entry('old', 'a.test', 'Old story'), entry('new', 'b.test', 'New story')])
    db.greaderDatabase.prepare('UPDATE entries SET first_seen_at = ?, timestamp = ? WHERE id = ?').run(now - 20 * HOUR, now - 20 * HOUR, 'old')
    const before = new Date(now + 1000)
    expect(db.briefingEntries(all, { before }).map(item => item.id).sort()).toEqual(['new', 'old'])
    expect(db.briefingEntries(all, { before, after: new Date(now - 10 * HOUR) }).map(item => item.id)).toEqual(['new'])
    db.greaderDatabase.prepare('UPDATE entries SET first_seen_at = ?, timestamp = ? WHERE id = ?').run(now - 8 * 24 * HOUR, now - 8 * 24 * HOUR, 'old')
    expect(db.briefingEntries(all, { before }).map(item => item.id)).toEqual(['new'])
  })

  it('still leaves out articles from delivered editions', () => {
    db.upsertEntries([entry('seen', 'a.test', 'Delivered story', { read: true }), entry('fresh', 'b.test', 'Fresh story')])
    db.createBriefing({ id: 'edition', kind: 'morning', windowStart: new Date(now - 5 * HOUR).toISOString(), cutoff: new Date(now - HOUR).toISOString(), subject: 'x', html: '', text: '',
      status: 'delivered', tokenHash: '', selection: { news: [], worthNoticing: [], social: [] }, createdAt: new Date(now).toISOString(), deliveredAt: new Date(now).toISOString(), acknowledgedAt: null }, [{ id: 'seen', section: 'news' }])
    expect(db.briefingEntries(all, { before: new Date(now + 1000), unreadOnly: false }).map(item => item.id)).toEqual(['fresh'])
  })
})

describe('news clusters without the two-source cliff', () => {
  const pair = () => [entry('a1', 'one.test', 'Orion capsule lands after the long mission', { read: true }), entry('a2', 'two.test', 'Orion capsule lands after long mission ends')]
  const topics = (collections?: () => ReturnType<typeof storedPulseCollections>['collections']) => new TopicService(db, source(), collections)

  it('keeps a two-publisher story when only one of its articles is eligible', async () => {
    const [read, unread] = pair()
    put([read, unread])
    const [cluster] = await topics().clustersForEntries([unread])
    expect(cluster).toMatchObject({ kind: 'event', publicationCount: 2 })
    expect(cluster.sources.map(source => source.id)).toEqual(['a2'])
    expect(cluster.backgroundSources).toBeUndefined()
  })

  it('offers the read sibling as background in unread-only mode', async () => {
    const [read, unread] = pair()
    put([read, unread])
    const [cluster] = await topics().clustersForEntries([unread], undefined, { unreadOnly: true })
    expect(cluster.backgroundSources?.map(source => source.id)).toEqual(['a1'])
  })

  it('drops a single-publisher story and a story with no eligible article', async () => {
    const lone = entry('lone', 'one.test', 'A different standalone report about tidal power')
    const [read, unread] = pair()
    put([lone, read, unread])
    expect(await topics().clustersForEntries([lone])).toEqual([])
    expect(await topics().clustersForEntries([lone])).toEqual([])
    expect((await topics().clustersForEntries([lone, unread])).map(cluster => cluster.sources.map(source => source.id))).toEqual([['a2']])
  })

  it('leaves excluded feeds out of clusters and background', async () => {
    const [read, unread] = pair()
    put([read, unread])
    expect(await topics().clustersForEntries([unread], undefined, { excludedFeeds: new Set(['feed/one.test']) })).toEqual([])
    const [cluster] = await topics().clustersForEntries([unread], undefined, { excludedFeeds: new Set(['feed/elsewhere']), unreadOnly: true })
    expect(cluster.backgroundSources?.map(source => source.id)).toEqual(['a1'])
  })

  it('skips a closed Pulse collection but lets its recent articles form a fresh cluster', async () => {
    const words = { 1: 'alpha', 2: 'bravo', 3: 'charlie' }
    const members = ['1', '2', '3'].map(n => entry(`orion${n}`, `${n === '2' ? 'two' : 'one'}.test`, `Orion capsule lands after the long mission, ${words[Number(n) as 1 | 2 | 3]} report`))
    put(members)
    db.savePulseBatch([{ id: 'orion', headline: 'Orion capsule', scope: 'The Orion capsule landing.', entryIds: members.map(item => item.id) }], members.map(item => item.id), new Date(now).toISOString())
    const service = new PulseService(db, vi.fn(), false, () => now)
    const collections = () => service.list().collections
    expect((await topics(collections).clustersForEntries(members)).map(cluster => cluster.collectionId)).toContain('orion')
    db.closePulseCollections(['orion'], new Date(now).toISOString())
    const clusters = await topics(collections).clustersForEntries(members)
    expect(clusters.map(cluster => cluster.collectionId)).not.toContain('orion')
    expect(clusters.length).toBeGreaterThan(0)
    expect(clusters.every(cluster => cluster.kind === 'event')).toBe(true)
  })

  it('names a continuing collection after an eligible article when feeds are excluded', async () => {
    const words = { 1: 'alpha', 2: 'bravo', 3: 'charlie' }
    const members = ['1', '2', '3'].map(n => entry(`orion${n}`, `${n === '2' ? 'two' : 'one'}.test`, `Orion capsule lands after the long mission, ${words[Number(n) as 1 | 2 | 3]} report`, { feedId: n === '3' ? 'feed/private' : `feed/${n === '2' ? 'two' : 'one'}.test` }))
    put(members)
    db.savePulseBatch([{ id: 'orion', headline: 'Private headline', scope: 'Private scope.', entryIds: members.map(item => item.id) }], members.map(item => item.id), new Date(now).toISOString())
    const service = new PulseService(db, vi.fn(), false, () => now)
    const [cluster] = await topics(() => service.list().collections).clustersForEntries(members.slice(0, 2), undefined, { excludedFeeds: new Set(['feed/private']) })
    expect(cluster).toMatchObject({ collectionId: 'orion', summary: '' })
    expect(cluster.headline).not.toContain('Private')
    expect(cluster.backgroundSources?.map(source => source.id)).toEqual([])
  })
})

describe('title tokens keep point releases apart', () => {
  it('does not cluster iOS 27.2 and iOS 27.3 coverage', async () => {
    const make = (id: string, domain: string, title: string) => entry(id, domain, title)
    put([make('a', 'one.test', 'Apple releases iOS 27.3 update with new battery features'), make('b', 'two.test', 'Apple releases iOS 27.2 update with new battery features'),
      make('c', 'three.test', 'Apple releases iOS 27.3 update with new battery features today')])
    const clusters = await new TopicService(db, source()).clustersForEntries(stored)
    const grouped = clusters.map(cluster => cluster.sources.map(source => source.id).sort())
    expect(grouped.some(ids => ids.includes('b') && ids.length > 1)).toBe(false)
  })
})

describe('single-source news', () => {
  const news = [entry('s1', 'one.test', 'Exclusive: studio plans a layoff'), entry('s2', 'two.test', 'Studio denies layoff plan'), entry('s3', 'three.test', 'Another exclusive report'), entry('s4', 'four.test', 'Third exclusive report')]
  const taken = { id: 'cluster', kind: 'event' as const, entryIds: ['s2'], domains: ['two.test'], leadTitle: 'Studio' }

  it('turns shortlisted articles into at most two single-source clusters outside existing clusters', () => {
    const clusters = singleSourceClusters(['s1', 's2', 's1', 's3', 's4', 'unknown'], news, [taken])
    expect(clusters.map(cluster => cluster.entryIds)).toEqual([['s1'], ['s3']])
    expect(clusters.every(cluster => cluster.singleSource && cluster.kind === 'event' && cluster.domains.length === 1)).toBe(true)
  })

  const item = (clusterId: string, role: 'lead' | 'brief', entryId: string) => ({ clusterId, headline: `Story ${entryId}`, summary: role === 'lead' ? 'Prose summary.' : '', bullets: role === 'lead' ? [] : ['First line.', 'Second line.'], entryIds: [entryId], role, imageEntryId: '', backgroundEntryIds: [] })
  const entries = new Map(news.map(item => [item.id, item]))
  const raw = (items: unknown[]) => ({ intro: '', news: items, worthNoticing: [], social: [] }) as unknown as BriefingSelection
  const singles = ['s1', 's3', 's4'].map(id => ({ id: `single-${id}`, kind: 'event' as const, singleSource: true, entryIds: [id], domains: ['x.test'], leadTitle: id }))

  it('caps single-source stories at two and keeps them from leading beside multi-source news', () => {
    const result = validateSelection(raw([item('cluster', 'lead', 's2'), item('single-s1', 'lead', 's1'), item('single-s3', 'brief', 's3'), item('single-s4', 'brief', 's4')]), entries, [taken, ...singles], 'morning')
    expect(result.news.map(story => story.entryIds[0])).toEqual(['s2', 's1', 's3'])
    expect(result.news.map(story => story.role)).toEqual(['lead', 'brief', 'brief'])
  })

  it('lets a single-source story lead when no multi-source story exists', () => {
    const result = validateSelection(raw([item('single-s1', 'lead', 's1')]), entries, singles, 'morning')
    expect(result.news[0].role).toBe('lead')
  })
})

describe('email outage notice', () => {
  const selection: BriefingSelection = { aiNotice: AI_OUTAGE_NOTICE, news: [{ headline: 'Studio plans a layoff', summary: '', entryIds: ['s1'], role: 'brief' }], worthNoticing: [], social: [] }
  const entries = new Map([['s1', entry('s1', 'one.test', 'Exclusive: studio plans a layoff')]])

  it('renders the notice in HTML and text, with source links but no empty paragraph', () => {
    const email = renderBriefing({ kind: 'morning', cutoff: new Date(now), selection, entries, confirmUrl: 'https://paper.example/confirm' })
    expect(email.html).toContain(AI_OUTAGE_NOTICE)
    expect(email.html).toContain('https://one.test/s1')
    expect(email.html).not.toMatch(/<p style="font-size:1[68]px;line-height:1.58[^>]*><\/p>/)
    expect(email.text.split('\n')).toContain(AI_OUTAGE_NOTICE)
    expect(email.text).toContain('Exclusive: studio plans a layoff | https://one.test/s1')
  })

  it('omits the notice from a normal edition and keeps it through validation', () => {
    const normal = renderBriefing({ kind: 'morning', cutoff: new Date(now), selection: { ...selection, aiNotice: undefined }, entries, confirmUrl: 'https://paper.example/confirm' })
    expect(normal.html).not.toContain('AI summaries were unavailable')
    expect(validateSelection(selection, entries, [], 'morning', { headlineOnly: true }).aiNotice).toBe(AI_OUTAGE_NOTICE)
    expect(validateSelection(selection, entries, [], 'morning').news).toEqual([])
  })
})

describe('edition generation', () => {
  beforeEach(() => {
    vi.mocked(runCodex).mockReset()
    vi.spyOn(fs, 'readFile').mockResolvedValue('Synthetic editorial profile.')
    vi.spyOn(console, 'info').mockImplementation(() => {})
    vi.spyOn(console, 'warn').mockImplementation(() => {})
    put([
      entry('r1', 'one.test', 'Orion capsule lands after the long mission', { read: true }), entry('u1', 'two.test', 'Orion capsule lands after long mission ends'),
      entry('solo', 'three.test', 'Exclusive: the studio plans a layoff next month'), entry('r2', 'four.test', 'Harbour tunnel reopens after repairs', { read: true }),
    ])
  })
  const service = (unreadOnly = false) => {
    return new BriefingService(config({ unreadOnly }), db, source(), undefined, new TopicService(db, source()))
  }
  function respond(options: { singleSource?: boolean; verified?: boolean } = {}) {
    vi.mocked(runCodex).mockImplementation(async (_config, model, instruction, input) => {
      const data = input as { newsClusters?: Array<{ id: string; singleSource?: boolean; articles?: Array<{ id: string }> }>; sources?: Array<{ id: string }> }
      if (model === 'fixture-shortlist') {
        return { writerIds: [], newsClusterIds: (data.newsClusters || []).map(cluster => cluster.id), newsGroups: [], singleSourceNewsIds: options.singleSource === false ? [] : ['solo'], socialIds: [] }
      }
      if (instruction.startsWith('Verify this newsletter story')) return { decisions: (data.sources || []).map(source => ({ id: source.id, relevant: true })), supported: options.verified !== false, reason: 'Fixture.' }
      return { intro: '', worthNoticing: [], social: [], news: (data.newsClusters || []).map((cluster, index) => ({ clusterId: cluster.id, entryIds: (cluster.articles || []).map(article => article.id),
        backgroundEntryIds: [], role: index === 0 && !cluster.singleSource ? 'lead' : 'brief', headline: `Headline ${index + 1}`, summary: index === 0 && !cluster.singleSource ? 'Lead prose.' : '',
        bullets: index === 0 && !cluster.singleSource ? [] : ['First line.', 'Second line.'], imageEntryId: '' })) }
    })
  }
  const calls = (stage: 'shortlist' | 'editor') => vi.mocked(runCodex).mock.calls.filter(call => call[1] === `fixture-${stage}`)

  it('includes read articles by default, flags them for the models and adds single-source news', async () => {
    respond()
    const record = await service().generate('morning', true)
    const shortlist = calls('shortlist')[0]
    const input = shortlist[3] as { newsArticles: Array<{ id: string; read: boolean }>; newsClusters: Array<{ unreadCount: number; articles: Array<{ read: boolean }> }> }
    expect(input.newsArticles.map(article => article.id).sort()).toEqual(['r1', 'r2', 'solo', 'u1'])
    expect(input.newsArticles.find(article => article.id === 'r1')?.read).toBe(true)
    expect(input.newsClusters[0]).toMatchObject({ unreadCount: 1 })
    expect(shortlist[2]).toMatch(/singleSourceNewsIds/)
    expect(shortlist[2]).toMatch(/read flag/)
    const edit = calls('editor').find(call => !(call[2] as string).startsWith('Verify'))!
    expect((edit[3] as { newsClusters: Array<{ singleSource?: boolean; unreadCount: number }> }).newsClusters.some(cluster => cluster.singleSource)).toBe(true)
    expect(edit[2]).toMatch(/singleSource/)
    expect(edit[2]).toMatch(/role brief/)
    expect(edit[2]).toMatch(/unreadCount/)
    const single = record.selection.news.find(story => story.entryIds.join() === 'solo')
    expect(single).toMatchObject({ role: 'brief' })
    expect(record.selection.news.some(story => story.entryIds.includes('u1'))).toBe(true)
    expect(record.selection.aiNotice).toBeUndefined()
    // One verification per story.
    const verifications = vi.mocked(runCodex).mock.calls.filter(call => (call[2] as string).startsWith('Verify this newsletter story'))
    expect(verifications).toHaveLength(record.selection.news.length)
  })

  it('limits the pool to unread articles when the setting is on', async () => {
    respond({ singleSource: false })
    await service(true).generate('morning', true)
    const input = calls('shortlist')[0][3] as { newsArticles: Array<{ id: string }> }
    expect(input.newsArticles.map(article => article.id).sort()).toEqual(['solo', 'u1'])
  })

  it('runs one repair when verification rejects a story, then drops it if the repair fails', async () => {
    respond({ singleSource: false, verified: false })
    const record = await service().generate('morning', true)
    expect(record.selection.news).toEqual([])
    const prompts = vi.mocked(runCodex).mock.calls.map(call => String(call[2]).slice(0, 20))
    expect(prompts.filter(prompt => prompt.startsWith('Verify this')).length).toBeGreaterThanOrEqual(1)
    expect(prompts.filter(prompt => prompt.startsWith('Rewrite this')).length).toBeLessThanOrEqual(prompts.filter(prompt => prompt.startsWith('Verify this')).length)
  })

  it('shows headlines and links with a notice, and never calls verification, when the provider is down', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    vi.mocked(runCodex).mockRejectedValue(new Error('Synthetic provider outage'))
    const record = await service().generate('morning', true)
    expect(record.selection.aiNotice).toBe(AI_OUTAGE_NOTICE)
    expect(record.selection.news.length).toBeGreaterThan(0)
    expect(record.selection.news.every(story => story.summary === '' && !story.bullets?.length && story.entryIds.length > 0)).toBe(true)
    expect(record.html).toContain(AI_OUTAGE_NOTICE)
    expect(record.text).toContain(AI_OUTAGE_NOTICE)
    expect(vi.mocked(runCodex).mock.calls.every(call => !String(call[2]).startsWith('Verify'))).toBe(true)
  })
})
