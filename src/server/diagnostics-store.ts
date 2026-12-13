import { createHash } from 'node:crypto'
import type { DatabaseSync } from 'node:sqlite'
import type {
  DiagnosticClient, DiagnosticIncident, DiagnosticReport, DiagnosticsRange, DiagnosticsSummary, DiagnosticTiming,
  DiagnosticType, DiagnosticUsageDay, DiagnosticVersion,
} from '../shared/diagnostics.js'
import { DIAGNOSTICS_DAY_MS as DAY, utcDay, versionIdentifier, type IncomingDiagnosticReport } from './diagnostics-input.js'
import { diagnosticIncidents, metricMeasurement, MetricTotals } from './diagnostics-metrickit.js'
import { transaction } from './transaction.js'

export const DIAGNOSTICS_VERSION = 41
export const DIAGNOSTICS_BODY_LIMIT = 2 * 1024 * 1024
export const DIAGNOSTICS_RETENTION_BATCH = 128
const retentionMs = 90 * DAY

export function migrateDiagnostics(db: DatabaseSync) {
  transaction(db, () => db.exec(`
    CREATE TABLE IF NOT EXISTS diagnostics_reports (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      fingerprint TEXT NOT NULL UNIQUE,
      kind TEXT NOT NULL CHECK(kind IN ('metric', 'diagnostic')),
      received_at INTEGER NOT NULL,
      app_version TEXT NOT NULL,
      build TEXT NOT NULL,
      os TEXT NOT NULL,
      model TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      payload_bytes INTEGER NOT NULL,
      summary_json TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS diagnostics_reports_recent ON diagnostics_reports(received_at, id);
    CREATE INDEX IF NOT EXISTS diagnostics_reports_kind_recent ON diagnostics_reports(kind, received_at, id);
    CREATE TABLE IF NOT EXISTS diagnostics_usage (
      install_id TEXT NOT NULL,
      day TEXT NOT NULL,
      app_version TEXT NOT NULL,
      counts_json TEXT NOT NULL,
      timings_json TEXT NOT NULL,
      PRIMARY KEY (install_id, day)
    );
    CREATE INDEX IF NOT EXISTS diagnostics_usage_day ON diagnostics_usage(day);
    PRAGMA user_version = ${DIAGNOSTICS_VERSION};
  `))
}

function diagnosticCounts(): Record<DiagnosticType, number> {
  return { crash: 0, hang: 0, diskWrite: 0, cpuException: 0 }
}

function addTiming(timings: Record<string, DiagnosticTiming>, name: string, value: DiagnosticTiming) {
  if (value.count === 0) return
  const total = timings[name]
  if (!total) {
    timings[name] = { ...value }
    return
  }
  // Devices send daily percentiles. Weight each estimate by its sample count.
  const share = value.count / (total.count + value.count)
  total.p50Ms += (value.p50Ms - total.p50Ms) * share
  total.p90Ms += (value.p90Ms - total.p90Ms) * share
  total.count += value.count
  total.maxMs = Math.max(total.maxMs, value.maxMs)
}

export class DiagnosticsStore {
  constructor(private readonly db: DatabaseSync) {}

  accepting() {
    return this.db.prepare("SELECT value FROM sync_state WHERE key = 'accept_app_diagnostics'").get()?.value !== 'false'
  }

  setAccepting(accept: boolean) {
    this.db.prepare(`INSERT INTO sync_state (key, value) VALUES ('accept_app_diagnostics', ?)
      ON CONFLICT(key) DO UPDATE SET value = excluded.value`).run(String(accept))
  }

  saveReports(client: DiagnosticClient, reports: IncomingDiagnosticReport[]) {
    return transaction(this.db, () => {
      if (!this.accepting()) return null
      const insert = this.db.prepare(`INSERT INTO diagnostics_reports
        (fingerprint, kind, received_at, app_version, build, os, model, payload_json, payload_bytes, summary_json)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(fingerprint) DO NOTHING`)
      for (const { kind, receivedAt, payload } of reports) {
        const version = payload.latestApplicationVersion ?? payload.appVersion
        const appVersion = kind === 'metric' && versionIdentifier(version) ? version : client.appVersion
        // A report spanning an upgrade cannot contribute metrics to a single version.
        const summary = kind === 'metric' ? (payload.includesMultipleApplicationVersions === true ? null : metricMeasurement(payload))
          : diagnosticIncidents(payload, client, false)
        const json = JSON.stringify(payload)
        const fingerprint = createHash('sha256').update(`${client.installId}:${kind}:${receivedAt}:`).update(json).digest('hex')
        insert.run(fingerprint, kind, receivedAt, appVersion, client.build, client.os, client.model, json, Buffer.byteLength(json), JSON.stringify(summary))
      }
      return reports.length
    })
  }

  saveUsage(client: DiagnosticClient, days: DiagnosticUsageDay[]) {
    return transaction(this.db, () => {
      if (!this.accepting()) return false
      const upsert = this.db.prepare(`INSERT INTO diagnostics_usage (install_id, day, app_version, counts_json, timings_json)
        VALUES (?, ?, ?, ?, ?) ON CONFLICT(install_id, day) DO UPDATE SET
          app_version = excluded.app_version, counts_json = excluded.counts_json, timings_json = excluded.timings_json`)
      for (const { day, counts, timings } of days) upsert.run(client.installId, day, client.appVersion, JSON.stringify(counts), JSON.stringify(timings))
      return true
    })
  }

  summary(days: DiagnosticsRange, now = Date.now()): DiagnosticsSummary {
    // A device east of UTC can report tomorrow's local date.
    const tomorrow = utcDay(now + DAY)
    const hasTomorrow = this.db.prepare('SELECT 1 FROM diagnostics_usage WHERE day = ? LIMIT 1').get(tomorrow)
      || this.db.prepare('SELECT 1 FROM diagnostics_reports WHERE received_at >= ? LIMIT 1').get(Date.parse(tomorrow))
    const end = Date.parse(hasTomorrow ? tomorrow : utcDay(now))
    const first = end - (days - 1) * DAY
    const usage = new Map<string, DiagnosticUsageDay>()
    for (let time = first; time <= end; time += DAY) {
      const day = utcDay(time)
      usage.set(day, { day, counts: {}, timings: {} })
    }
    const versions = new Map<string, { view: DiagnosticVersion; metrics: MetricTotals }>()
    function seeVersion(appVersion: string, time: string) {
      let version = versions.get(appVersion)
      if (!version) {
        version = { view: { appVersion, lastSeen: time, timings: {}, diagnostics: diagnosticCounts(), metrics: {} }, metrics: new MetricTotals() }
        versions.set(appVersion, version)
      }
      if (time > version.view.lastSeen) version.view.lastSeen = time
      return version
    }
    for (const row of this.db.prepare(`SELECT day, app_version, counts_json, timings_json FROM diagnostics_usage
      WHERE day BETWEEN ? AND ?`).iterate(utcDay(first), utcDay(end))) {
      const day = String(row.day)
      const daily = usage.get(day)!
      const { view } = seeVersion(String(row.app_version), new Date(day).toISOString())
      for (const [event, value] of Object.entries(JSON.parse(String(row.counts_json)) as DiagnosticUsageDay['counts'])) {
        daily.counts[event] = (daily.counts[event] ?? 0) + value
      }
      for (const [name, value] of Object.entries(JSON.parse(String(row.timings_json)) as DiagnosticUsageDay['timings'])) {
        addTiming(daily.timings, name, value)
        addTiming(view.timings, name, value)
      }
    }
    const dailyDiagnostics = new Map<string, DiagnosticsSummary['diagnostics'][number]>()
    for (const row of this.db.prepare(`SELECT kind, received_at, app_version, summary_json FROM diagnostics_reports
      WHERE received_at >= ? AND received_at < ? ORDER BY received_at`).iterate(Math.max(first, now - retentionMs), end + DAY)) {
      const time = new Date(Number(row.received_at)).toISOString()
      const day = time.slice(0, 10)
      if (row.kind === 'metric') {
        const { metrics } = seeVersion(String(row.app_version), time)
        const measurement = JSON.parse(String(row.summary_json)) as ReturnType<typeof metricMeasurement> | null
        if (measurement) metrics.add(measurement)
        continue
      }
      for (const incident of JSON.parse(String(row.summary_json)) as DiagnosticIncident[]) {
        const key = `${day}/${incident.appVersion}`
        let daily = dailyDiagnostics.get(key)
        if (!daily) {
          daily = { day, appVersion: incident.appVersion, counts: diagnosticCounts() }
          dailyDiagnostics.set(key, daily)
        }
        daily.counts[incident.type]++
        seeVersion(incident.appVersion, time).view.diagnostics[incident.type]++
      }
    }
    return {
      days, usage: [...usage.values()], diagnostics: [...dailyDiagnostics.values()],
      versions: [...versions.values()].map(({ view, metrics }) => ({ ...view, metrics: metrics.summary() }))
        .sort((a, b) => b.lastSeen.localeCompare(a.lastSeen) || a.appVersion.localeCompare(b.appVersion)),
    }
  }

  reports(limit: number, includeStacks: boolean, id?: number, now = Date.now()): DiagnosticReport[] {
    const cutoff = now - retentionMs
    const fields = 'id, received_at, app_version, build, os, model, summary_json, payload_bytes'
    const rows = id === undefined ? this.db.prepare(`SELECT ${fields} FROM diagnostics_reports
      WHERE kind = 'diagnostic' AND received_at >= ? AND summary_json <> '[]'
      ORDER BY received_at DESC, id DESC LIMIT ?`).all(cutoff, limit)
      : this.db.prepare(`SELECT ${fields} FROM diagnostics_reports
        WHERE id = ? AND kind = 'diagnostic' AND received_at >= ? AND summary_json <> '[]'`).all(id, cutoff)
    const loadPayload = includeStacks ? this.db.prepare('SELECT payload_json FROM diagnostics_reports WHERE id = ?') : null
    const reports: DiagnosticReport[] = []
    let size = 0
    for (const row of rows) {
      let incidents = JSON.parse(String(row.summary_json)) as DiagnosticIncident[]
      if (loadPayload) {
        size += Number(row.payload_bytes)
        if (reports.length && size > DIAGNOSTICS_BODY_LIMIT) break
        const payload = JSON.parse(String(loadPayload.get(row.id!)!.payload_json))
        incidents = diagnosticIncidents(payload, {
          appVersion: String(row.app_version), build: String(row.build), os: String(row.os), model: String(row.model),
        }, true)
      }
      reports.push({ id: Number(row.id), receivedAt: new Date(Number(row.received_at)).toISOString(), incidents })
    }
    return reports
  }

  expire(now: number) {
    return transaction(this.db, () => {
      const cutoff = now - retentionMs
      const reports = this.db.prepare(`DELETE FROM diagnostics_reports WHERE id IN
        (SELECT id FROM diagnostics_reports WHERE received_at < ? LIMIT ?)`).run(cutoff, DIAGNOSTICS_RETENTION_BATCH)
      const usage = this.db.prepare(`DELETE FROM diagnostics_usage WHERE rowid IN
        (SELECT rowid FROM diagnostics_usage WHERE day < ? LIMIT ?)`).run(utcDay(cutoff), DIAGNOSTICS_RETENTION_BATCH)
      return Number(reports.changes) === DIAGNOSTICS_RETENTION_BATCH || Number(usage.changes) === DIAGNOSTICS_RETENTION_BATCH
    })
  }
}
