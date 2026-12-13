import { GREADER_ENDPOINTS } from '../src/server/greader-routes'
import { request as httpRequest } from 'node:http'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawn, type ChildProcess } from 'node:child_process'
import { setTimeout as delay } from 'node:timers/promises'
import ts from 'typescript'
import { DatabaseSync } from 'node:sqlite'
import { ingestFeed } from '../src/server/feed-ingestion'
import { GreaderAuth } from '../src/server/greader-auth'
import { defaultPolicy } from '../src/server/retention-store'
import { afterAll, beforeAll, expect, it } from 'vitest'
import { ABSOLUTE_MS, IDLE_MS } from '../src/server/auth-store'
import { PaperDatabase } from '../src/server/db'
import { routeAccess } from '../src/server/auth-routes'
import classifications from './fixtures/auth-route-classification.json'

// This inventory is intentionally separate from the gate. A new route or mount
// changes the snapshot and must be reviewed and classified explicitly.
const files = [
  ['src/server/web-access.ts', 'app', ''], ['src/server/source-routes.ts', 'app', ''], ['src/server/source-routes.ts', 'router', '/api/settings/source'],
  ['src/server/index.ts', 'app', ''], ['src/server/auth-routes.ts', 'router', '/api/auth'],
  ['src/server/webhook-routes.ts', 'router', '/api/settings/connections/webhooks'],
  ['src/server/readwise-sync-routes.ts', 'router', '/api/settings/readwise'],
  ['src/server/diagnostics-routes.ts', 'router', '/api/diagnostics'],
  ['src/server/diagnostics-routes.ts', 'settingsRouter', '/api/settings/diagnostics'],
  ['src/server/retention-routes.ts', 'router', '/api/retention'],
  ['src/server/subscription-tools-routes.ts', 'router', '/api/subscription-tools'],
  ['src/server/feed-check-routes.ts', 'router', '/api/feed-checks'], ['src/server/organization-routes.ts', 'router', '/api/organization'],
]
function inventory(extra = '') {
  const routes: string[] = []
  for (const [file, receiver, prefix] of files) {
    let inlineCount = 0
    const source = ts.createSourceFile(file, fs.readFileSync(file, 'utf8') + (receiver === 'app' ? extra : ''), ts.ScriptTarget.Latest, true)
    const middleware = new Set(['preventFraming', 'requireAllowedHost', 'requireSameOrigin', 'authGate', 'compression', 'express.json', 'express.urlencoded', 'json', 'privateResponse', 'diagnosticError'])
    const fail = (node: ts.Node): never => { throw new Error(`Unclassified Express declaration in ${file}: ${node.getText(source)}`) }
    const rootedAtReceiver = (node: ts.Node): boolean => {
      if (ts.isIdentifier(node)) return node.text === receiver
      if (ts.isCallExpression(node)) return rootedAtReceiver(node.expression)
      if (ts.isPropertyAccessExpression(node) || ts.isElementAccessExpression(node)) return rootedAtReceiver(node.expression)
      return false
    }
    const visit = (node: ts.Node) => {
      if (ts.isCallExpression(node) && rootedAtReceiver(node.expression)) {
        if (!ts.isPropertyAccessExpression(node.expression) || node.expression.expression.getText(source) !== receiver) fail(node)
        const expression = node.expression as ts.PropertyAccessExpression
        const method = expression.name.text, first = node.arguments[0]
        if (['set', 'disable', 'listen'].includes(method)) { ts.forEachChild(node, visit); return }
        if (!['get', 'post', 'patch', 'delete', 'put', 'head', 'options', 'all', 'use'].includes(method) || !first) fail(node)
        if (method === 'use' && !ts.isStringLiteral(first) && !ts.isArrayLiteralExpression(first)) {
          for (const arg of node.arguments) {
            // Inline middleware can answer requests, so each one is part of the snapshot.
            if (ts.isArrowFunction(arg) || ts.isFunctionExpression(arg)) { routes.push(`USE ${prefix}(inline ${++inlineCount})`); continue }
            const name = ts.isCallExpression(arg) ? arg.expression.getText(source) : arg.getText(source)
            if (name === 'greader.handler') routes.push('USE /api/greader.php')
            else if (name === 'express.static') routes.push('STATIC /*')
            else if (name === 'denySourceMaps') routes.push('USE *.map')
            else if (!middleware.has(name)) fail(arg)
          }
        } else {
          const args = ts.isArrayLiteralExpression(first) ? first.elements : [first]
          if (!args.length) fail(first)
          for (const arg of args) {
            if (!ts.isStringLiteral(arg)) fail(arg)
            const pathname = (arg as ts.StringLiteral).text
            routes.push(`${method.toUpperCase()} ${prefix}${pathname === '/' && prefix ? '' : pathname}`)
          }
        }
      }
      ts.forEachChild(node, visit)
    }
    visit(source)
  }
  for (const [endpoint, declaration] of Object.entries(GREADER_ENDPOINTS)) routes.push(`${declaration.method} /api/greader.php/reader/api/0/${endpoint}`)
  routes.push('POST /api/greader.php/accounts/ClientLogin', 'GET /api/greader.php/reader/api/0/stream/contents/:stream')
  return routes.sort()
}
const iconBytes = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNQSHAAAAFkAMH+ZHNfAAAAAElFTkSuQmCC', 'base64')
let directory: string, child: ChildProcess, base: string, iconUrl: string
beforeAll(async () => {
  directory = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-auth-gate-'))
  const db = new PaperDatabase(path.join(directory, 'paper.sqlite'))
  const backend = db.bindStandalone()
  const feed = db.saveLocalSubscription(backend.id, { url: 'https://example.test/rss', title: 'Retention fixture' })
  ingestFeed(db, { backendId: backend.id, subscriptionId: feed, endpointGeneration: 'fixture',
    requestUrl: 'https://example.test/rss', responseUrl: 'https://example.test/rss', fetchedAt: new Date().toISOString(),
    xml: '<rss version="2.0"><channel><title>Fixture</title><item><guid>old</guid><title>Old article</title><pubDate>2000-01-01T00:00:00Z</pubDate></item></channel></rss>' })
  const sql = new DatabaseSync(path.join(directory, 'paper.sqlite'))
  sql.exec('UPDATE entries SET first_seen_at = 1'); sql.close()
  const now = Date.now()
  const [attempt] = db.feedIcons.due(backend.id, now, 1)
  db.feedIcons.complete(backend.id, attempt, { bytes: iconBytes, extension: 'png' }, 'http://localhost', now)
  iconUrl = db.localNavigation().uncategorized[0].iconUrl
  await db.auth.setup(db.auth.setupCode(), 'owner', 'synthetic gate password')
  db.close()
  child = spawn(process.execPath, ['--import', 'tsx', 'src/server/index.ts'], { env: {
    PATH: process.env.PATH, HOME: directory, STATE_DIR: directory, PAPER_BACKEND: 'standalone', PORT: '0', HOST: '127.0.0.1', PUBLIC_URL: 'http://localhost', PAPER_SYNC_ENABLED: 'false', PAPER_AI_PROVIDER: 'none',
  }, stdio: ['ignore', 'pipe', 'pipe'] })
  let output = ''
  child.stdout!.on('data', chunk => { output += String(chunk) })
  child.stderr!.on('data', () => {})
  // The server logs its bound port for ephemeral test listeners.
  for (let i = 0; i < 200; i++) {
    const match = /Paper is listening on port (\d+)/.exec(output)
    if (match && match[1] !== '0') { base = `http://127.0.0.1:${match[1]}`; return }
    if (child.exitCode !== null) throw new Error('Synthetic Paper process exited before listening.')
    await delay(25)
  }
  throw new Error('Synthetic Paper process did not start.')
}, 15000)
afterAll(async () => {
  if (child?.exitCode === null) { child.kill('SIGTERM'); await new Promise<void>(resolve => child.once('exit', () => resolve())) }
  if (directory) fs.rmSync(directory, { recursive: true, force: true })
})
it('classifies every route and router mount in index.ts and every mounted router', () => {
  expect(inventory()).toEqual(Object.keys(classifications).sort())
  for (const [route, classification] of Object.entries(classifications)) {
    const [method, template] = route.split(' ')
    if (['USE', 'STATIC'].includes(method) || template === '*splat') continue
    const pathname = template.replace(':icon', 'a'.repeat(64) + '.png').replace(/:[^/]+/g, 'fixture')
    expect(routeAccess(method, pathname, true), route).toBe(classification)
  }
})
it('denies unauthenticated access to every protected API and page, including mounted routers', async () => {
  for (const [route, classification] of Object.entries(classifications)) {
    if (classification !== 'session' && classification !== 'session-or-bearer') continue
    let [method, pathname] = route.split(' ')
    if (['STATIC'].includes(method) || pathname.includes('(inline')) continue
    if (method === 'USE') method = 'GET'
    pathname = pathname.replace(/:[^/]+/g, 'fixture').replace('*splat', '/feeds/1/fixture')
    const response = await fetch(base + pathname, { method, redirect: 'manual', headers: { 'Content-Type': 'application/json' }, body: ['POST', 'PATCH', 'PUT'].includes(method) ? '{}' : undefined })
    expect(response.status, route).toBe(pathname.startsWith('/api') || !['GET', 'HEAD'].includes(method) ? 401 : 303)
  }
})

it('accepts Paper app tokens on native API routes and preserves cookie-only management', async () => {
  const db = new PaperDatabase(path.join(directory, 'paper.sqlite'))
  const session = db.auth.newSession('', 'Native access fixture')
  let paperId = '', readerId = ''
  try {
    const cookie = 'paper_session=' + session
    const created = await fetch(base + '/api/auth/apps', { method: 'POST', headers: { cookie, 'Content-Type': 'application/json' },
      body: JSON.stringify({ scope: 'paper-app', name: 'Paper fixture' }) })
    expect(created.status).toBe(200)
    const { id, token } = await created.json()
    paperId = id
    const reader = await db.auth.createApp('Reader fixture', session)
    readerId = reader.id
    expect((await fetch(base + '/api/navigation', { headers: { Authorization: 'Bearer ' + reader.password } })).status).toBe(401)
    expect((await fetch(base + '/api/push/devices', { headers: { Authorization: 'Bearer ' + reader.password } })).status).toBe(401)
    const headers = { Authorization: 'bEaReR ' + token, 'Content-Type': 'application/json' }
    const navigation = await fetch(base + '/api/navigation', { headers })
    expect(navigation.status).toBe(200)
    expect(navigation.headers.get('cache-control')).toBe('private, no-cache')
    expect((await fetch(base + '/API/SETTINGS/READING/', { headers })).status).toBe(200)
    expect(await (await fetch(base + '/api/push/devices', { headers: { cookie } })).json()).toEqual({ devices: [] })
    expect(await (await fetch(base + '/api/status', { headers })).json()).toMatchObject({ features: { diagnostics: true } })
    for (const [pathname, field] of [['/api/diagnostics/reports', 'reports'], ['/api/diagnostics/usage', 'days']]) {
      const client = { platform: 'ipados', appVersion: '0.1.3', build: '10502', os: '26.2', model: 'iPad16,1',
        installId: '00000000-0000-4000-8000-000000000001' }
      expect((await fetch(base + pathname, { method: 'POST', headers, body: JSON.stringify({ client, [field]: [] }) })).status).toBe(202)
    }
    expect((await fetch(base + '/api/settings/diagnostics', { method: 'PUT', headers,
      body: JSON.stringify({ acceptAppDiagnostics: false }) })).status).toBe(401)
    expect((await fetch(base + '/api/discussion/stop', { method: 'POST', headers, body: '{}' })).status).toBe(200)
    expect((await fetch(base + '/api/discussion/stop', { method: 'POST', headers: { ...headers, Origin: 'https://other.example.test' }, body: '{}' })).status).toBe(403)
    for (const pathname of ['/api/auth/access', '/API/AUTH/ACCESS/', '/api/settings/connections', '/api/settings/ai/activity',
      '/api/settings/source', '/api/settings/diagnostics', '/api/feed-overrides/fixture']) {
      expect((await fetch(base + pathname, { headers })).status, pathname).toBe(401)
    }
    expect((await fetch(base + '/api/internal/briefings/generate', { method: 'POST', headers, body: '{}' })).status).toBe(401)
    expect((await fetch(base + '/api/auth/sessions/fixture', { method: 'DELETE', headers })).status).toBe(401)
    const status = await fetch(base + '/api/auth/status', { headers })
    expect(status.status).toBe(200)
    expect(await status.json()).toMatchObject({ enabled: true, authenticated: false })
    expect((await fetch(base + '/feeds/1/fixture', { headers, redirect: 'manual' })).status).toBe(303)
    expect((await fetch(base + '/authorize?request=fixture', { headers, redirect: 'manual' })).status).toBe(303)
    const access = await (await fetch(base + '/api/auth/access', { headers: { cookie, ...headers } })).json()
    expect(access.apps).toContainEqual(expect.objectContaining({ id, scope: 'paper-app', used: expect.any(Number) }))
    expect(JSON.stringify(access)).not.toContain(token)
  } finally {
    db.auth.logout(session)
    db.auth.revokeApp(paperId)
    db.auth.revokeApp(readerId)
    db.close()
  }
})
it('leaves only health, login assets and exact self-authenticating routes outside the gate', async () => {
  expect((await fetch(base + '/health')).status).toBe(200)
  expect((await fetch(base + '/api/auth/status')).status).toBe(200)
  expect((await fetch(base + '/api/internal/briefings/generate', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' })).status).toBe(401)
  for (const method of ['GET', 'POST']) {
    const response = await fetch(base + '/briefings/fixture/confirm', { method, body: method === 'POST' ? '' : undefined })
    expect(response.status).toBe(404)
    expect(response.headers.get('cache-control')).toBe('no-store')
  }
  expect((await fetch(base + '/api/internal/briefings/fixture/extra', { method: 'POST' })).status).toBe(401)
  expect((await fetch(base + '/api/new-unclassified-endpoint')).status).toBe(401)
  expect((await fetch(base + '/_offline/articles/private', { redirect: 'manual' })).status).toBe(303)
})

it('returns safe errors for malformed JSON, missing bodies and unexpected failures', async () => {
  const db = new PaperDatabase(path.join(directory, 'paper.sqlite'))
  const token = db.auth.newSession('', 'HTTP errors fixture')
  try {
    const headers = { cookie: `paper_session=${token}`, 'Content-Type': 'application/json' }
    const malformed = await fetch(base + '/api/views/count', { method: 'POST', headers, body: '{invalid' })
    expect(malformed.status).toBe(400)
    expect(await malformed.json()).toEqual({ error: 'Invalid JSON body.' })
    for (const route of ['/api/views/count', '/api/rules']) {
      const missing = await fetch(base + route, { method: 'POST', headers })
      expect(missing.status).toBe(400)
      expect(await missing.json()).toEqual({ error: 'Enter a search query.' })
    }
    const failure = await fetch(base + '/api/x/media?url=invalid', { headers })
    expect(failure.status).toBe(500)
    expect(await failure.json()).toEqual({ error: 'Internal server error.' })
  } finally { db.auth.logout(token); db.close() }
})
it('serves only canonical standalone icon URLs without an owner session', async () => {
  const pathname = new URL(iconUrl).pathname
  for (const method of ['GET', 'HEAD']) {
    const response = await fetch(base + pathname, { method, headers: { 'Sec-Fetch-Site': 'cross-site' } })
    expect(response.status).toBe(200)
    expect(response.headers.get('content-type')).toBe('image/png')
    expect(response.headers.get('x-content-type-options')).toBe('nosniff')
    expect(response.headers.get('content-security-policy')).toBe("default-src 'none'; sandbox, frame-ancestors 'none'")
    expect(response.headers.get('cache-control')).toBe('public, max-age=31536000, immutable')
    expect(Buffer.from(await response.arrayBuffer())).toEqual(method === 'GET' ? iconBytes : Buffer.alloc(0))
  }
  expect(routeAccess('GET', pathname)).toBe('session')
  const status = await new Promise(resolve => {
    const request = httpRequest(base + pathname, { headers: { Host: 'other.example.test' } }, response => {
      response.resume()
      resolve(response.statusCode)
    })
    request.end()
  })
  expect(status).toBe(421)
  for (const missing of [pathname.replace(/png$/, 'gif'), '/feed-icons/' + 'b'.repeat(64) + '.png']) {
    const response = await fetch(base + missing, { redirect: 'manual' })
    expect(response.status).toBe(404)
    expect(response.headers.get('cache-control')).toBe('no-store')
    expect(await response.text()).toBe('')
  }
  for (const unrelated of [pathname + '/', pathname.toUpperCase(), pathname.replace('.png', '.svg'),
    pathname.replace('/feed-icons/', '/feed-icons/%61'), '/feed-icons', '/feed-icons/private']) {
    expect((await fetch(base + unrelated, { redirect: 'manual' })).status, unrelated).toBe(303)
  }
  expect((await fetch(base + pathname, { method: 'POST' })).status).toBe(401)
  expect((await fetch(base + pathname, { method: 'POST', headers: { Origin: 'https://other.example.test' } })).status).toBe(403)
})

it('returns the same absolute icon URL to Reader API clients', async () => {
  const db = new PaperDatabase(path.join(directory, 'paper.sqlite'))
  const owner = db.auth.newSession('', 'Reader fixture')
  try {
    const reader = new GreaderAuth(db.greaderDatabase, db.auth, true, 'http://localhost')
    const app = await db.auth.createApp('Fixture', owner)
    reader.configure(true, 'owner')
    const root = base + '/api/greader.php'
    const paper = await db.auth.createApp('Paper fixture', owner, { scope: 'paper-app' })
    expect((await fetch(root + '/reader/api/0/token', { headers: { Authorization: 'Bearer ' + paper.password } })).status).toBe(401)
    db.auth.revokeApp(paper.id)
    const login = await fetch(root + '/accounts/ClientLogin', { method: 'POST',
      body: new URLSearchParams({ Email: 'owner', Passwd: app.password }) })
    expect(login.status).toBe(200)
    const token = /^Auth=(.+)$/m.exec(await login.text())![1]
    const subscriptions = await fetch(root + '/reader/api/0/subscription/list', { headers: { Authorization: `GoogleLogin auth=${token}` } })
    expect(subscriptions.status).toBe(200)
    expect((await subscriptions.json()).subscriptions[0].iconUrl).toBe(iconUrl)
    db.auth.revokeApp(app.id)
    reader.configure(false, 'owner')
  } finally { db.auth.logout(owner); db.close() }
})

it('delivers retention invalidations through an authenticated stream and closes it after CLI revocation', async () => {
  const login = await fetch(base + '/api/auth/login', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ username: 'owner', password: 'synthetic gate password' }) })
  const cookie = login.headers.getSetCookie()[0].split(';')[0]
  const stream = await fetch(base + '/api/events', { headers: { cookie }, signal: AbortSignal.timeout(5000) })
  expect(stream.headers.get('cache-control')).toContain('no-store')
  const reader = stream.body!.getReader(); expect((await reader.read()).done).toBe(false)
  const saved = await fetch(base + '/api/retention', { method: 'POST', headers: { cookie, 'Content-Type': 'application/json' },
    body: JSON.stringify({ policy: { ...defaultPolicy(), autoReadDays: 1 }, revision: 0 }) })
  expect(saved.status).toBe(200)
  const update = await reader.read()
  expect(update.done).toBe(false)
  expect(new TextDecoder().decode(update.value)).toContain('event: state')
  const db = new PaperDatabase(path.join(directory, 'paper.sqlite'))
  expect(db.retention.lastRun()?.marked).toBe(1)
  try { await db.auth.recover('revoke-all') } finally { db.close() }
  expect((await reader.read()).done).toBe(true)
})

it.each([
  "app.route('/unclassified').get(handler)",
  'app.use(router)',
  'app.get(/^\\/unclassified$/, handler)',
  "app.get('/unclassified', handler)",
  "app['post']('/unclassified', handler)",
  "app.use((_req, res) => res.json({ private: true }))",
])('rejects an unclassified declaration: %s', declaration => {
  expect(() => expect(inventory(declaration)).toEqual(Object.keys(classifications).sort())).toThrow()
})

const streamAliases = ['/api/events', '/api/events/', '/API/EVENTS', '/API/EVENTS/',
  '/api/discussion/events', '/api/discussion/events/', '/API/DISCUSSION/EVENTS', '/API/DISCUSSION/EVENTS/']
it.each(['single app', 'all apps', 'recovery'])('closes Bearer SSE streams after revoking %s', async action => {
  const db = new PaperDatabase(path.join(directory, 'paper.sqlite'))
  const session = db.auth.newSession('', 'Native stream fixture')
  const { id, password } = await db.auth.createApp('Paper stream', session, { scope: 'paper-app' })
  const headers = { Authorization: 'Bearer ' + password }
  const controller = new AbortController()
  try {
    const readers = await Promise.all(streamAliases.map(async route => {
      const response = await fetch(base + route, { headers, signal: controller.signal })
      expect(response.status, route).toBe(200)
      expect(response.headers.get('cache-control')).toContain('no-store')
      const reader = response.body!.getReader()
      expect((await reader.read()).done).toBe(false)
      return reader
    }))
    if (action === 'recovery') await db.auth.recover('revoke-all')
    else {
      const route = '/api/auth/apps' + (action === 'single app' ? '/' + id : '')
      expect((await fetch(base + route, { method: 'DELETE', headers: { cookie: 'paper_session=' + session } })).status).toBe(200)
    }
    const timeout = setTimeout(() => controller.abort(), 2500)
    try { await Promise.all(readers.map(async reader => expect((await reader.read()).done).toBe(true))) }
    finally { clearTimeout(timeout) }
    expect((await fetch(base + '/api/navigation', { headers })).status).toBe(401)
  } finally { controller.abort(); db.auth.logout(session); db.auth.revokeApp(id); db.close() }
})

it.each(['setup', 'logout', 'sign-out-others', 'reset-password', 'remove-passkeys', 'revoke-all', 'disable', 'idle expiry', 'absolute expiry'])(
  'closes every SSE alias after %s', async action => {
    const db = new PaperDatabase(path.join(directory, 'paper.sqlite'))
    const controllers: AbortController[] = []
    try {
      await db.auth.recover('disable')
      if (action !== 'setup') await db.auth.setup(db.auth.setupCode(), 'owner', 'synthetic gate password')
      const token = action === 'setup' ? '' : db.auth.newSession('', 'stream browser')
      const other = action === 'sign-out-others' ? db.auth.newSession('', 'retained browser') : ''
      const readers = await Promise.all(streamAliases.map(async alias => {
        const controller = new AbortController(); controllers.push(controller)
        const response = await fetch(base + alias, { headers: { cookie: `paper_session=${token}` }, signal: controller.signal })
        expect(response.status, alias).toBe(200)
        const reader = response.body!.getReader()
        expect((await reader.read()).done, alias).toBe(false)
        return reader
      }))
      if (action === 'setup') await db.auth.setup(db.auth.setupCode(), 'owner', 'synthetic gate password')
      else if (action === 'logout' || action === 'sign-out-others') {
        const route = action === 'logout' ? '/logout' : '/sessions/sign-out-others'
        expect((await fetch(base + '/api/auth' + route, { method: 'POST', headers: { cookie: `paper_session=${other || token}` } })).status).toBe(200)
        if (other) expect(db.auth.session(other)).toBeDefined()
      } else if (action.endsWith('expiry')) {
        const raw = new DatabaseSync(path.join(directory, 'paper.sqlite'))
        try { raw.prepare(`UPDATE auth_sessions SET ${action === 'idle expiry' ? 'seen' : 'created'} = ?`).run(Date.now() - (action === 'idle expiry' ? IDLE_MS : ABSOLUTE_MS)) } finally { raw.close() }
      } else {
        const recovery = spawn(process.execPath, ['--import', 'tsx', 'src/server/auth-cli.ts', action], { env: { PATH: process.env.PATH, STATE_DIR: directory }, stdio: ['pipe', 'ignore', 'ignore'] })
        recovery.stdin!.end(action === 'reset-password' ? 'synthetic replacement password\n' : '')
        expect(await new Promise(resolve => recovery.once('exit', resolve))).toBe(0)
      }
      await Promise.all(readers.map(async (reader, i) => {
        const timeout = setTimeout(() => controllers[i].abort(), 2500)
        try { expect((await reader.read()).done, streamAliases[i]).toBe(true) } finally { clearTimeout(timeout) }
      }))
    } finally { controllers.forEach(controller => controller.abort()); db.close() }
  }, 15000)

it('keeps Reader authentication within the exact path boundary', () => {
  for (const p of ['/api/greader.php', '/api/greader.php/', '/api/greader.php/reader/api/0/token', '/api/greader.php/reader/api/0/stream/contents/user%2F-%2Flabel%2FA%2FB', '/API/GREADER.PHP', '/Api/Greader.php/reader/api/0/token']) expect(routeAccess('GET', p)).toBe('app')
  for (const p of ['/api/greader.phpx', '/api/greader.php%2freader']) expect(routeAccess('GET', p)).toBe('session-or-bearer')
  for (const p of ['/api/greader.php/../', '/api/greader.php/%2e%2e/api']) expect(routeAccess('GET', p)).toBe('session')
})
