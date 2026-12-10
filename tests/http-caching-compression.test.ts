import express, { type Response } from 'express'
import { once } from 'node:events'
import fs from 'node:fs'
import { get, type Server } from 'node:http'
import os from 'node:os'
import path from 'node:path'
import { brotliDecompressSync, gunzipSync, gzipSync } from 'node:zlib'
import { afterAll, beforeAll, expect, it } from 'vitest'
import { AuthConnections } from '../src/server/auth-connections.js'
import { PaperDatabase } from '../src/server/db.js'
import { serveClient, webAccess } from '../src/server/web-access.js'

const asset = 'const fixture = "' + 'x'.repeat(2048) + '"\n'
const payload = { data: 'é'.repeat(512) }
let server: Server, db: PaperDatabase, directory: string, base: string, cookie: string

beforeAll(async () => {
  directory = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-http-'))
  const dist = path.join(directory, 'dist')
  fs.mkdirSync(path.join(dist, 'assets'), { recursive: true })
  for (const [file, contents] of Object.entries({
    'assets/app-hash.js': asset, 'assets/app-hash.js.map': '{}', 'assets/font-hash.woff2': 'font',
    'favicon.svg': '<svg/>', 'sw.js': 'self.skipWaiting()', 'offline-assets.json': '[]', 'index.html': '<p>Paper</p>',
  })) fs.writeFileSync(path.join(dist, file), contents)
  db = new PaperDatabase(':memory:')
  await db.auth.setup(db.auth.setupCode(), 'owner', 'synthetic HTTP fixture password')
  cookie = `paper_session=${db.auth.newSession('', 'HTTP fixture')}`
  const app = express()
  webAccess(app, 'http://localhost', db.auth, new AuthConnections(db.auth))
  app.get('/api/large', (_request, response) => response.vary('Origin').json(payload))
  app.get('/api/small', (_request, response) => response.json({ data: 'small' }))
  app.get('/api/encoded', (_request, response) => response.type('application/json').set('Content-Encoding', 'gzip').send(gzipSync(JSON.stringify(payload))))
  app.get('/api/short-text', (_request, response) => { response.type('text/plain').write('short'); response.end(' text') })
  app.get('/api/text', (_request, response: Response & { flush?: () => void }) => {
    response.type('text/plain').write(asset.slice(0, 512))
    response.write(asset.slice(512, 1024))
    response.flush?.()
    setImmediate(() => response.end(asset.slice(1024)))
  })
  app.get('/api/events', (_request, response) => {
    response.type('text/event-stream')
    response.flushHeaders()
    response.write(`data: ${asset}\n`)
  })
  const cwd = process.cwd()
  try { process.chdir(directory); serveClient(app) } finally { process.chdir(cwd) }
  server = app.listen(0, '127.0.0.1')
  await once(server, 'listening')
  base = `http://127.0.0.1:${(server.address() as { port: number }).port}`
})

afterAll(async () => {
  if (server) { server.closeAllConnections(); await new Promise<void>(resolve => server.close(() => resolve())) }
  db?.close()
  if (directory) fs.rmSync(directory, { recursive: true })
})

async function request(route: string, headers: Record<string, string> = {}) {
  const [response] = await once(get(base + route, { headers }), 'response')
  const chunks: Buffer[] = []
  for await (const chunk of response) chunks.push(chunk)
  return { headers: response.headers, status: response.statusCode, body: Buffer.concat(chunks) }
}

it('keeps login assets cacheable, revalidates the shell and denies production maps', async () => {
  const bundle = await request('/assets/app-hash.js', { 'Accept-Encoding': 'gzip' })
  expect(bundle.status).toBe(200)
  expect(bundle.headers['cache-control']).toBe('public, max-age=31536000, immutable')
  expect(bundle.headers['content-encoding']).toBe('gzip')
  expect(gunzipSync(bundle.body).toString()).toBe(asset)
  const cached = await request('/assets/app-hash.js', { 'If-None-Match': bundle.headers.etag })
  expect(cached.status).toBe(304)
  expect(cached.headers.vary).toBe('Accept-Encoding')
  expect(cached.body).toHaveLength(0)
  expect((await request('/assets/font-hash.woff2')).headers['cache-control']).toBe('public, max-age=31536000, immutable')
  expect((await request('/favicon.svg')).headers['cache-control']).toBe('public, max-age=3600')
  for (const route of ['/sw.js', '/offline-assets.json', '/login', '/index.html', '/feeds/1/example']) {
    const response = await request(route, ['/index.html', '/feeds/1/example'].includes(route) ? { cookie } : {})
    expect(response.status, route).toBe(200)
    expect(response.headers['cache-control'], route).toBe('no-cache')
  }
  for (const name of ['app-hash.js.map', 'app-hash.js%2emap']) {
    expect((await request(`/assets/${name}`, { cookie })).status).toBe(404)
  }
  const partial = await request('/assets/app-hash.js', { 'Accept-Encoding': 'gzip', Range: 'bytes=0-1023' })
  expect(partial.status).toBe(206)
  expect(partial.headers['content-encoding']).toBeUndefined()
  expect(partial.body.toString()).toBe(asset.slice(0, 1024))
})

it.each([
  ['br, gzip', 'br', brotliDecompressSync],
  ['br;q=0, gzip', 'gzip', gunzipSync],
  ['gzip;q=1, br;q=0.5', 'gzip', gunzipSync],
  ['br;q=0, gzip;q=0', undefined, (body: Buffer) => body],
] as const)('negotiates %s and preserves Vary and no-store for private JSON', async (accept, encoding, decode) => {
  const result = await request('/api/large', { cookie, 'Accept-Encoding': accept })
  expect(result.headers['content-encoding']).toBe(encoding)
  expect(result.headers['cache-control']).toBe('no-store')
  expect(result.headers.vary).toBe('Origin, Accept-Encoding')
  if (encoding) expect(result.headers['content-length']).toBeUndefined()
  expect(JSON.parse(decode(result.body).toString())).toEqual(payload)
})

it('skips small and encoded responses and flushes compressed text streams', async () => {
  const headers = { cookie, 'Accept-Encoding': 'br, gzip' }
  const small = await request('/api/small', headers)
  expect(small.headers['content-encoding']).toBeUndefined()
  expect(small.headers.vary).toBe('Accept-Encoding')
  const encoded = await request('/api/encoded', headers)
  expect(encoded.headers['content-encoding']).toBe('gzip')
  expect(gunzipSync(encoded.body).toString()).toBe(JSON.stringify(payload))
  const short = await request('/api/short-text', headers)
  expect(short.headers['content-encoding']).toBeUndefined()
  expect(short.headers.vary).toBe('Accept-Encoding')
  expect(short.body.toString()).toBe('short text')
  const stream = await request('/api/text', headers)
  expect(stream.headers['content-encoding']).toBe('br')
  expect(brotliDecompressSync(stream.body).toString()).toBe(asset)
})

it('delivers SSE data without compression while the response stays open', async () => {
  const response = await fetch(base + '/api/events', { headers: { cookie, 'Accept-Encoding': 'br, gzip' }, signal: AbortSignal.timeout(2000) })
  expect(response.headers.get('content-encoding')).toBeNull()
  const reader = response.body!.getReader()
  expect(new TextDecoder().decode((await reader.read()).value)).toBe(`data: ${asset}\n`)
  await reader.cancel()
})
