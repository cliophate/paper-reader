import { spawn, type ChildProcess } from 'node:child_process'
import { once } from 'node:events'
import { createServer, type Server } from 'node:http'
import type { AddressInfo } from 'node:net'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { setTimeout as delay } from 'node:timers/promises'
import { afterAll, beforeAll, expect, it } from 'vitest'
import { DATABASE_VERSION } from '../src/server/auth-schema'
import { PaperDatabase } from '../src/server/db'
import { ingestFeed } from '../src/server/feed-ingestion'
import { openCoordinatedStorage } from '../src/server/storage-bootstrap'
import { retainedDeletions } from '../src/server/native-sync'

const media = 'https://example.test/episode.mp3'
const fixtureTime = Date.now() - 10_000
let directory: string, databasePath: string, child: ChildProcess, base: string, authorization: string
let entryId: string, feedIds: string[]
let entryChanges: Array<{ id: string; linkNumber: number }>
let receiver: Server, pushOrigin: string
const wakes: Array<{ path: string; body: unknown }> = []

function request(route: string, options: { method?: string; body?: unknown; headers?: Record<string, string> } = {}) {
  const { method, body, headers } = options
  return fetch(base + route, {
    method,
    headers: { Authorization: authorization, ...(body === undefined ? {} : { 'Content-Type': 'application/json' }), ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  })
}

async function json(response: Promise<Response>, status = 200) {
  const result = await response
  expect(result.status).toBe(status)
  return result.json()
}

beforeAll(async () => {
  directory = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-mobile-sync-'))
  databasePath = path.join(directory, 'paper.sqlite')
  const db = new PaperDatabase(databasePath)
  try {
    const backend = db.bindStandalone()
    feedIds = [1, 2, 3, 4].map(number => db.saveLocalSubscription(backend.id, { url: `https://example.test/rss/${number}`, title: `Fixture ${number}` }))
    const fetchedAt = new Date(fixtureTime).toISOString()
    ingestFeed(db, {
      backendId: backend.id, subscriptionId: feedIds[0], endpointGeneration: 'fixture',
      requestUrl: 'https://example.test/rss/1', responseUrl: 'https://example.test/rss/1', fetchedAt,
      xml: `<rss version="2.0"><channel><title>Fixture</title>${['One', 'Two', 'Three'].map(title =>
        `<item><guid>${title}</guid><title>${title}</title><link>https://example.test/${title}</link>
        <description>&lt;p&gt;An article with a body.&lt;/p&gt;</description>
        <enclosure url="${media}" type="audio/mpeg" length="1000"/></item>`).join('')}</channel></rss>`,
    })
    db.greaderDatabase.prepare('UPDATE entry_state SET greader_modified_ms = ?').run(fixtureTime)
    entryChanges = db.greaderDatabase.prepare('SELECT entry_id AS id, arrival_sequence AS linkNumber FROM entry_state ORDER BY arrival_sequence')
      .all() as typeof entryChanges
    entryId = entryChanges[0].id
    db.createBriefing({ id: 'edition', kind: 'morning', windowStart: fetchedAt, cutoff: fetchedAt, subject: 'Fixture edition',
      html: '<p>Fixture edition</p>', text: 'Fixture edition', status: 'generated', tokenHash: '',
      selection: { news: [], worthNoticing: [], social: [] }, createdAt: fetchedAt, deliveredAt: null, acknowledgedAt: null }, [{ id: entryId, section: 'news' }])
    await db.auth.setup(db.auth.setupCode(), 'owner', 'synthetic mobile sync password')
    const session = db.auth.newSession('', 'Mobile fixture')
    const { password } = await db.auth.createApp('Mobile test', session, { scope: 'paper-app' })
    authorization = 'Bearer ' + password
  } finally { db.close() }

  receiver = createServer(async (req, res) => {
    let body = ''
    for await (const chunk of req) body += chunk
    wakes.push({ path: req.url!, body: JSON.parse(body) })
    res.writeHead(req.url?.startsWith('/reject') ? 503 : 204).end()
  })
  receiver.listen(0, '127.0.0.1')
  await once(receiver, 'listening')
  pushOrigin = `http://127.0.0.1:${(receiver.address() as AddressInfo).port}`
  child = spawn(process.execPath, ['--import', 'tsx', 'src/server/index.ts'], { env: {
    PATH: process.env.PATH, HOME: directory, STATE_DIR: directory, PAPER_BACKEND: 'standalone', PORT: '0',
    HOST: '127.0.0.1', PUBLIC_URL: 'http://localhost', PAPER_SYNC_ENABLED: 'false', PAPER_AI_PROVIDER: 'none',
    PAPER_TRUSTED_SAVE_ORIGINS: pushOrigin,
  }, stdio: ['ignore', 'pipe', 'pipe'] })
  let output = ''
  child.stdout!.on('data', chunk => { output += String(chunk) })
  child.stderr!.on('data', chunk => { output += String(chunk) })
  for (let attempt = 0; attempt < 200; attempt++) {
    const match = /Paper is listening on port (\d+)/.exec(output)
    if (match) { base = `http://127.0.0.1:${match[1]}`; return }
    if (child.exitCode !== null) break
    await delay(25)
  }
  throw new Error('Synthetic Paper process did not start.\n' + output)
}, 15000)

afterAll(async () => {
  if (child?.exitCode === null) {
    child.kill('SIGTERM')
    await once(child, 'exit')
  }
  if (receiver) await new Promise<void>(resolve => receiver.close(() => resolve()))
  if (directory) fs.rmSync(directory, { recursive: true, force: true })
})

it('discovers capabilities and serves the spec only after authentication', async () => {
  expect((await fetch(base + '/api/openapi.json')).status).toBe(401)
  const spec = await json(request('/api/openapi.json'))
  expect(spec.openapi).toBe('3.1.0')
  expect(spec.info.version).toBe('1.6')
  for (const route of ['/api/fulltext', '/api/save/library', '/api/save/{destination}']) {
    expect(spec.paths[route].post.requestBody.content['application/json'].schema).toBeDefined()
    expect(spec.paths[route].post.responses['200'].content['application/json'].schema).toBeDefined()
  }
  expect(spec.paths['/api/sync/changes'].get.operationId).toBe('getChanges')
  expect(spec.paths['/api/briefings/generate'].post.responses).toHaveProperty('202')
  expect(spec.paths['/api/briefings/generate/status'].get.responses).toHaveProperty('200')
  expect(spec.paths['/api/briefings/read'].post.operationId).toBe('markAllBriefingsRead')
  expect(await json(request('/api/briefings/generate/status'))).toEqual({ status: 'idle' })
  expect((await request('/api/briefings/generate', { method: 'POST' })).status).toBe(503)
  expect(await json(request('/api/status'))).toMatchObject({
    apiVersion: 1, serverVersion: JSON.parse(fs.readFileSync('package.json', 'utf8')).version,
    unreadBriefings: 1,
    auth: { enabled: true, bearerTokens: true, pkceDeviceFlow: true },
    features: { pulse: false, briefings: false, discussions: false, retention: true, diagnostics: true, feedChecks: true, articleLabels: true, readerApi: false },
  })
})

it('limits full and slim article pages and keeps the continuation', async () => {
  const full = await json(request('/api/entries?limit=1'))
  expect(full.items).toHaveLength(1)
  expect(full.items[0].contentHtml).toContain('An article with a body.')
  for (const includeContent of ['0', 'false']) {
    const slim = await json(request(`/api/entries?limit=0&includeContent=${includeContent}`))
    expect(slim).toEqual({ ...full, items: [{ ...full.items[0], contentHtml: '' }] })
    expect(slim.items[0]).toMatchObject({ excerpt: expect.any(String), thumbnailUrl: expect.any(String), readingMinutes: expect.any(Number),
      stateRevision: expect.any(Number), modifiedAtMs: fixtureTime, linkNumber: expect.any(Number), enclosures: [{ url: media }] })
  }
  const next = await json(request(`/api/entries?limit=250&includeContent=0&continuation=${encodeURIComponent(full.continuation)}`))
  expect(next.items).toHaveLength(2)
  expect(next.items.every((item: { contentHtml: string }) => item.contentHtml === '')).toBe(true)
})

it('pages entries with the same millisecond timestamp without gaps', async () => {
  const seen = []
  let since = fixtureTime
  let afterLinkNumber = 0
  for (let page = 0; page < 4; page++) {
    const changes = await json(request(`/api/sync/changes?since=${since}&afterLinkNumber=${afterLinkNumber}&limit=1`))
    expect(changes.hasMore).toBe(page < 3)
    if (changes.hasMore) {
      expect(changes.cursor).toBe(fixtureTime)
      expect(changes.cursorLinkNumber).toBe(changes.entries[0].linkNumber)
    } else {
      expect(changes.entries).toEqual([])
      expect(changes.cursor).toBe(changes.serverTimeMs)
      expect(changes.cursorLinkNumber).toBe(0)
    }
    seen.push(...changes.entries)
    since = changes.cursor
    afterLinkNumber = changes.cursorLinkNumber
  }
  expect(seen).toEqual(entryChanges.map(item => ({ ...item, labelIds: [], feedId: feedIds[0], read: false, starred: false, stateRevision: 0, modifiedAtMs: fixtureTime })))
  expect((await request('/api/sync/changes?since=-1')).status).toBe(400)
  expect((await request('/api/sync/changes?since=1.5')).status).toBe(400)
})

it('registers private device endpoints and records a bounded state wake and a failed send', async () => {
  const route = '/api/push/devices'
  const input = { name: 'Phone', kind: 'unifiedpush', endpoint: pushOrigin + '/push?token=synthetic-secret', events: ['state'] }
  const register = (body: unknown) => request(route, { method: 'POST', body })
  for (const endpoint of ['https://127.0.0.1/private', 'http://example.test/cleartext', pushOrigin.replace('://', '://user:pass@')]) {
    expect((await register({ ...input, endpoint })).status).toBe(400)
  }
  expect((await register({ ...input, events: ['unsupported'] })).status).toBe(400)
  const { device } = await json(register(input))
  const updated = (await json(register({ ...input, name: 'Renamed phone' }))).device
  expect(updated).toEqual({ ...device, name: 'Renamed phone' })
  expect(updated).toEqual({ id: expect.any(String), createdAt: expect.any(Number), name: 'Renamed phone',
    kind: 'unifiedpush', events: ['state'], lastError: '', lastSentAt: null })
  const { device: rejected } = await json(register({ ...input, name: 'Webhook', kind: 'webhook', endpoint: pushOrigin + '/reject' }))
  const { device: quiet } = await json(register({ ...input, name: 'Arrivals only', endpoint: pushOrigin + '/quiet', events: ['new_entries'] }))
  await json(request('/api/entries/state', { method: 'POST', body: { operation: 'read', ids: [entryChanges[2].id] } }))
  await expect.poll(async () => (await json(request(route))).devices, { timeout: 4000 }).toEqual(expect.arrayContaining([
    { ...updated, lastSentAt: expect.any(Number) },
    { ...rejected, lastError: 'Endpoint returned HTTP 503.' },
    quiet,
  ]))
  expect(wakes).toHaveLength(2)
  for (const wake of wakes) expect(wake.body).toEqual({ event: 'state', cursor: expect.any(Number) })
  for (const { id } of [updated, rejected, quiet]) await json(request(`${route}/${id}`, { method: 'DELETE' }))
  expect(await json(request(route))).toEqual({ devices: [] })
  expect((await request(`${route}/${updated.id}`, { method: 'DELETE' })).status).toBe(404)
}, 8000)

it('replays batches in order and includes reading, playback, state and briefing changes', async () => {
  const cursor = (await json(request('/api/sync/changes'))).cursor
  const post = (route: string, body: unknown) => request(route, { method: 'POST', body })
  const single = await json(post('/api/entries/offline-state', { id: entryId }))
  const batch = await json(post('/api/entries/offline-state', { ids: [entryId, 'missing', '__proto__'] }))
  expect(batch.states[entryId]).toEqual(single.state)
  expect(batch.states.missing).toBeNull()
  expect(Object.hasOwn(batch.states, '__proto__')).toBe(true)
  expect((await post('/api/entries/offline-state', { ids: Array(501).fill(entryId) })).status).toBe(400)

  const item = { id: entryId, position: 0.3, updatedAt: new Date(fixtureTime).toISOString(), base: null }
  expect((await post('/api/reading/batch', { items: [item, { ...item, position: 2 }] })).status).toBe(400)
  const { results: [saved, conflict, missing] } = await json(post('/api/reading/batch', {
    items: [item, { ...item, position: 0.8 }, { ...item, id: 'missing' }],
  }))
  expect(saved).toMatchObject({ id: entryId, status: 'saved', position: 0.3, updatedAt: expect.any(String) })
  expect(conflict).toEqual({ ...saved, status: 'conflict' })
  expect(missing).toEqual({ id: 'missing', status: 'missing', position: null, updatedAt: null })
  expect((await post('/api/reading/batch', { items: Array(201).fill(item) })).status).toBe(400)

  const playback = { entryId, url: media, position: 20, duration: 90, updatedAt: fixtureTime }
  const playbackResult = await json(post('/api/playback/batch', {
    items: [playback, { ...playback, position: 3, updatedAt: fixtureTime - 1 }, { ...playback, entryId: 'missing' }],
  }))
  expect(playbackResult.results).toEqual([
    { entryId, url: media, status: 'ok', position: 20, updatedAt: fixtureTime },
    { entryId, url: media, status: 'ok', position: 20, updatedAt: fixtureTime },
    { entryId: 'missing', url: media, status: 'missing', position: null, updatedAt: null },
  ])
  expect((await post('/api/playback/batch', { items: Array(201).fill(playback) })).status).toBe(400)
  await json(post('/api/entries/state', { ids: [entryId], operation: 'star', expectedRevisions: { [entryId]: single.state.stateRevision } }))
  await json(post('/api/briefings/edition/feedback', { feedback: 'useful' }))
  expect(await json(post('/api/briefings/read', {}))).toEqual({ count: 1, acknowledgedAt: expect.any(String) })
  expect(await json(post('/api/briefings/read', {}))).toMatchObject({ count: 0 })
  const changes = await json(request(`/api/sync/changes?since=${cursor}`))
  expect(changes.readingProgress).toContainEqual({ entryId, position: 0.3, updatedAt: saved.updatedAt })
  expect(changes.playback).toContainEqual(playback)
  expect(changes.entries).toContainEqual(expect.objectContaining({ id: entryId, starred: true, stateRevision: 1 }))
  expect(changes.briefings).toContainEqual(expect.objectContaining({ id: 'edition', feedback: 'useful' }))
})

it('reports edited notes and cascaded annotation deletions', async () => {
  const since = (await json(request('/api/sync/changes'))).cursor
  const { id: highlight } = await json(request('/api/annotations', { method: 'POST', body: { entryId, anchor: {
    body: 'feed', quote: { exact: 'An article', prefix: '', suffix: ' with a body.' }, position: { start: 0, end: 10 },
  } } }), 201)
  const { id: note } = await json(request('/api/annotations', { method: 'POST', body: { entryId, parentId: highlight, note: 'First note' } }), 201)
  await json(request(`/api/annotations/${note}`, { method: 'PATCH', body: { revision: 1, note: 'Edited note' } }))
  const before = (await json(request(`/api/sync/changes?since=${since}`))).annotations
  expect(before.updated).toEqual(expect.arrayContaining([
    expect.objectContaining({ id: highlight, revision: 3 }), expect.objectContaining({ id: note, revision: 2, note: 'Edited note' }),
  ]))
  expect((await request(`/api/annotations/${highlight}?revision=2`, { method: 'DELETE' })).status).toBe(409)
  await json(request(`/api/annotations/${highlight}?revision=3`, { method: 'DELETE' }))
  const after = (await json(request(`/api/sync/changes?since=${since}`))).annotations
  expect(after.updated).toEqual([])
  expect(after.deleted).toEqual([highlight, note].map(id => ({ id, entryId, deletedAtMs: expect.any(Number) })))
})

it('returns the original annotation ID for retries and rejects changes to the create payload', async () => {
  const entryId = entryChanges[1].id
  const body = { entryId, clientId: crypto.randomUUID(), note: 'First draft' }
  const create = (input: unknown) => request('/api/annotations', { method: 'POST', body: input })
  const { id } = await json(create(body), 201)
  expect(await json(create({ note: ' First draft ', clientId: body.clientId.toUpperCase(), entryId }))).toEqual({ id })
  expect((await json(create({ ...body, note: 'Different draft' }), 409)).error).toMatch(/clientId.*different/)
  expect((await json(create({ ...body, entryId: entryChanges[2].id }), 409)).error).toMatch(/clientId.*different/)
  expect((await json(create({ ...body, clientId: 'invalid' }), 400)).error).toMatch(/clientId/)
  const list = () => json(request('/api/annotations?' + new URLSearchParams({ entryId })))
  expect((await list()).items).toMatchObject([{ id, note: 'First draft', revision: 1 }])

  await json(request(`/api/annotations/${id}`, { method: 'PATCH', body: { revision: 1, note: 'Edited draft' } }))
  expect(await json(create(body))).toEqual({ id })
  expect((await list()).items).toMatchObject([{ id, note: 'Edited draft', revision: 2 }])
  await json(request(`/api/annotations/${id}?revision=2`, { method: 'DELETE' }))
  expect(await json(create(body))).toEqual({ id })
  expect((await list()).items).toEqual([])
})

it('creates one highlight for parallel keyed requests and separate highlights without a key', async () => {
  const entryId = entryChanges[2].id
  const body = { entryId, anchor: {
    body: 'feed', quote: { exact: 'An article', prefix: '', suffix: ' with a body.' }, position: { start: 0, end: 10 },
  } }
  const clientId = crypto.randomUUID()
  const create = (input: unknown) => request('/api/annotations', { method: 'POST', body: input })
  const replies = await Promise.all(Array.from({ length: 8 }, () => create({ ...body, clientId })))
  expect(replies.map(response => response.status).sort()).toEqual([200, 200, 200, 200, 200, 200, 200, 201])
  const [receipt, ...retries] = await Promise.all(replies.map(response => response.json()))
  expect(retries).toEqual(Array(7).fill(receipt))
  const list = () => json(request('/api/annotations?' + new URLSearchParams({ entryId })))
  expect((await list()).items).toMatchObject([{ id: receipt.id, revision: 1 }])
  const first = await json(create(body), 201)
  const second = await json(create(body), 201)
  expect(new Set([receipt.id, first.id, second.id]).size).toBe(3)
  expect((await list()).items.map((item: { id: number }) => item.id)).toEqual([second.id, first.id, receipt.id])
  await Promise.all([receipt, first, second].map(({ id }) => json(request(`/api/annotations/${id}?revision=1`, { method: 'DELETE' }))))
})

it('streams committed annotation, progress, preference and briefing changes without their content', async () => {
  const controller = new AbortController()
  const stream = await fetch(base + '/api/events', { headers: { Authorization: authorization },
    signal: AbortSignal.any([controller.signal, AbortSignal.timeout(6000)]) })
  expect(stream.status).toBe(200)
  const reader = stream.body!.getReader()
  const decoder = new TextDecoder()
  let buffer = ''
  async function nextEvent() {
    while (true) {
      const end = buffer.indexOf('\n\n')
      if (end < 0) {
        const { value, done } = await reader.read()
        if (done) throw new Error('Paper closed the event stream.')
        buffer += decoder.decode(value, { stream: true })
        continue
      }
      const chunk = buffer.slice(0, end)
      buffer = buffer.slice(end + 2)
      const match = /^event: (.+)\ndata: (.+)$/.exec(chunk)
      if (match) return [match[1], JSON.parse(match[2])]
    }
  }
  try {
    const id = entryChanges[1].id
    const post = (route: string, body: unknown) => json(request(route, { method: 'POST', body }))
    const { id: note } = await json(request('/api/annotations', { method: 'POST', body: { entryId: id, note: 'Private note' } }), 201)
    await json(request(`/api/annotations/${note}`, { method: 'PATCH', body: { revision: 1, note: 'Private edit' } }))
    await json(request(`/api/annotations/${note}?revision=2`, { method: 'DELETE' }))
    for (const action of ['create', 'edit', 'delete']) expect(await nextEvent()).toEqual(['annotations', { entryId: id, action }])

    await post('/api/reading', { id, position: 0.1 })
    const offline = await post('/api/reading/offline', { id, kind: 'progress', position: 0.2, base: null })
    const replay = await post('/api/reading/batch', { items: [
      { id, position: 0.5, base: offline.current.lastReadAt, updatedAt: new Date().toISOString() },
      { id: 'missing', position: 0.6, base: null, updatedAt: new Date().toISOString() },
    ] })
    expect(offline.outcome).toBe('superseded')
    expect(replay.results.map((item: { status: string }) => item.status)).toEqual(['saved', 'missing'])
    await post('/api/reading/offline', { id, kind: 'progress', position: 0.7, base: replay.results[0].updatedAt })
    for (let count = 0; count < 3; count++) expect(await nextEvent()).toEqual(['reading', { entryIds: [id] }])

    await post('/api/playback', { id, url: media, position: 10, updatedAt: 1 })
    await post('/api/playback/batch', { items: [
      { entryId: id, url: media, position: 5, updatedAt: 1 },
      { entryId: id, url: media, position: 20, updatedAt: 2 },
      { entryId: id, url: media, position: 30, updatedAt: 3 },
      { entryId: 'missing', url: media, position: 10, updatedAt: 1 },
    ] })
    for (let count = 0; count < 2; count++) expect(await nextEvent()).toEqual(['playback', { entryIds: [id] }])

    const device = 'a'.repeat(32)
    const edit = { device, writer: device, generation: 0, sequence: 1, action: 'edit', base: { font: 'none' }, values: { font: 'source' } }
    const patch = (body: unknown) => json(request('/api/settings/reading', { method: 'PATCH', body }))
    await patch(edit)
    await patch(edit)
    await patch({ ...edit, sequence: 2, action: 'reset', base: {}, values: {} })
    expect(await nextEvent()).toEqual(['readingPreferences', { revision: 1, generation: 0 }])
    expect(await nextEvent()).toEqual(['readingPreferences', { revision: 2, generation: 1 }])

    const db = new PaperDatabase(databasePath)
    try { db.createBriefing({ ...db.getBriefing('edition')!, id: 'new-edition', kind: 'evening' }, []) }
    finally { db.close() }
    expect(await nextEvent()).toEqual(['briefing', { id: 'new-edition', kind: 'evening' }])
  } finally { controller.abort() }
}, 8000)

it('revalidates private snapshots and invalidates navigation when views change', async () => {
  let navigationTag = ''
  for (const route of ['/api/organization', '/api/navigation', '/api/pulse', '/api/settings/reading', '/api/briefings']) {
    const first = await request(route)
    expect(first.headers.get('cache-control')).toBe('private, no-cache')
    const tag = first.headers.get('etag')!
    expect(tag).toMatch(/^W\/"[^"]+"$/)
    await first.json()
    const unchanged = await request(route, { headers: { 'If-None-Match': `"old", ${tag.slice(2)}` } })
    expect(unchanged.status, route).toBe(304)
    expect(unchanged.headers.get('etag')).toBe(tag)
    expect(unchanged.headers.get('cache-control')).toBe('private, no-cache')
    expect(await unchanged.text()).toBe('')
    if (route === '/api/navigation') navigationTag = tag
  }
  const { id } = await json(request('/api/views', { method: 'POST', body: { title: 'Fixture view', query: 'article' } }), 201)
  const changed = await request('/api/navigation', { headers: { 'If-None-Match': navigationTag } })
  expect(changed.status).toBe(200)
  expect((await changed.json()).savedViews).toContainEqual(expect.objectContaining({ id }))
  await json(request(`/api/views/${id}`, { method: 'DELETE', headers: { 'If-Match': '"1"' } }))
})

it('accepts bodyless feed and discussion deletes and retains JSON delete bodies', async () => {
  const query = new URLSearchParams([['id', feedIds[1]], ['id', `${feedIds[2]},${feedIds[3]}`]])
  await json(request(`/api/feeds?${query}`, { method: 'DELETE' }))
  const navigation = await json(request('/api/navigation'))
  expect(navigation.uncategorized.map((feed: { id: string }) => feed.id)).toEqual([feedIds[0]])
  await json(request(`/api/discussion?${new URLSearchParams({ entryId })}`, { method: 'DELETE' }))
  const { id } = await json(request('/api/views', { method: 'POST', body: { title: 'Old client', query: 'article' } }), 201)
  await json(request(`/api/views/${id}`, { method: 'DELETE', body: { revision: 1 } }))
})

it('backs up v35 and backfills existing annotation timestamps', () => {
  const migrationPath = path.join(directory, 'migration.sqlite')
  const live = new DatabaseSync(databasePath, { readOnly: true })
  try { live.prepare('VACUUM INTO ?').run(migrationPath) }
  finally { live.close() }
  const original = new PaperDatabase(migrationPath)
  try {
    original.greaderDatabase.exec('DROP INDEX annotations_updated; ALTER TABLE annotations DROP COLUMN updated_at_ms; DROP TABLE annotation_deletions; PRAGMA user_version = 35')
    original.greaderDatabase.prepare('INSERT INTO annotations(entry_id, note, created_at) VALUES (?, ?, ?)')
      .run(entryId, 'Existing note', '2026-01-02T03:04:05.678Z')
  } finally { original.close() }
  const upgraded = new PaperDatabase(migrationPath)
  try {
    expect(upgraded.greaderDatabase.prepare('PRAGMA user_version').get()?.user_version).toBe(DATABASE_VERSION)
    expect(upgraded.greaderDatabase.prepare('SELECT updated_at_ms FROM annotations').get()?.updated_at_ms).toBe(Date.parse('2026-01-02T03:04:05Z'))
  } finally { upgraded.close() }
  const backup = new DatabaseSync(migrationPath + '.before-mobile-sync-v36', { readOnly: true })
  try { expect(backup.prepare('PRAGMA user_version').get()?.user_version).toBe(35) }
  finally { backup.close() }
})

it('backs up v36 and retains existing webhook subscriptions', () => {
  const migrationPath = path.join(directory, 'push-migration.sqlite')
  const original = new PaperDatabase(migrationPath)
  const target = { id: 'existing', name: 'Fixture', events: ['new_entries'], kind: 'webhook', feedId: '', folderId: '' } as const
  try {
    original.webhooks.add({ ...target, events: [...target.events] })
    original.greaderDatabase.exec('ALTER TABLE webhook_targets DROP COLUMN briefings; DROP TABLE push_devices; PRAGMA user_version=36')
  } finally { original.close() }
  const upgraded = new PaperDatabase(migrationPath)
  try {
    expect(upgraded.greaderDatabase.prepare('PRAGMA user_version').get()?.user_version).toBe(DATABASE_VERSION)
    expect(upgraded.webhooks.targets()).toEqual([target])
    expect(upgraded.pushDevices.list()).toEqual([])
  } finally { upgraded.close() }
  const backup = new DatabaseSync(migrationPath + '.before-push-devices-v37', { readOnly: true })
  try {
    expect(backup.prepare('PRAGMA user_version').get()?.user_version).toBe(36)
    expect(backup.prepare("SELECT name FROM sqlite_schema WHERE name='push_devices'").get()).toBeUndefined()
  } finally { backup.close() }
})

it('upgrades a v37 library through storage bootstrap and leaves existing annotation keys NULL', async () => {
  const stateDir = path.join(directory, 'annotation-migration')
  fs.mkdirSync(stateDir)
  const migrationPath = path.join(stateDir, 'paper.sqlite')
  const live = new DatabaseSync(databasePath, { readOnly: true })
  try { live.prepare('VACUUM INTO ?').run(migrationPath) }
  finally { live.close() }
  const original = new DatabaseSync(migrationPath)
  let existingId: number
  try {
    original.exec('ALTER TABLE annotations DROP COLUMN client_id; DROP TABLE annotation_create_receipts; PRAGMA user_version=37')
    existingId = Number(original.prepare('INSERT INTO annotations(entry_id, note, created_at) VALUES (?, ?, ?)')
      .run(entryId, 'Existing note', '2026-01-02T03:04:05.678Z').lastInsertRowid)
  } finally { original.close() }
  const storage = await openCoordinatedStorage(stateDir)
  try {
    const db = storage.database.greaderDatabase
    expect(db.prepare('PRAGMA user_version').get()?.user_version).toBe(DATABASE_VERSION)
    expect(db.prepare('SELECT note, client_id FROM annotations WHERE id = ?').get(existingId))
      .toEqual({ note: 'Existing note', client_id: null })
    expect(db.prepare('SELECT * FROM annotation_create_receipts').all()).toEqual([])
    const body = { entryId, note: 'New note', clientId: crypto.randomUUID() }
    const id = storage.database.annotations.create(body)
    expect(storage.database.annotations.create(body)).toBe(id)
    expect(db.prepare('SELECT client_id FROM annotations WHERE id = ?').get(id)?.client_id).toBe(body.clientId)
  } finally { storage.close() }
  const backup = new DatabaseSync(migrationPath + '.before-annotation-idempotency-v38', { readOnly: true })
  try {
    expect(backup.prepare('PRAGMA user_version').get()?.user_version).toBe(37)
    expect(backup.prepare('SELECT note FROM annotations WHERE id = ?').get(existingId)?.note).toBe('Existing note')
  } finally { backup.close() }
})

it('saves shared URLs into Starred and replays receipts after deletion', async () => {
  const body = { url: 'https://example.test/shared', clientId: crypto.randomUUID() }
  const route = '/api/save/library'
  const save = (input: unknown) => request(route, { method: 'POST', body: input })
  expect((await fetch(base + route, { method: 'POST' })).status).toBe(401)
  const { id } = await json(save(body), 201)
  expect(await json(save({ ...body, clientId: body.clientId.toUpperCase() }))).toEqual({ id })
  expect((await save({ ...body, title: 'Changed' })).status).toBe(409)
  expect((await save({ ...body, clientId: 'invalid' })).status).toBe(400)
  const { entry: item } = await json(request('/api/entries/item', { method: 'POST', body: { id } }))
  expect(item).toMatchObject({ id, url: body.url, starred: true })
  const since = (await json(request('/api/sync/changes'))).cursor
  const db = new PaperDatabase(databasePath)
  try { db.greaderDatabase.prepare('DELETE FROM entries WHERE id = ?').run(id) }
  finally { db.close() }
  const changes = await json(request('/api/sync/changes?since=' + since + '&limit=1'))
  expect(changes.deletedEntryIds).toEqual([id])
  expect(changes.hasMore).toBe(true)
  expect(await json(save(body))).toEqual({ id })
})

it('syncs label definitions and replaces membership after attach and detach', async () => {
  const since = (await json(request('/api/sync/changes'))).cursor
  const route = '/api/sync/changes?since=' + since
  const initial = await request(route)
  const headers = { 'If-None-Match': initial.headers.get('etag')! }
  const nextCursor = (await initial.json()).cursor
  expect((await request('/api/sync/changes?since=' + nextCursor, { headers })).status).toBe(304)
  const { id } = await json(request('/api/labels', { method: 'POST', body: { title: 'Offline' } }), 201)
  const membership = '/api/entries/' + encodeURIComponent(entryId) + '/labels'
  await json(request(membership, { method: 'POST', body: { labelId: id } }))
  const added = await json(request(route, { headers }))
  expect(added.labels).toContainEqual({ id, title: 'Offline' })
  expect(added.entries).toContainEqual(expect.objectContaining({ id: entryId, labelIds: [id] }))
  await json(request(membership + '/' + id, { method: 'DELETE' }))
  const removed = await json(request('/api/sync/changes?since=' + added.cursor))
  expect(removed.entries).toContainEqual(expect.objectContaining({ id: entryId, labelIds: [] }))
  await json(request('/api/labels/' + id, { method: 'DELETE' }))
  expect((await json(request(route))).labels).not.toContainEqual({ id, title: 'Offline' })
})

it('requests a fresh library when the deletion window no longer covers the cursor', async () => {
  const db = new PaperDatabase(databasePath)
  try {
    const sql = db.greaderDatabase
    // Fill the journal up to its boundary, then exercise pruning through an article deletion.
    const since = Date.now() - 100
    sql.prepare(`WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<${retainedDeletions})
      INSERT INTO sync_deletions(entry_id, sequence, modified_ms) SELECT 'old-'||i, i, ? FROM n`).run(since)
    sql.prepare('DELETE FROM entries WHERE id = ?').run(entryChanges[2].id)
    const changes = await json(request('/api/sync/changes?since=' + since))
    expect(changes.reset).toBe(true)
    expect(sql.prepare('SELECT count(*) AS n FROM sync_deletions').get()?.n).toBe(retainedDeletions)
    expect((await json(request('/api/sync/changes?since=' + changes.serverTimeMs))).reset).toBe(false)
  } finally { db.close() }
})

it('backs up v38 and resets cursors that predate deletion tracking', async () => {
  const stateDir = path.join(directory, 'native-sync-migration')
  fs.mkdirSync(stateDir)
  const migrationPath = path.join(stateDir, 'paper.sqlite')
  const copy = new PaperDatabase(migrationPath)
  try {
    copy.greaderDatabase.exec(`DROP TRIGGER sync_article_deleted;
      DROP TABLE sync_deletions; DROP TABLE sync_history_floor; DROP TABLE library_save_receipts;
      PRAGMA user_version=38`)
  } finally { copy.close() }
  const storage = await openCoordinatedStorage(stateDir)
  try {
    expect(storage.database.mobileChanges(fixtureTime, 0, 100).reset).toBe(true)
    expect(storage.database.mobileChanges(0, 0, 100).reset).toBe(false)
  } finally { storage.close() }
  const backup = new DatabaseSync(migrationPath + '.before-native-sync-v39', { readOnly: true })
  try {
    expect(backup.prepare('PRAGMA user_version').get()?.user_version).toBe(38)
    expect(backup.prepare("SELECT name FROM sqlite_schema WHERE name='sync_deletions'").get()).toBeUndefined()
  } finally { backup.close() }
})
