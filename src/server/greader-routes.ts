import { labelName, LABEL } from './greader-labels.js'
import { OPML_LIMITS, SubscriptionInputError } from './opml.js'
import type { Request, Response, NextFunction } from 'express'
import type { PaperDatabase } from './db.js'
import { AuthError } from './auth-store.js'
import { GreaderAuth, ReaderError, assertReaderCredential, equal, greaderPath } from './greader-auth.js'
import { GreaderLimits } from './greader-limits.js'
import { arrivalCutoff, resolveMarkReadStream } from './greader-mark-read.js'
import { GreaderPool } from './greader-pool.js'
import { GreaderOrganization, organizationSources } from './greader-organization.js'
import { itemNumber, resolveStream, READING, STATE, type Query } from './greader-query.js'
import type { LocalStateService } from './local-state.js'
import type { AuthConnections } from './auth-connections.js'
import type { DiscoveryTransport } from './feed-discovery.js'

export const GREADER_ENDPOINTS: Record<string, { method: string; fields: string[] }> = {
  token: { method: 'GET', fields: [] }, 'user-info': { method: 'GET', fields: [] },
  'subscription/list': { method: 'GET', fields: [] }, 'tag/list': { method: 'GET', fields: [] }, 'unread-count': { method: 'GET', fields: ['all'] },
  'stream/items/ids': { method: 'GET', fields: ['s', 'n', 'c', 'ot', 'nt', 'it', 'xt', 'r'] },
  'stream/contents': { method: 'GET', fields: ['s', 'n', 'c', 'ot', 'nt', 'it', 'xt', 'r'] },
  'stream/items/contents': { method: 'POST', fields: ['i', 'T', 'r'] },
  'edit-tag': { method: 'POST', fields: ['i', 'a', 'r', 'T'] },
  'mark-all-as-read': { method: 'POST', fields: ['s', 'ts', 'T'] },
  'subscription/import': { method: 'POST', fields: ['T'] },
  'subscription/quickadd': { method: 'POST', fields: ['quickadd', 'T'] },
  'subscription/edit': { method: 'POST', fields: ['s', 'ac', 't', 'a', 'r', 'T'] },
  'rename-tag': { method: 'POST', fields: ['s', 'dest', 'T'] }, 'disable-tag': { method: 'POST', fields: ['s', 'T'] },
}
async function readBody(req: Request, cap: number) {
  if (Number(req.header('content-length')) > cap) throw new ReaderError('Request is too large.', 413)
  const chunks: Buffer[] = []; let length = 0
  const timer = setTimeout(() => req.destroy(), 15_000)
  try { for await (const chunk of req) { length += chunk.length; if (length > cap) throw new ReaderError('Request is too large.', 413); chunks.push(chunk) } }
  finally { clearTimeout(timer) }
  return Buffer.concat(chunks).toString('utf8')
}
async function params(req: Request, login: boolean, rawBody: boolean) {
  const query = new URL(req.originalUrl, 'http://localhost').searchParams
  if (req.originalUrl.length > 262144 || query.size > 4096) throw new ReaderError('Request is too large.', 413)
  if (login && query.size) throw new ReaderError('Login parameters belong in the request body.')
  if (req.method !== 'POST' || rawBody) return query
  if (!/^application\/x-www-form-urlencoded(?:;|$)/i.test(req.header('content-type') || '')) throw new ReaderError('Use form encoding.')
  const cap = login ? 8192 : 262144
  const body = new URLSearchParams(await readBody(req, cap))
  if (body.size + query.size > 4096) throw new ReaderError('Too many fields.', 413)
  for (const key of new Set(body.keys())) {
    if (query.has(key) && JSON.stringify(query.getAll(key)) !== JSON.stringify(body.getAll(key))) throw new ReaderError('Conflicting parameters.')
    query.delete(key)
  }
  for (const [key, value] of body) query.append(key, value)
  return query
}
function sendJson(res: Response, body: string, limit: number) {
  if (Buffer.byteLength(body) > limit) throw new ReaderError('Response is too large.', 413)
  res.type('json').send(body)
}
function sendContents(res: Response, id: string, items: string, continuation?: string) {
  const header = JSON.stringify({ id, updated: Math.floor(Date.now() / 1000), continuation })
  sendJson(res, `${header.slice(0, -1)},"items":${items}}`, 20 * 1024 * 1024)
}
function integer(value: string | null, fallback = 0) {
  if (value === null) return fallback
  if (!/^\d+$/.test(value) || !Number.isSafeInteger(Number(value)) || Number(value) > Number.MAX_SAFE_INTEGER / 1000) throw new ReaderError('Invalid integer.')
  return Number(value)
}
export function greaderRoutes(db: PaperDatabase, auth: GreaderAuth, backend: string, state: LocalStateService | undefined, connections: AuthConnections, transport: DiscoveryTransport) {
  const reads = new GreaderPool(), writer = new GreaderPool(new URL('./greader-bulk.js', import.meta.url), 1, 4, 15_000)
  const organization = new GreaderOrganization(db, backend, transport), limits = new GreaderLimits()
  let checkpointPending = false
  const maintenance = new AbortController()
  const checkpoint = () => {
    if (checkpointPending || maintenance.signal.aborted) return
    checkpointPending = true
    void writer.run({ path: db.searchDatabasePath, kind: 'checkpoint' }, maintenance.signal).catch(() => {}).finally(() => { checkpointPending = false })
  }
  db.setCheckpointHandler(checkpoint)
  db.greaderDatabase.exec('PRAGMA busy_timeout = 250; PRAGMA wal_autocheckpoint = 0')
  const checkpointTimer = setInterval(() => db.checkpointWalIfLarge(), 60000)
  checkpointTimer.unref()
  let discoveries = 0
  let countsCache: { key: string; expires: number; body: string } | undefined
  const cacheKey = (articleLabels: boolean) => JSON.stringify([articleLabels, db.greaderDatabase.prepare('PRAGMA data_version').get(), db.greaderDatabase.prepare('SELECT total_changes() AS n').get()])
  const handler = async (req: Request, res: Response, next: NextFunction) => {
    if (!greaderPath(req.path)) return next()
    res.set('Cache-Control', 'no-store').set('Date', new Date().toUTCString())
    const abort = new AbortController(); res.once('close', () => abort.abort())
    try {
      if (!auth.enabled()) throw new ReaderError(auth.standalone ? 'Not found.' : 'Paper serves the Reader API in standalone mode only. Connect your app directly to your feed server.', 404)
      if ((req.header('origin') && req.header('origin') !== new URL(auth.publicUrl).origin) || req.header('sec-fetch-site') === 'cross-site') throw new ReaderError('Cross-site requests are not allowed.', 403)
      const path = req.path.slice('/api/greader.php'.length)
      const login = path === '/accounts/ClientLogin'
      let endpoint = path.startsWith('/reader/api/0/') ? path.slice(14) : ''
      let pathStream = ''
      if (endpoint.startsWith('stream/contents/')) {
        try { pathStream = decodeURIComponent(endpoint.slice(16)) } catch { throw new ReaderError('Invalid stream encoding.') }
        endpoint = 'stream/contents'
      }
      if (login ? req.method !== 'POST' : !GREADER_ENDPOINTS[endpoint] || GREADER_ENDPOINTS[endpoint].method !== req.method) throw new ReaderError('Not found.', 404)
      const p = await params(req, login, endpoint === 'subscription/import')
      const allowed = login ? ['Email', 'Passwd', 'output', 'client', 'accountType', 'service'] : [...GREADER_ENDPOINTS[endpoint].fields, 'output', 'client', 'ck']
      for (const key of p.keys()) if (!allowed.includes(key)) throw new ReaderError('Unsupported parameter.')
      const repeated = endpoint === 'edit-tag' ? ['i', 'a', 'r'] : endpoint === 'subscription/edit' ? ['s', 'a', 'r'] : endpoint === 'disable-tag' ? ['s'] : endpoint === 'stream/items/contents' ? ['i'] : ['stream/items/ids', 'stream/contents'].includes(endpoint) ? ['it', 'xt'] : []
      for (const key of new Set(p.keys())) if (!repeated.includes(key) && p.getAll(key).length !== 1) throw new ReaderError('Duplicate parameter.')
      if (login) {
        const app = await db.auth.checkApp(p.get('Email') || '', p.get('Passwd') || '', req.ip || '', String(auth.settings().username))
        if (!auth.enabled()) throw new ReaderError('Not found.', 404)
        const token = auth.token(app, 'auth')
        if (!connections.register('', res, () => { try { auth.authenticate(`GoogleLogin auth=${token}`); return true } catch { return false } })) return
        res.type('text/plain').send(`SID=${token}\nLSID=null\nAuth=${token}\n`); return
      }
      const header = req.header('authorization') || '', app = auth.authenticate(header)
      if (!connections.register('', res, () => { try { auth.authenticate(header); return true } catch { return false } })) return
      const authorize = () => { abort.signal.throwIfAborted(); assertReaderCredential(db.greaderDatabase, app) }
      const mutation = req.method === 'POST' && endpoint !== 'stream/items/contents'
      const xmlImport = endpoint === 'subscription/import' && req.is(['text/xml', 'application/xml', 'application/*+xml', 'text/x-opml'])
      const reederToken = endpoint === 'mark-all-as-read' && p.get('T') === 'x'
      if (((mutation && !xmlImport) || p.has('T')) && !reederToken && !equal((p.get('T') || '').replace(/\r?\n$/, ''), auth.token(app, 'T'))) { res.set('X-Reader-Google-Bad-Token', 'true'); throw new ReaderError('Invalid token.', 403) }
      if (p.has('output') && p.get('output') !== 'json') throw new ReaderError('Only JSON is supported.')
      if (['subscription/edit', 'rename-tag', 'disable-tag'].includes(endpoint)) organizationSources(p)
      const markRead = endpoint === 'mark-all-as-read' ? {
        stream: resolveMarkReadStream(db.greaderDatabase, p.get('s') || '', app.articleLabels),
        cutoff: arrivalCutoff(p.get('ts')),
      } : undefined
      await limits.acquire(app.id, mutation, abort.signal)
      authorize()
      // Read You and Capy send this body back verbatim, newline included.
      if (endpoint === 'token') { res.type('text/plain').send(`${auth.token(app, 'T')}\n`); return }
      if (endpoint === 'user-info') { res.json({ userId: 'paper', userName: String(auth.settings().username), userProfileId: 'paper', userEmail: '' }); return }
      const sql = db.greaderDatabase
      const { articleLabels } = app
      if (['stream/items/contents', 'edit-tag'].includes(endpoint)) {
        const ids = [...new Set(p.getAll('i').map(value => String(itemNumber(value))))]
        if (!ids.length || ids.length > (mutation ? 1000 : 250)) throw new ReaderError('Invalid item batch size.', 413)
        if (!mutation) {
          const r = p.get('r') || 'd'; if (!['d', 'n', 'o'].includes(r)) throw new ReaderError('Invalid order.')
          const body = await reads.run({ path: db.searchDatabasePath, kind: 'contents', backend, articleLabels, ids, order: r === 'o' ? 'ASC' : 'DESC' }, abort.signal, true)
          sendContents(res, READING, body); return
        }
        const fields: { read?: boolean; starred?: boolean } = {}
        const labels = new Map<string, boolean>()
        for (const [key, value] of p) if (key === 'a' || key === 'r') {
          const tag = value.replace(/^user\/paper\//, 'user/-/')
          if (articleLabels && tag.startsWith(LABEL)) {
            const name = labelName(tag), set = key === 'a'
            if (labels.has(name) && labels.get(name) !== set) throw new ReaderError('Conflicting label changes.')
            labels.set(name, set)
            continue
          }
          if (![`${STATE}read`, `${STATE}starred`].includes(tag)) throw new ReaderError('Unknown article state.')
          const field = tag === `${STATE}read` ? 'read' : 'starred', set = key === 'a'
          if (fields[field] !== undefined && fields[field] !== set) throw new ReaderError('Conflicting state changes.')
          fields[field] = set
        }
        if (!Object.keys(fields).length && !labels.size) throw new ReaderError('Supply a state or label change.')
        if (labels.size * ids.length > 4096) throw new ReaderError('Too many article label changes.', 413)
        state!.editReaderNumbers(ids.map(BigInt), fields, authorize, labels)
      } else if (markRead) {
        const changed = await writer.run({ kind: 'mark-read', path: db.searchDatabasePath, backend,
          ...markRead,
          app: { id: app.id, generation: app.generation, globalGeneration: app.globalGeneration } }, abort.signal)
        if (Number(changed)) state?.invalidate()
        db.checkpointWalIfLarge()
      } else if (['stream/items/ids', 'stream/contents'].includes(endpoint)) {
        if (p.getAll('s').length > 1 || p.getAll('r').length > 1) throw new ReaderError('Supply one stream and order.')
        const streamName = pathStream || p.get('s') || ''
        const order = p.get('r') || 'd', n = integer(p.get('n'), 20)
        if (!['d', 'n', 'o'].includes(order) || n < 1 || n > 10000 || p.getAll('it').length + p.getAll('xt').length > 16) throw new ReaderError('Invalid stream parameters.')
        const raw = { s: streamName, it: p.getAll('it').sort(), xt: p.getAll('xt').sort(), ot: integer(p.get('ot')), nt: integer(p.get('nt')), order }
        const binding = auth.sign('cursor-request', JSON.stringify(raw))
        let q: Query
        if (p.has('c')) {
          const cursor = p.get('c')!, parts = cursor.split('.')
          if (cursor.length > 16384 || parts.length !== 2 || !equal(auth.sign('cursor', parts[0]), parts[1])) throw new ReaderError('Invalid continuation.')
          let saved
          try { saved = JSON.parse(Buffer.from(parts[0], 'base64url').toString()) } catch { throw new ReaderError('Invalid continuation.') }
          if (!saved?.query) throw new ReaderError('Invalid continuation.')
          if (saved.v !== 1 || saved.expires <= Date.now() || saved.binding !== binding || saved.query.backend !== backend) throw new ReaderError('Invalid continuation.')
          q = { ...saved.query, n: Math.min(n, 250) }
        } else q = { backend, stream: resolveStream(sql, streamName), it: raw.it.map(s => resolveStream(sql, s)), xt: raw.xt.map(s => resolveStream(sql, s)), ot: raw.ot, nt: raw.nt, order: order === 'o' ? 'ASC' : 'DESC', n: Math.min(n, 250) }
        const idsOnly = endpoint === 'stream/items/ids'
        const body = await reads.run({ path: db.searchDatabasePath, kind: idsOnly ? 'ids' : 'page', query: q, articleLabels }, abort.signal, true)
        // The worker serializes { high, values, last }, with string cursors and one array.
        // Parse just the cursor fields so article bodies can pass through unchanged.
        const start = idsOnly ? 0 : body.indexOf('[')
        const end = idsOnly ? 0 : body.lastIndexOf(']') + 1
        const result = JSON.parse(idsOnly ? body : `${body.slice(0, start)}[]${body.slice(end)}`)
        let continuation: string | undefined
        if (result.last) { const payload = Buffer.from(JSON.stringify({ v: 1, binding, expires: Date.now() + 86400000, query: { ...q, high: result.high, last: result.last } })).toString('base64url'); continuation = `${payload}.${auth.sign('cursor', payload)}` }
        if (idsOnly) sendJson(res, JSON.stringify({ itemRefs: result.values, continuation }), 128 * 1024)
        else sendContents(res, streamName, body.slice(start, end), continuation)
        return
      } else if (['subscription/list', 'tag/list', 'unread-count'].includes(endpoint)) {
        const key = cacheKey(articleLabels)
        if (endpoint === 'unread-count' && countsCache?.key === key && countsCache.expires > Date.now()) { res.type('json').send(countsCache.body); return }
        const body = await reads.run({ path: db.searchDatabasePath, kind: endpoint, backend, articleLabels }, abort.signal, true)
        if (endpoint === 'unread-count' && key === cacheKey(articleLabels)) countsCache = { key, expires: Date.now() + 1000, body }
        res.type('json').send(body); return
      } else if (endpoint === 'subscription/import' || articleLabels && (endpoint === 'rename-tag' || endpoint === 'disable-tag')) {
        p.delete('T')
        const job = endpoint === 'subscription/import' ? { kind: 'import', xml: await readBody(req, OPML_LIMITS.bytes) }
          : { kind: endpoint, params: p.toString() }
        await writer.run({ ...job, path: db.searchDatabasePath, backend,
          app: { id: app.id, generation: app.generation, globalGeneration: app.globalGeneration } }, abort.signal)
        state?.invalidate()
      } else if (endpoint === 'subscription/quickadd') {
        limits.discovery()
        if (discoveries >= 2) throw new ReaderError('Discovery is busy.', 503)
        discoveries++
        try { const result = await organization.quickadd(p.get('quickadd') || '', authorize, abort.signal); state?.invalidate(); res.json(result); return } finally { discoveries-- }
      } else if (endpoint === 'subscription/edit' && p.get('ac') === 'subscribe') {
        limits.discovery()
        if (discoveries >= 2) throw new ReaderError('Discovery is busy.', 503)
        discoveries++; try { await organization.subscribe(p, authorize, abort.signal); state?.invalidate() } finally { discoveries-- }
      } else { organization.edit(endpoint, p, authorize); state?.invalidate() }
      res.type('text/plain').send('OK')
    } catch (error) {
      if (res.destroyed || res.headersSent) return
      const known = error instanceof ReaderError || error instanceof AuthError
      const status = known ? error.status : error instanceof SubscriptionInputError ? 400 : 503
      if ([429, 503].includes(status)) res.set('Retry-After', String((error instanceof AuthError || error instanceof ReaderError) ? error.retryAfter || 1 : 1))
      res.status(status).json({ errors: [known ? error.message : error instanceof SubscriptionInputError ? 'Could not use that feed URL.' : 'Could not complete the reader request.'] })
    }
  }
  return { handler, async close() { clearInterval(checkpointTimer); limits.close(); maintenance.abort(); await Promise.all([reads.close(), writer.close()]) } }
}
