import { createHash } from 'node:crypto'
import { existsSync, mkdtempSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { once } from 'node:events'
import { DatabaseSync } from 'node:sqlite'
import express from 'express'
import { afterEach, expect, it, vi } from 'vitest'
import { authGate } from '../src/server/auth-routes'
import { DATABASE_VERSION, NATIVE_SYNC_VERSION, READWISE_SYNC_VERSION } from '../src/server/auth-schema'
import { DIAGNOSTICS_VERSION } from '../src/server/diagnostics-store'
import { loadConfig } from '../src/server/config'
import { ConnectionSettings } from '../src/server/connections'
import { PaperDatabase } from '../src/server/db'
import type { ReadwiseHighlight } from '../src/server/readwise-outbox'
import { ReadwiseSync } from '../src/server/readwise-sync'
import { readwiseSyncRoutes } from '../src/server/readwise-sync-routes'

const TOKEN = 'synthetic-readwise-fixture'
const OTHER_TOKEN = 'synthetic-other-readwise-fixture'
const PAPER_URL = 'https://paper.example.test'
const NOW = Date.parse('2026-01-02T03:04:05Z')
const noContent = () => new Response(null, { status: 204 })
const cleanup: (() => unknown)[] = []
afterEach(async () => {
  for (const action of cleanup.splice(0).reverse()) await action()
  vi.restoreAllMocks()
  vi.unstubAllEnvs()
})

function provider() {
  interface Item { id: number; text: string; note: string; url: string }
  const books = new Map<string, { id: number; title: string; author: string; source_url: string; highlights: Item[] }>()
  const batches: ReadwiseHighlight[][] = []
  const changes: { method: string; id: number; note?: string }[] = []
  let nextId = 100
  const transport = vi.fn<typeof fetch>(async (input, init) => {
    const url = new URL(String(input))
    expect(url.origin).toBe('https://readwise.io')
    expect(new Headers(init?.headers).get('Authorization')).toBe('Token ' + TOKEN)
    if (url.pathname === '/api/v2/auth/') return noContent()
    if (url.pathname === '/api/v2/highlights/' && init?.method === 'POST') {
      const { highlights } = JSON.parse(String(init.body)) as { highlights: ReadwiseHighlight[] }
      batches.push(highlights)
      const modified = new Map<number, number[]>()
      for (const highlight of highlights) {
        const key = JSON.stringify([highlight.title, highlight.author, highlight.source_url])
        let book = books.get(key)
        if (!book) {
          book = { id: ++nextId, title: highlight.title ?? 'Quotes', author: highlight.author ?? '',
            source_url: highlight.source_url ?? '', highlights: [] }
          books.set(key, book)
        }
        if (book.highlights.some(item => item.text === highlight.text)) continue
        const item = { id: ++nextId, text: highlight.text, note: highlight.note, url: highlight.highlight_url }
        book.highlights.unshift(item)
        modified.set(book.id, [item.id, ...modified.get(book.id) ?? []])
      }
      return Response.json([...modified].reverse().map(([id, modified_highlights]) => ({ id, modified_highlights })))
    }
    if (url.pathname === '/api/v2/export/') {
      const ids = url.searchParams.get('ids')?.split(',').map(Number)
      const results = [...books.values()].filter(book => !ids || ids.includes(book.id)).reverse()
      const offset = Number(url.searchParams.get('pageCursor') ?? 0)
      return Response.json({ results: results.slice(offset, offset + 1), nextPageCursor: offset + 1 < results.length ? String(offset + 1) : null })
    }
    const id = Number(url.pathname.match(/^\/api\/v2\/highlights\/(\d+)\/$/)?.[1])
    for (const book of books.values()) {
      const index = book.highlights.findIndex(item => item.id === id)
      if (index < 0) continue
      if (init?.method === 'PATCH') {
        const { note } = JSON.parse(String(init.body))
        book.highlights[index].note = note
        changes.push({ method: 'PATCH', id, note })
        return Response.json(book.highlights[index])
      }
      if (init?.method === 'DELETE') {
        book.highlights.splice(index, 1)
        changes.push({ method: 'DELETE', id })
        return noContent()
      }
    }
    return new Response(null, { status: 404 })
  })
  return { transport, batches, changes, items: () => [...books.values()].flatMap(book => book.highlights) }
}

function fixture(environmentToken = TOKEN) {
  const dir = mkdtempSync(join(tmpdir(), 'paper-readwise-'))
  vi.stubEnv('STATE_DIR', dir)
  vi.stubEnv('PAPER_BACKEND', 'standalone')
  vi.stubEnv('READWISE_TOKEN', environmentToken)
  const databasePath = join(dir, 'paper.sqlite')
  const legacyFile = join(dir, 'readwise-sync.json')
  const connectionFor = () => new ConnectionSettings(loadConfig({ internalSecret: 'fixture-internal', signingSecret: 'fixture-signing' }))
  let db = new PaperDatabase(databasePath)
  let now = NOW
  const remote = provider()
  let connection = connectionFor()
  const syncFor = () => new ReadwiseSync(db.readwiseOutbox, connection, dir, PAPER_URL, remote.transport, () => now, 0)
  let sync = syncFor()
  cleanup.push(() => rmSync(dir, { recursive: true, force: true }), () => db.close(), () => sync.stop())
  const backend = db.bindStandalone()
  const feed = db.saveLocalSubscription(backend.id, { title: 'Journal', url: 'https://example.test/feed' })
  for (const name of ['birds', 'plants']) {
    const entry = { feedTitle: 'Journal', feedUrl: 'https://example.test/feed', title: `Notes on ${name} &amp; habitats`, author: 'Fixture writer',
      url: `https://example.test/${name}`, contentHtml: '<p>Field report</p>', excerpt: '', publishedAt: new Date(NOW).toISOString(),
      timestamp: NOW, readingMinutes: 1, thumbnailUrl: '', kind: 'article' as const }
    db.importSourceEntries(backend.id, feed, [{ identity: { externalId: name }, entry }])
  }
  const entries = db.localEntriesPage({ kind: 'all', id: 'all', title: 'All articles' }, { unreadOnly: false }).items
  const entryId = entries.find(entry => entry.url.endsWith('/birds'))!.id
  const alternate = entries.find(entry => entry.url.endsWith('/plants'))!.id
  const highlightInput = (text: string, entry = entryId) => ({
    entryId: entry, anchor: { body: 'feed' as const, quote: { exact: text, prefix: '', suffix: '' }, position: { start: 5, end: 5 + text.length } },
  })
  return {
    get db() { return db }, get sync() { return sync }, get connection() { return connection },
    remote, dir, databasePath, entryId, alternate, highlightInput, legacyFile,
    highlight: (text: string, entry = entryId) => db.annotations.create(highlightInput(text, entry)),
    advance: (ms: number) => { now += ms },
    enable: () => sync.setEnabled(true),
    legacy: (token: string) => {
      writeFileSync(legacyFile, JSON.stringify({ token }), { mode: 0o600 })
      db.readwiseOutbox.configure(createHash('sha256').update(token).digest('hex'))
      db.readwiseOutbox.enableVerified()
    },
    restart: async () => {
      await sync.stop()
      db.close()
      db = new PaperDatabase(databasePath)
      connection = connectionFor()
      sync = syncFor()
    },
  }
}

it('batches highlight creates across articles and uses the correct IDs for note edits and deletes', async () => {
  const f = fixture()
  await f.enable()
  const id = f.highlight('First passage')
  const note = f.db.annotations.create({ entryId: f.entryId, parentId: id, note: 'First note' })
  f.db.annotations.create({ entryId: f.entryId, parentId: id, note: 'Second note' })
  f.db.annotations.create({ entryId: f.entryId, note: 'Only saved in Paper' })
  for (let i = 0; i < 29; i++) f.highlight(`Passage ${i}`, i % 2 ? f.entryId : f.alternate)
  expect(f.sync.status().pending).toBe(30)
  expect(f.remote.batches).toHaveLength(0)
  await f.sync.runOnce()
  await f.sync.runOnce()
  expect(f.remote.batches.map(batch => batch.length)).toEqual([25, 5])
  expect(f.remote.batches[0][0]).toMatchObject({
    text: 'First passage', note: 'First note\n\nSecond note', title: 'Notes on birds & habitats',
    author: 'Fixture writer', source_url: 'https://example.test/birds', source_type: 'paper', location: 5,
    category: 'articles', location_type: 'offset', highlight_url: expect.stringMatching(new RegExp(`/a/\\d+\\?annotation=${id}$`)),
  })
  const remoteId = f.remote.items().find(item => item.text === 'First passage')!.id
  f.db.annotations.change(note, 1, { note: 'Revised note' })
  await f.sync.runOnce()
  f.db.annotations.change(note, 2)
  await f.sync.runOnce()
  f.db.annotations.change(id, 5)
  await f.sync.runOnce()
  expect(f.remote.changes).toEqual([
    { method: 'PATCH', id: remoteId, note: 'Revised note\n\nSecond note' },
    { method: 'PATCH', id: remoteId, note: 'Second note' },
    { method: 'DELETE', id: remoteId },
  ])
  expect(f.sync.status()).toMatchObject({ pending: 0, lastSyncedAt: new Date(NOW).toISOString(), lastError: null })
})

it('retries across a restart and recovers the ID after Readwise accepted the original POST', async () => {
  const f = fixture()
  await f.enable()
  const input = { ...f.highlightInput('An idempotent passage'), clientId: '00000000-0000-4000-8000-000000000001' }
  const { id } = f.db.annotations.createWithReceipt(input)
  expect(f.db.annotations.createWithReceipt(input)).toEqual({ id, created: false })
  const normal = f.remote.transport.getMockImplementation()!
  f.remote.transport.mockImplementationOnce(async (input, init) => {
    await normal(input, init)
    throw new Error(`Synthetic lost response with ${TOKEN}`)
  })
  await f.sync.runOnce()
  expect(f.sync.status()).toMatchObject({ pending: 1, lastError: 'Could not reach Readwise.' })
  await f.restart()
  f.advance(4999)
  await f.sync.runOnce()
  expect(f.remote.batches).toHaveLength(1)
  const note = f.db.annotations.create({ entryId: f.entryId, parentId: id, note: 'Added while waiting' })
  f.advance(1)
  await f.sync.runOnce()
  await f.sync.runOnce()
  expect(f.remote.batches[1]).toEqual(f.remote.batches[0])
  expect(f.remote.items()).toEqual([expect.objectContaining({ text: 'An idempotent passage', note: 'Added while waiting' })])
  f.db.annotations.change(note, 1)
  await f.sync.runOnce()
  expect(f.remote.items()[0].note).toBe('')
})

it('respects Retry-After across restarts and disables sync on a 401 while keeping queued work', async () => {
  const f = fixture()
  await f.enable()
  f.highlight('First queued highlight')
  f.remote.transport.mockResolvedValueOnce(new Response(TOKEN, { status: 429, headers: { 'Retry-After': '90' } }))
  await f.sync.runOnce()
  expect(f.sync.status()).toMatchObject({ retryAt: new Date(NOW + 90_000).toISOString(), pending: 1 })
  await f.restart()
  f.highlight('Second queued highlight')
  const calls = f.remote.transport.mock.calls.length
  f.advance(89_999)
  await f.sync.runOnce()
  expect(f.remote.transport).toHaveBeenCalledTimes(calls)
  f.advance(1)
  f.remote.transport.mockResolvedValueOnce(new Response(TOKEN, { status: 401 }))
  await f.sync.runOnce()
  expect(f.sync.status()).toMatchObject({
    enabled: false, tokenConfigured: true, pending: 2,
    lastError: 'Readwise rejected the token. Update it in Reading & connections, then turn sync on.',
  })
  f.remote.transport.mockResolvedValueOnce(new Response(TOKEN, { status: 401 }))
  await expect(f.sync.setEnabled(true)).rejects.toThrow('Readwise rejected the token.')
  await f.enable()
  await f.sync.runOnce()
  await f.sync.runOnce()
  expect(f.sync.status().pending).toBe(0)
})

it('backfills once, skips unsent deletions, and leaves matching imports from another source alone', async () => {
  const f = fixture()
  const external = 'A highlight already in Readwise'
  const untouched = f.highlight(external)
  const deleted = f.highlight('This was removed before sending')
  f.highlight('A highlight to send')
  f.db.annotations.create({ entryId: f.entryId, note: 'Standalone note' })
  expect(f.sync.status().pending).toBe(0)
  await f.enable()
  const payload = f.db.readwiseOutbox.highlight(untouched, PAPER_URL)
  await f.remote.transport('https://readwise.io/api/v2/highlights/', {
    method: 'POST', headers: { Authorization: 'Token ' + TOKEN },
    body: JSON.stringify({ highlights: [{ ...payload, highlight_url: 'https://example.test/other-highlight' }] }),
  })
  expect(f.sync.backfill().backfill).toEqual({ total: 3, completed: 0 })
  expect(f.sync.backfill().pending).toBe(3)
  await f.sync.setEnabled(false)
  f.db.annotations.change(deleted, 1)
  await f.sync.runOnce()
  expect(f.remote.batches).toHaveLength(1)
  await f.sync.setEnabled(true)
  await f.sync.runOnce()
  expect(f.sync.status().backfill).toEqual({ total: 3, completed: 2 })
  await f.sync.runOnce()
  expect(f.sync.backfill().backfill).toEqual({ total: 3, completed: 3 })
  f.db.annotations.create({ entryId: f.entryId, parentId: untouched, note: 'Added after backfill' })
  expect(f.sync.status().backfill).toEqual({ total: 3, completed: 3 })
  await f.sync.runOnce()
  f.db.annotations.change(untouched, 2)
  await f.sync.runOnce()
  expect(f.remote.items().map(item => item.text).sort()).toEqual([external, 'A highlight to send'])
  expect(f.remote.changes).toEqual([])
})

it('reconciles an in-flight create after a highlight is deleted in Paper', async () => {
  const f = fixture()
  await f.enable()
  const id = f.highlight('A passage deleted while sending')
  const normal = f.remote.transport.getMockImplementation()!
  const sent = Promise.withResolvers<void>()
  const resume = Promise.withResolvers<void>()
  f.remote.transport.mockImplementationOnce(async (input, init) => {
    const response = await normal(input, init)
    sent.resolve()
    await resume.promise
    return response
  })
  const sending = f.sync.runOnce()
  await sent.promise
  try { f.db.annotations.change(id, 1) }
  finally { resume.resolve() }
  await sending
  await f.restart()
  await f.sync.runOnce()
  expect(f.remote.items()).toEqual([])
  expect(f.sync.status().pending).toBe(0)
})

it('keeps tokens out of settings responses, parser errors and logs, and requires the owner when login is on', async () => {
  const f = fixture('')
  const log = vi.spyOn(console, 'error').mockImplementation(() => {})
  const app = express()
  app.use(authGate(f.db.auth))
  app.use('/api/settings/readwise', readwiseSyncRoutes(f.sync))
  const server = app.listen(0, '127.0.0.1')
  await once(server, 'listening')
  cleanup.push(() => new Promise<void>(resolve => server.close(() => resolve())))
  const port = (server.address() as { port: number }).port
  const settings = `http://127.0.0.1:${port}/api/settings/readwise`
  const go = async (path = '', method = 'GET', body?: string, headers?: HeadersInit) => {
    const result = await fetch(settings + path, { method, body, headers: { 'Content-Type': 'application/json', ...headers } })
    expect(result.headers.get('Cache-Control')).toBe('no-store')
    const value = await result.text()
    expect(value).not.toContain(TOKEN)
    return { status: result.status, json: JSON.parse(value) }
  }
  expect(await go('', 'PATCH', JSON.stringify({ enabled: true }))).toMatchObject({ status: 409 })
  expect(await go('', 'PATCH', `{"token":"${TOKEN}",broken}`)).toEqual({ status: 400, json: { error: 'Send valid JSON.' } })
  expect(await go()).toMatchObject({ json: { tokenConfigured: false, enabled: false } })
  expect((await fetch(settings + '/verify', { method: 'POST' })).status).toBe(404)
  expect((await fetch(settings, { method: 'DELETE' })).status).toBe(404)
  const view = f.connection.update({ readwise: { token: TOKEN } })
  expect(JSON.stringify(view)).not.toContain(TOKEN)
  expect(await go()).toMatchObject({ json: { tokenConfigured: true, enabled: false } })
  const body = JSON.stringify({ enabled: true })
  f.remote.transport.mockResolvedValueOnce(new Response(TOKEN, { status: 500 }))
  expect(await go('', 'PATCH', body)).toMatchObject({ status: 502 })
  expect(await go('', 'PATCH', body)).toMatchObject({ status: 200, json: { tokenConfigured: true, enabled: true } })
  expect(await go('', 'PATCH', JSON.stringify({ enabled: false }))).toMatchObject({ json: { tokenConfigured: true, enabled: false } })
  expect(log).not.toHaveBeenCalled()
  const revision = await f.db.auth.setup(f.db.auth.setupCode(), 'fixture-owner', 'synthetic-owner-password')
  const session = f.db.auth.newSession('', 'fixture', revision)
  const appToken = await f.db.auth.createApp('fixture-device', session, { scope: 'paper-app' })
  expect(await go('', 'GET', undefined, { Authorization: `Bearer ${appToken.password}` })).toMatchObject({ status: 401 })
  expect(await go('', 'GET', undefined, { Cookie: `paper_session=${session}` })).toMatchObject({ status: 200 })
})

it('uses the saved connection token over the environment even when Reader article saves are off', async () => {
  const f = fixture(OTHER_TOKEN)
  expect(f.connection.view().readwise).toMatchObject({ tokenSource: 'environment' })
  f.connection.update({ readwise: { token: TOKEN, enabled: false } })
  await f.enable()
  f.highlight('Sent with the saved connection token')
  await f.sync.runOnce()
  expect(f.connection.view().readwise).toMatchObject({ enabled: false, tokenSource: 'settings' })
  expect(f.remote.items()).toEqual([expect.objectContaining({ text: 'Sent with the saved connection token' })])
  f.connection.update({ readwise: { enabled: true, location: 'archive' } })
  expect(f.sync.status()).toMatchObject({ tokenConfigured: true, enabled: true, pending: 0 })
})

it.each([
  { source: 'a missing connection token', connectionToken: '' },
  { source: 'a matching connection token', connectionToken: TOKEN },
])('keeps the existing queue when migrating with $source', async ({ connectionToken }) => {
  const f = fixture(connectionToken)
  f.legacy(TOKEN)
  const id = f.highlight('Queued before the upgrade')
  f.db.readwiseOutbox.rememberId(id, 739)
  await f.restart()
  expect(existsSync(f.legacyFile)).toBe(false)
  expect(f.connection.view().readwise.tokenSource).toBe(connectionToken ? 'environment' : 'settings')
  if (!connectionToken) expect(statSync(join(f.dir, 'connections.json')).mode & 0o777).toBe(0o600)
  expect(f.connection.readwiseToken()).toBe(TOKEN)
  expect(f.sync.status()).toMatchObject({ tokenConfigured: true, enabled: true, pending: 1 })
  expect(f.db.readwiseOutbox.due(NOW, 1)).toMatchObject([{ annotationId: id, remoteId: 739 }])
  expect(f.remote.transport).not.toHaveBeenCalled()
})

it('prefers the shared token during migration and drops the queue for the other account', async () => {
  const f = fixture()
  f.legacy(OTHER_TOKEN)
  const id = f.highlight('Queued for the old account')
  f.db.readwiseOutbox.rememberId(id, 739)
  await f.restart()
  expect(existsSync(f.legacyFile)).toBe(false)
  expect(f.connection.view().readwise.tokenSource).toBe('environment')
  expect(f.sync.status()).toMatchObject({ tokenConfigured: true, enabled: false, pending: 0 })
  await f.sync.runOnce()
  expect(f.remote.transport).not.toHaveBeenCalled()
  await f.enable()
  f.sync.backfill()
  await f.sync.runOnce()
  expect(f.remote.changes).toEqual([])
  expect(f.remote.items()).toEqual([expect.objectContaining({ text: 'Queued for the old account' })])
})

it('discards an in-flight response when the connection token changes and clears it on removal', async () => {
  const f = fixture()
  await f.enable()
  const id = f.highlight('Mapped before the token changed')
  await f.sync.runOnce()
  f.db.annotations.create({ entryId: f.entryId, parentId: id, note: 'Queued note change' })
  const sent = Promise.withResolvers<void>()
  const resume = Promise.withResolvers<Response>()
  f.remote.transport.mockImplementationOnce(async () => {
    sent.resolve()
    return resume.promise
  })
  const work = f.sync.runOnce()
  await sent.promise
  try {
    f.connection.update({ readwise: { token: OTHER_TOKEN } })
    f.sync.connectionChanged()
  } finally { resume.resolve(new Response(TOKEN, { status: 401 })) }
  await work
  expect(f.sync.status()).toMatchObject({ tokenConfigured: true, enabled: false, pending: 0, lastError: null, lastSyncedAt: null })
  f.connection.update({ readwise: { token: null } })
  expect(f.sync.status()).toMatchObject({ tokenConfigured: false, enabled: false, pending: 0 })
  await expect(f.enable()).rejects.toThrow('Set up Readwise')
})

it('upgrades v39 through Readwise v40 and diagnostics v41 and preserves highlights', async () => {
  const f = fixture()
  const id = f.highlight('A highlight saved before the upgrade')
  f.db.greaderDatabase.exec(`
    DROP TABLE diagnostics_reports;
    DROP TABLE diagnostics_usage;
    DROP TABLE readwise_sync;
    DROP TABLE readwise_outbox;
    PRAGMA user_version = ${NATIVE_SYNC_VERSION};
  `)
  await f.restart()
  expect(f.db.greaderDatabase.prepare('PRAGMA user_version').get()?.user_version).toBe(DATABASE_VERSION)
  expect(f.db.greaderDatabase.prepare('PRAGMA integrity_check').get()?.integrity_check).toBe('ok')
  expect(f.db.diagnostics.accepting()).toBe(true)
  expect(f.db.annotations.list().items[0]).toMatchObject({ id })
  const beforeReadwise = new DatabaseSync(`${f.databasePath}.before-readwise-sync-v${READWISE_SYNC_VERSION}`, { readOnly: true })
  const beforeDiagnostics = new DatabaseSync(`${f.databasePath}.before-diagnostics-v${DIAGNOSTICS_VERSION}`, { readOnly: true })
  try {
    expect(beforeReadwise.prepare('PRAGMA user_version').get()?.user_version).toBe(NATIVE_SYNC_VERSION)
    expect(beforeReadwise.prepare("SELECT name FROM sqlite_schema WHERE name = 'readwise_sync'").get()).toBeUndefined()
    expect(beforeDiagnostics.prepare('PRAGMA user_version').get()?.user_version).toBe(READWISE_SYNC_VERSION)
    expect(beforeDiagnostics.prepare('SELECT enabled FROM readwise_sync WHERE id = 1').get()?.enabled).toBe(0)
    expect(beforeDiagnostics.prepare("SELECT name FROM sqlite_schema WHERE name = 'diagnostics_reports'").get()).toBeUndefined()
  } finally {
    beforeDiagnostics.close()
    beforeReadwise.close()
  }
})
