import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import type { Server } from 'node:http'
import { DatabaseSync } from 'node:sqlite'
import express from 'express'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import fixture from './fixtures/metrickit.json'
import { PaperDatabase } from '../src/server/db'
import { DATABASE_VERSION, READWISE_SYNC_VERSION } from '../src/server/auth-schema'
import { DIAGNOSTICS_BODY_LIMIT, DIAGNOSTICS_VERSION } from '../src/server/diagnostics-store'
import { diagnosticsRouter, diagnosticsSettingsRouter } from '../src/server/diagnostics-routes'
import { DIAGNOSTICS_DAY_MS as DAY, utcDay } from '../src/server/diagnostics-input'
import { requireSameOrigin } from '../src/server/request-origin'
import { RetentionService } from '../src/server/retention'
import { freshRssIdentity } from '../src/server/identity'

const client = { platform: 'ipados', appVersion: '0.1.3', build: '10502', os: '26.2', model: 'iPad16,1',
  installId: '00000000-0000-4000-8000-000000000001' }
const day = utcDay(Date.now())
const receivedAt = new Date().toISOString()
const reports = [{ kind: 'metric', receivedAt, payload: fixture.metric }, { kind: 'diagnostic', receivedAt, payload: fixture.diagnostic }]
const usageDay = (count: number, p50Ms = 30, p90Ms = 50) => ({
  day, counts: { articleOpened: count }, timings: { articleOpen: { count, p50Ms, p90Ms, maxMs: p90Ms + 10 } },
})

let directory: string, databaseFile: string, db: PaperDatabase, base: string, server: Server
beforeEach(async () => {
  directory = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-diagnostics-test-'))
  databaseFile = path.join(directory, 'paper.sqlite')
  db = new PaperDatabase(databaseFile)
  const app = express()
  app.use(requireSameOrigin('https://paper.example.test'))
  app.use('/api/diagnostics', diagnosticsRouter(db.diagnostics))
  app.use('/api/settings/diagnostics', diagnosticsSettingsRouter(db.diagnostics))
  server = await new Promise<Server>(resolve => { const listener = app.listen(0, '127.0.0.1', () => resolve(listener)) })
  const address = server.address()
  base = `http://127.0.0.1:${typeof address === 'object' && address?.port}`
})
afterEach(async () => {
  server.closeAllConnections()
  await new Promise<void>(resolve => server.close(() => resolve()))
  db.close()
  fs.rmSync(directory, { recursive: true, force: true })
})

function send(route: string, body: unknown, method = 'POST', origin = 'https://paper.example.test') {
  return fetch(base + route, {
    method, headers: { 'Content-Type': 'application/json', Origin: origin },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  })
}

it('validates uploads atomically, rejects oversized bodies and never logs parser input', async () => {
  const valid = { client, days: [usageDay(1)] }
  const route = '/api/diagnostics/usage'
  for (const invalid of [
    { ...valid, client: { ...client, installId: 'device name' } },
    { ...valid, days: [usageDay(1), { ...usageDay(2), day: '2025-02-29' }] },
    { ...valid, days: [usageDay(1.5)] },
    { ...valid, days: [usageDay(2, 60, 10)] },
    { ...valid, days: [{ day, counts: Object.fromEntries(Array.from({ length: 101 }, (_, index) => ['event' + index, 1])), timings: {} }] },
  ]) expect((await send(route, invalid)).status).toBe(400)

  for (const report of [
    { ...reports[0], kind: 'test' },
    { ...reports[0], receivedAt: '2025-02-29T00:00:00Z' },
    { ...reports[0], payload: [] },
    { ...reports[1], payload: { crashDiagnostics: ['test'] } },
  ]) expect((await send('/api/diagnostics/reports', { client, reports: [reports[0], report] })).status).toBe(400)

  const logger = vi.spyOn(console, 'error')
  try {
    const malformed = await send('/api/diagnostics/reports', '{"synthetic marker":')
    expect(malformed.status).toBe(400)
    expect(await malformed.json()).toEqual({ error: 'Invalid JSON body.' })
    for (const pathname of [route, '/api/diagnostics/reports']) {
      const body = JSON.stringify({ ...valid, ignored: '' })
      const exactly = JSON.stringify({ ...valid, ignored: 'x'.repeat(DIAGNOSTICS_BODY_LIMIT - body.length) })
      const oversized = await send(pathname, exactly + ' ')
      expect(oversized.status).toBe(413)
      expect(await oversized.json()).toEqual({ error: 'Request body is too large.' })
      const exactSize = await send(pathname, pathname === route ? exactly
        : JSON.stringify({ client, reports: [], ignored: 'x'.repeat(DIAGNOSTICS_BODY_LIMIT - JSON.stringify({ client, reports: [], ignored: '' }).length) }))
      expect(exactSize.status).toBe(202)
    }
    expect(logger).not.toHaveBeenCalled()
  } finally { logger.mockRestore() }
  expect(db.greaderDatabase.prepare('SELECT count(*) AS total FROM diagnostics_usage').get()?.total).toBe(1)
  expect(db.greaderDatabase.prepare('SELECT count(*) AS total FROM diagnostics_reports').get()?.total).toBe(0)
})

it('replaces cumulative days, filters unknown fields and summarizes by day and version', async () => {
  const route = '/api/diagnostics/usage'
  const first = { client, days: [{
    ...usageDay(2), counts: { articleOpened: 2, diagnosticFixtureUnknown: { text: 'synthetic marker' } },
    timings: { ...usageDay(2).timings, '__fixture': 'ignored' },
  }] }
  expect((await send(route, first)).status).toBe(202)
  expect((await send(route, { client, days: [usageDay(3, 10, 30)] })).status).toBe(202)
  expect((await send(route, { client, days: [usageDay(3, 10, 30)] })).status).toBe(202)
  const second = { ...client, installId: '00000000-0000-4000-8000-000000000002', appVersion: '0.1.4' }
  expect((await send(route, { client: second, days: [usageDay(1, 50, 70)] })).status).toBe(202)
  const stored = db.greaderDatabase.prepare('SELECT counts_json, timings_json FROM diagnostics_usage').all()
  expect(stored).toHaveLength(2)
  expect(JSON.stringify(stored)).not.toContain('fixture')
  const summary = await (await fetch(base + '/api/diagnostics/summary?days=7')).json()
  expect(summary.usage).toHaveLength(7)
  expect(summary.usage.at(-1)).toEqual({ day, counts: { articleOpened: 4 },
    timings: { articleOpen: { count: 4, p50Ms: 20, p90Ms: 40, maxMs: 80 } } })
  expect(summary.versions).toEqual(expect.arrayContaining([
    expect.objectContaining({ appVersion: '0.1.3', timings: { articleOpen: { count: 3, p50Ms: 10, p90Ms: 30, maxMs: 40 } } }),
    expect.objectContaining({ appVersion: '0.1.4', timings: { articleOpen: { count: 1, p50Ms: 50, p90Ms: 70, maxMs: 80 } } }),
  ]))
  // Unknown names stay out even if no replacement upload follows.
  expect((await send(route, { ...first, client: second })).status).toBe(202)
  expect(db.greaderDatabase.prepare('SELECT counts_json, timings_json FROM diagnostics_usage WHERE install_id = ?')
    .get(second.installId)).toEqual({ counts_json: '{"articleOpened":2}', timings_json: '{"articleOpen":{"count":2,"p50Ms":30,"p90Ms":50,"maxMs":60}}' })
})

it('keeps the MetricKit payload and aggregates histograms and incident counts without counting retries', async () => {
  const updated = { ...fixture.metric, memoryMetrics: { peakMemoryUsage: '200,000 kB' },
    animationMetrics: { scrollHitchTimeRatio: '7.5 ms per s' } }
  const upload = { client: { ...client, appVersion: '0.1.4' }, reports: [
    ...reports,
    { ...reports[0], payload: updated },
    { ...reports[0], payload: { ...updated, includesMultipleApplicationVersions: true } },
  ] }
  for (let retry = 0; retry < 2; retry++) {
    const response = await send('/api/diagnostics/reports', upload)
    expect(response.status).toBe(202)
    expect(await response.json()).toEqual({ accepted: 4 })
  }
  expect(db.greaderDatabase.prepare('SELECT count(*) AS total FROM diagnostics_reports').get()?.total).toBe(4)
  expect(JSON.parse(String(db.greaderDatabase.prepare("SELECT payload_json FROM diagnostics_reports WHERE kind = 'diagnostic'").get()?.payload_json))).toEqual(fixture.diagnostic)
  const summary = await (await fetch(base + '/api/diagnostics/summary')).json()
  expect(summary.days).toBe(30)
  expect(summary.versions).toEqual(expect.arrayContaining([expect.objectContaining({ appVersion: '0.1.3', metrics: {
    launchP50Ms: 500, launchP90Ms: 1000, hangRateMsPerSecond: 6, scrollHitchMsPerSecond: 10,
    peakMemoryBytes: 200_000_000, cpuTimeMs: 5000, gpuTimeMs: 1800,
  } })]))
  expect(summary.diagnostics).toEqual([
    { day, appVersion: '0.1.3', counts: { crash: 1, hang: 0, diskWrite: 0, cpuException: 0 } },
    { day, appVersion: '0.1.4', counts: { crash: 0, hang: 1, diskWrite: 1, cpuException: 1 } },
  ])
  const unexpanded = await fetch(base + '/api/diagnostics/reports?includeStacks=false')
  expect(unexpanded.headers.get('cache-control')).toBe('no-store')
  const [unexpandedReport] = await unexpanded.json()
  expect(unexpandedReport.incidents[0]).not.toHaveProperty('callStackTree')
  const response = await fetch(base + '/api/diagnostics/reports?kind=diagnostic&limit=1&id=' + unexpandedReport.id)
  const [report] = await response.json()
  expect(report.incidents[0]).toMatchObject({ type: 'crash', appVersion: '0.1.3', os: 'iPadOS 26.2', model: 'iPad16,1',
    callStackTree: fixture.diagnostic.crashDiagnostics[0].callStackTree })
  expect(report).not.toHaveProperty('installId')
})

it('turns off both uploads and keeps the previous reports', async () => {
  expect(db.diagnostics.accepting()).toBe(true)
  expect((await send('/api/diagnostics/reports', { client, reports })).status).toBe(202)
  const settings = { acceptAppDiagnostics: false }
  expect((await send('/api/settings/diagnostics', settings, 'PUT', 'https://other.example.test')).status).toBe(403)
  expect(await (await send('/api/settings/diagnostics', settings, 'PUT')).json()).toEqual(settings)
  expect(db.diagnostics.accepting()).toBe(false)
  const skipped = { ...client, installId: '00000000-0000-4000-8000-000000000002' }
  expect((await send('/api/diagnostics/reports', { client: skipped, reports })).status).toBe(204)
  expect((await send('/api/diagnostics/reports', '{"ignored":')).status).toBe(204)
  expect((await send('/api/diagnostics/usage', { client: skipped, days: [usageDay(2)] })).status).toBe(204)
  expect(db.greaderDatabase.prepare('SELECT count(*) AS total FROM diagnostics_usage').get()?.total).toBe(0)
  expect(db.greaderDatabase.prepare('SELECT count(*) AS total FROM diagnostics_reports').get()?.total).toBe(2)
})

it('expires diagnostic data through the retention job in a remote backend while intake is off', async () => {
  const now = Date.now()
  const dates = [91, 89].map(days => new Date(now - days * DAY).toISOString())
  expect((await send('/api/diagnostics/reports', { client, reports: dates.map(receivedAt => ({ ...reports[1], receivedAt })) })).status).toBe(202)
  expect((await send('/api/diagnostics/usage', { client, days: dates.map(date => ({ ...usageDay(2), day: date.slice(0, 10) })) })).status).toBe(202)
  db.diagnostics.setAccepting(false)
  const backend = freshRssIdentity('https://example.test', 'synthetic')
  db.bindBackend(backend)
  const retention = new RetentionService(db, backend)
  retention.wake()
  await retention.drain()
  await retention.stop()
  expect(db.greaderDatabase.prepare('SELECT received_at FROM diagnostics_reports').all()).toEqual([{ received_at: Date.parse(dates[1]) }])
  expect(db.greaderDatabase.prepare('SELECT day FROM diagnostics_usage').all()).toEqual([{ day: dates[1].slice(0, 10) }])
})

it('backs up v40 before migrating it and keeps existing settings', () => {
  db.setSyncValue('fixture', 'preserved')
  db.greaderDatabase.exec(`
    UPDATE readwise_sync SET retry_at = 123456 WHERE id = 1;
    DROP TABLE diagnostics_reports;
    DROP TABLE diagnostics_usage;
    PRAGMA user_version = ${READWISE_SYNC_VERSION};
  `)
  db.close()
  db = new PaperDatabase(databaseFile)
  expect(db.greaderDatabase.prepare('PRAGMA user_version').get()?.user_version).toBe(DATABASE_VERSION)
  expect(db.diagnostics.accepting()).toBe(true)
  expect(db.getSyncValue('fixture')).toBe('preserved')
  expect(db.greaderDatabase.prepare('SELECT retry_at FROM readwise_sync WHERE id = 1').get()?.retry_at).toBe(123456)
  const backup = new DatabaseSync(`${databaseFile}.before-diagnostics-v${DIAGNOSTICS_VERSION}`, { readOnly: true })
  try { expect(backup.prepare('PRAGMA user_version').get()?.user_version).toBe(READWISE_SYNC_VERSION) }
  finally { backup.close() }
})
