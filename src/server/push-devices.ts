import { randomUUID } from 'node:crypto'
import type { DatabaseSync } from 'node:sqlite'
import { abortable } from './abort.js'
import { SettingsValidationError } from './connections.js'
import { boundedApiRequest, FeedHttpError } from './feed-http.js'
import { resolveHttpUrl } from './network-policy.js'
import { transaction } from './transaction.js'
import { transportTimeoutMs } from './webhook-store.js'

const events = ['briefing_ready', 'new_entries', 'state'] as const
type PushEvent = typeof events[number]
type DeviceKind = 'unifiedpush' | 'webhook'
interface Registration { name: string; kind: DeviceKind; endpoint: string; events: PushEvent[] }
interface DeviceRow {
  id: string
  name: string
  kind: DeviceKind
  endpoint: string
  events: string
  created_at: number
  last_error: string
  last_sent_at: number | null
}

function publicDevice(row: DeviceRow) {
  return { id: row.id, name: row.name, kind: row.kind, events: JSON.parse(row.events) as PushEvent[],
    createdAt: row.created_at, lastError: row.last_error, lastSentAt: row.last_sent_at }
}

export class PushDeviceStore {
  constructor(private readonly db: DatabaseSync) {}

  rows() { return this.db.prepare('SELECT * FROM push_devices ORDER BY created_at, id').all() as unknown as DeviceRow[] }
  list() { return this.rows().map(publicDevice) }
  register(input: Registration) {
    return transaction(this.db, () => {
      const current = this.db.prepare('SELECT id FROM push_devices WHERE endpoint=?').get(input.endpoint)
      if (!current && Number(this.db.prepare('SELECT count(*) AS count FROM push_devices').get()?.count) >= 20)
        throw new SettingsValidationError('Paper supports up to 20 push devices.')
      const row = this.db.prepare(`INSERT INTO push_devices (id,name,kind,endpoint,events,created_at)
        VALUES (?,?,?,?,?,?) ON CONFLICT(endpoint) DO UPDATE SET name=excluded.name,kind=excluded.kind,events=excluded.events
        RETURNING *`).get(current?.id ?? randomUUID(), input.name, input.kind, input.endpoint, JSON.stringify(input.events), Date.now())
      return publicDevice(row as unknown as DeviceRow)
    })
  }
  remove(id: string) { return this.db.prepare('DELETE FROM push_devices WHERE id=?').run(id).changes > 0 }
  finish(id: string, error: string) {
    this.db.prepare('UPDATE push_devices SET last_error=?,last_sent_at=coalesce(?,last_sent_at) WHERE id=?')
      .run(error, error ? null : Date.now(), id)
  }
}

export class PushDevices {
  private readonly pending = new Set<PushEvent>()
  private readonly controller = new AbortController()
  private timer?: NodeJS.Timeout
  private running?: Promise<void>

  constructor(readonly store: PushDeviceStore, private readonly trustedOrigins: readonly string[], private readonly syncing: () => boolean) {}

  async register(raw: unknown, signal: AbortSignal) {
    const { name, kind, endpoint, events: selected = events } = (raw ?? {}) as Partial<Registration>
    if (typeof name !== 'string' || !name.trim() || name.length > 80) throw new SettingsValidationError('Give the device a name of up to 80 characters.')
    if (kind !== 'unifiedpush' && kind !== 'webhook') throw new SettingsValidationError('Choose unifiedpush or webhook.')
    if (!Array.isArray(selected) || selected.length > events.length || selected.some(event => !events.includes(event)))
      throw new SettingsValidationError('Choose supported push events.')
    let url: URL
    try {
      if (typeof endpoint !== 'string' || endpoint.length > 2048) throw new Error()
      url = new URL(endpoint)
      if (url.hash || url.href.length > 2048 || (url.protocol !== 'https:' && !this.trustedOrigins.includes(url.origin))) throw new Error()
      await abortable(() => resolveHttpUrl(url, this.trustedOrigins), AbortSignal.any([signal, AbortSignal.timeout(transportTimeoutMs)]))
    } catch {
      throw new SettingsValidationError("Enter an HTTPS endpoint allowed by Paper's network policy.")
    }
    signal.throwIfAborted()
    return this.store.register({ name: name.trim(), kind, endpoint: url.href, events: [...new Set(selected)] })
  }

  wake(event: PushEvent) {
    this.pending.add(event)
    this.schedule()
  }

  private schedule() {
    if (!this.pending.size || this.timer || this.running || this.controller.signal.aborted) return
    this.timer = setTimeout(() => {
      this.timer = undefined
      // Sync can also invalidate state through article rules. Send both changes in one wake.
      if (this.syncing()) return this.schedule()
      this.running = this.deliver().catch(() => console.error('Paper could not update push device delivery status.')).finally(() => {
        this.running = undefined
        this.schedule()
      })
    }, 1000).unref()
  }

  private async deliver() {
    const pending = new Set(this.pending)
    this.pending.clear()
    const cursor = Date.now()
    const results = await Promise.all(this.store.rows().map(async device => {
      const selected: PushEvent[] = JSON.parse(device.events)
      const event = events.find(candidate => pending.has(candidate) && selected.includes(candidate))
      if (!event) return
      let error = ''
      try {
        const result = await boundedApiRequest(new URL(device.endpoint), this.trustedOrigins, {
          body: JSON.stringify({ event, cursor }), discardResponse: true, signal: this.controller.signal, timeoutMs: transportTimeoutMs,
        })
        if (result.status < 200 || result.status >= 300) error = `Endpoint returned HTTP ${result.status}.`
      } catch (reason) {
        error = reason instanceof FeedHttpError ? reason.message : 'Push delivery failed.'
      }
      return { id: device.id, error }
    }))
    if (this.controller.signal.aborted) return
    for (const result of results) if (result) this.store.finish(result.id, result.error)
  }

  async stop() {
    this.controller.abort()
    clearTimeout(this.timer)
    await this.running
  }
}
