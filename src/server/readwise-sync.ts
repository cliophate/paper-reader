import { createHash } from 'node:crypto'
import { lstatSync, readFileSync, unlinkSync } from 'node:fs'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import type { ConnectionSettings } from './connections.js'
import type { ReadwiseHighlight, ReadwiseJob, ReadwiseOutbox } from './readwise-outbox.js'

const API_URL = 'https://readwise.io/api/v2/'
const TOKEN_REJECTED = 'Readwise rejected the token. Update it in Reading & connections, then turn sync on.'
const BATCH_SIZE = 25
const RETRY_LIMIT = 365 * 24 * 60 * 60_000
const interrupted = Symbol('Readwise sync interrupted')

export class ReadwiseSyncError extends Error {
  constructor(readonly status: number, message: string, readonly retryAt?: number) { super(message) }
}

function hash(token: string) {
  return token ? createHash('sha256').update(token).digest('hex') : ''
}

function retryAfter(value: string | null, now: number) {
  const timestamp = value && /^\d+$/.test(value) ? now + Number(value) * 1000 : Date.parse(value ?? '')
  return Math.min(now + RETRY_LIMIT, Math.max(now + 1000, Number.isNaN(timestamp) ? now + 60_000 : timestamp))
}

function loadLegacyToken(filename: string): string | undefined {
  try {
    const stat = lstatSync(filename)
    if (!stat.isFile() || stat.size > 16_384) throw new Error()
    const { token } = JSON.parse(readFileSync(filename, 'utf8'))
    if (typeof token !== 'string' || !/^[!-~]{0,4096}$/.test(token)) throw new Error()
    return token
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return undefined
    throw new Error('Could not migrate private Readwise settings.')
  }
}

interface ExportPage {
  nextPageCursor: string | null
  results: {
    title: string
    author: string | null
    source_url: string | null
    unique_url?: string
    highlights: { id: number; text: string; note: string | null; url: string | null }[]
  }[]
}

type ExportedHighlight = ExportPage['results'][number]['highlights'][number]
interface CreateJob { job: ReadwiseJob; payload: ReadwiseHighlight }

export class ReadwiseSync {
  private tokenHash?: string
  private generation = 0
  private enableRequest = 0
  private nextRequestAt = 0
  private timer?: ReturnType<typeof setInterval>
  private working?: Promise<void>
  private readonly shutdown = new AbortController()

  constructor(private readonly outbox: ReadwiseOutbox, private readonly connection: Pick<ConnectionSettings, 'readwiseToken' | 'update'>,
    stateDir: string, private readonly publicUrl: string,
    private readonly transport: typeof fetch = fetch, private readonly now = Date.now, private readonly requestIntervalMs = 300) {
    const filename = join(stateDir, 'readwise-sync.json')
    const legacy = loadLegacyToken(filename)
    if (legacy && !this.connection.readwiseToken()) this.connection.update({ readwise: { token: legacy } })
    this.connectionChanged()
    if (legacy && legacy !== this.connection.readwiseToken()) this.outbox.setEnabled(false)
    // Keep the old credential available if saving the connection or updating SQLite failed.
    if (legacy !== undefined) unlinkSync(filename)
  }

  connectionChanged() {
    const tokenHash = hash(this.connection.readwiseToken())
    if (tokenHash === this.tokenHash) return
    this.generation++
    this.outbox.configure(tokenHash)
    this.tokenHash = tokenHash
  }

  status() {
    this.connectionChanged()
    return this.outbox.status(this.now())
  }

  async setEnabled(enabled: unknown) {
    if (typeof enabled !== 'boolean') throw new ReadwiseSyncError(400, 'Choose whether to send highlights to Readwise.')
    this.connectionChanged()
    const request = ++this.enableRequest
    const token = this.connection.readwiseToken()
    const state = this.outbox.state()
    if (enabled && !token) throw new ReadwiseSyncError(409, 'Set up Readwise in Reading & connections first.')
    if (!enabled || state.verified) {
      this.outbox.setEnabled(enabled)
      return this.status()
    }
    if (state.retry_at > this.now()) {
      throw new ReadwiseSyncError(429, 'Readwise is rate limiting requests. Try again after the retry time.', state.retry_at)
    }
    const generation = this.generation
    const current = () => generation === this.generation && request === this.enableRequest && token === this.connection.readwiseToken()
    try {
      const response = await this.request(token, 'auth/')
      if (response.status !== 204) throw new ReadwiseSyncError(502, 'Readwise could not verify the token.')
    } catch (error) {
      if (error instanceof ReadwiseSyncError && current()) {
        if (error.status === 401) this.outbox.revoke(error.message)
        if (error.retryAt) this.outbox.fail([], error.message, this.now(), error.retryAt)
      }
      throw error
    }
    if (!current()) throw new ReadwiseSyncError(409, 'Readwise settings changed. Try again.')
    this.outbox.enableVerified()
    return this.status()
  }

  backfill() {
    if (!this.status().enabled) throw new ReadwiseSyncError(409, 'Turn on Readwise sync before sending existing highlights.')
    this.outbox.backfill()
    return this.status()
  }

  start() {
    this.timer ??= setInterval(() => { void this.runOnce() }, 500).unref()
  }

  async stop() {
    clearInterval(this.timer)
    this.shutdown.abort()
    await this.working
  }

  runOnce() {
    this.working ??= this.drain().catch(() => {
      // The next tick retries if SQLite was busy. Never log request data or provider errors.
    }).finally(() => { this.working = undefined })
    return this.working
  }

  private async request(token: string, path: string, init?: RequestInit): Promise<Response> {
    let response: Response
    try {
      response = await this.transport(API_URL + path, {
        ...init, redirect: 'error', signal: AbortSignal.any([this.shutdown.signal, AbortSignal.timeout(15_000)]),
        headers: { Authorization: `Token ${token}`, 'Content-Type': 'application/json' },
      })
    } catch {
      throw new ReadwiseSyncError(502, 'Could not reach Readwise.')
    }
    if (response.ok || response.status === 404) return response
    void response.body?.cancel().catch(() => {})
    if (response.status === 401) throw new ReadwiseSyncError(401, TOKEN_REJECTED)
    if (response.status === 429) throw new ReadwiseSyncError(429, 'Readwise is rate limiting requests.', retryAfter(response.headers.get('Retry-After'), this.now()))
    throw new ReadwiseSyncError(502, `Readwise returned HTTP ${response.status}.`)
  }

  private async drain() {
    this.connectionChanged()
    const { enabled, verified, token_hash, retry_at } = this.outbox.state()
    if (!enabled || !verified || token_hash !== this.tokenHash || retry_at > this.now() || this.shutdown.signal.aborted) return
    const jobs = this.outbox.due(this.now(), BATCH_SIZE)
    const first = jobs[0]
    if (!first) return
    const creates = (job: ReadwiseJob) => !job.deleted && job.remoteId === null && !job.duplicate
    const batch = creates(first) && !first.attempts ? jobs.filter(job => creates(job) && !job.attempts) : [first]
    const generation = this.generation
    const token = this.connection.readwiseToken()
    const current = () => generation === this.generation && token === this.connection.readwiseToken() && !this.shutdown.signal.aborted
    const guard = () => {
      if (!current()) throw interrupted
    }
    const send = async (path: string, init?: RequestInit) => {
      const wait = this.nextRequestAt - this.now()
      if (wait > 0) await delay(wait, undefined, { signal: this.shutdown.signal })
      guard()
      if (!this.outbox.state().enabled) throw interrupted
      this.nextRequestAt = this.now() + this.requestIntervalMs
      const response = await this.request(token, path, init)
      guard()
      return response
    }
    try {
      if (creates(first)) {
        await this.sendCreates(batch, send, guard)
      } else {
        await this.sendChange(first, send, guard)
      }
    } catch (error) {
      if (error === interrupted || !current()) return
      if (error instanceof ReadwiseSyncError && error.status === 401) this.outbox.revoke(error.message)
      else this.outbox.fail(batch, error instanceof ReadwiseSyncError ? error.message : 'Could not sync highlights with Readwise.',
        this.now(), error instanceof ReadwiseSyncError ? error.retryAt : undefined)
    }
  }

  private async sendCreates(jobs: ReadwiseJob[], send: Send, guard: () => void) {
    const batch = jobs.map(job => {
      if (job.createPayload) return { job, payload: JSON.parse(job.createPayload) as ReadwiseHighlight }
      const payload = this.outbox.highlight(job.annotationId, this.publicUrl)
      this.outbox.rememberPayload(job.annotationId, payload)
      return { job, payload }
    })
    const response = await send('highlights/', { method: 'POST', body: JSON.stringify({ highlights: batch.map(item => item.payload) }) })
    if (response.status !== 200) throw new ReadwiseSyncError(502, 'Readwise could not create the highlights.')
    const books = await response.json() as { id: number }[]
    const bookIds = books.map(book => book.id).filter(validId)
    const { found, duplicates } = await this.resolve(batch, send, bookIds)
    guard()
    const unresolved: ReadwiseJob[] = []
    for (const { job, payload } of batch) {
      const item = found.get(payload.highlight_url)
      if (item) {
        this.outbox.rememberId(job.annotationId, item.id)
        if ((item.note ?? '') === this.outbox.note(job.annotationId)) this.outbox.finish(job, this.now())
      } else if (duplicates.has(payload.highlight_url)) {
        this.outbox.markDuplicate(job.annotationId)
        this.outbox.finish(job, this.now())
      } else unresolved.push(job)
    }
    if (unresolved.length) this.outbox.fail(unresolved, 'Readwise accepted highlights but Paper could not find them in the library yet.', this.now())
  }

  private async sendChange(job: ReadwiseJob, send: Send, guard: () => void) {
    let remoteId = job.remoteId
    if (job.deleted && remoteId === null && job.createPayload && !job.duplicate) {
      // A create might have reached Readwise before a timeout or restart.
      const payload = JSON.parse(job.createPayload) as ReadwiseHighlight
      const { found } = await this.resolve([{ job, payload }], send)
      guard()
      remoteId = found.get(payload.highlight_url)?.id ?? null
      if (remoteId !== null) this.outbox.rememberId(job.annotationId, remoteId)
    }
    if (remoteId !== null) {
      const response = await send(`highlights/${remoteId}/`, job.deleted ? { method: 'DELETE' }
        : { method: 'PATCH', body: JSON.stringify({ note: this.outbox.note(job.annotationId) }) })
      if (response.status !== 404 && response.status !== (job.deleted ? 204 : 200)) {
        throw new ReadwiseSyncError(502, 'Readwise could not apply the highlight change.')
      }
      void response.body?.cancel().catch(() => {})
    }
    guard()
    this.outbox.finish(job, this.now())
  }

  private async resolve(batch: CreateJob[], send: Send, bookIds: number[] = []) {
    // modified_highlights contains IDs grouped by book. Export returns the URL for each
    // ID, including highlights from an earlier request that Readwise deduplicated.
    const pending = new Map(batch.map(({ payload }) => [payload.highlight_url, payload]))
    const found = new Map<string, ExportedHighlight>()
    const duplicates = new Set<string>()
    const scan = async (ids: number[]) => {
      const params = new URLSearchParams()
      if (ids.length) params.set('ids', ids.join(','))
      const seen = new Set<string>()
      while (pending.size) {
        const response = await send(`export/?${params}`)
        if (response.status !== 200) throw new ReadwiseSyncError(502, 'Readwise could not list the highlights.')
        const { results, nextPageCursor } = await response.json() as ExportPage
        for (const book of results) {
          for (const item of book.highlights) {
            if (!validId(item.id)) continue
            if (item.url && pending.delete(item.url)) {
              found.set(item.url, item)
              continue
            }
            for (const [url, payload] of pending) {
              if (matchesDuplicate(payload, book, item)) duplicates.add(url)
            }
          }
        }
        if (!nextPageCursor) return
        if (seen.has(nextPageCursor)) throw new ReadwiseSyncError(502, 'Readwise repeated a page of highlights.')
        seen.add(nextPageCursor)
        params.set('pageCursor', nextPageCursor)
      }
    }
    if (bookIds.length) await scan(bookIds)
    if (pending.size) await scan([])
    return { found, duplicates }
  }
}

type Send = (path: string, init?: RequestInit) => Promise<Response>

function validId(id: number) { return Number.isSafeInteger(id) && id > 0 }

function matchesDuplicate(payload: ReadwiseHighlight, book: ExportPage['results'][number], item: ExportedHighlight) {
  return item.text === payload.text && (book.source_url || book.unique_url || '') === (payload.source_url ?? '')
    && (book.title === payload.title || (!payload.title && book.title === 'Quotes'))
    && (!payload.author || book.author === payload.author)
}
