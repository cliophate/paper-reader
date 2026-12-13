import type { DiagnosticClient, DiagnosticTiming, DiagnosticUsageDay } from '../shared/diagnostics.js'

const eventNames = new Set([
  'articleOpened', 'articleReadAuto', 'articleMarkedRead', 'articleMarkedUnread', 'starred', 'unstarred',
  'markAllRead', 'markAboveRead', 'markBelowRead', 'filterUnread', 'filterStarred', 'filterAll', 'searchUsed',
  'focusEntered', 'sidebarOpened', 'fullArticleLoaded', 'fullArticleFailed', 'appearanceOpened',
  'highlightCreated', 'highlightCreatedPencil', 'highlightRemoved', 'noteEdited', 'highlightsExported',
  'kirbyNoteCreated', 'discussOpened', 'briefingOpened', 'highlightsScreenOpened', 'pullToNext', 'nextButton',
  'previousButton', 'shareUsed', 'openedInSafari', 'offlineSession', 'syncFailed', 'syncSucceeded',
  'appLaunched', 'appForegrounded',
])
const timingNames = new Set(['launchToList', 'articleOpen', 'listLoad', 'syncDuration', 'fullArticleFetch'])
const identifier = /^[a-zA-Z0-9][a-zA-Z0-9.+_,-]{0,63}$/
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
const isoInstant = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$/
export const DIAGNOSTICS_DAY_MS = 86_400_000

export const diagnosticTypes = {
  crash: 'crashDiagnostics',
  hang: 'hangDiagnostics',
  diskWrite: 'diskWriteExceptionDiagnostics',
  cpuException: 'cpuExceptionDiagnostics',
} as const

export interface IncomingDiagnosticReport {
  kind: 'metric' | 'diagnostic'
  receivedAt: number
  payload: Record<string, unknown>
}

export class DiagnosticInputError extends Error {}

export function jsonObject(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : undefined
}

function requireObject(value: unknown, message: string) {
  const object = jsonObject(value)
  if (!object) throw new DiagnosticInputError(message)
  return object
}

export function utcDay(time: number) {
  return new Date(time).toISOString().slice(0, 10)
}

function validDay(value: unknown): value is string {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false
  const time = Date.parse(value)
  return Number.isFinite(time) && utcDay(time) === value
}

export function versionIdentifier(value: unknown): value is string {
  return typeof value === 'string' && identifier.test(value)
}

function readClient(value: unknown): DiagnosticClient {
  const { platform, appVersion, build, os, model, installId } = requireObject(value, 'Invalid diagnostics client.')
  if (platform !== 'ipados' || !versionIdentifier(appVersion) || !versionIdentifier(build)
    || !versionIdentifier(os) || !versionIdentifier(model) || typeof installId !== 'string' || !uuid.test(installId)) {
    throw new DiagnosticInputError('Invalid diagnostics client.')
  }
  return { platform, appVersion, build, os, model, installId: installId.toLowerCase() }
}

function batch(value: unknown, label: string): unknown[] {
  if (!Array.isArray(value) || value.length > 100) throw new DiagnosticInputError(`Send an array of up to 100 ${label}.`)
  return value
}

function validPayload(value: unknown, depth = 0): boolean {
  if (depth > 512 || (typeof value === 'number' && !Number.isFinite(value))) return false
  if (value === null || typeof value !== 'object') return true
  return Object.values(value).every(child => validPayload(child, depth + 1))
}

export function readReports(value: unknown, now = Date.now()) {
  const body = requireObject(value, 'Invalid diagnostics upload.')
  const client = readClient(body.client)
  const reports = batch(body.reports, 'reports').map((raw): IncomingDiagnosticReport => {
    const { kind, receivedAt, payload } = requireObject(raw, 'Invalid diagnostics report.')
    if (kind !== 'metric' && kind !== 'diagnostic') throw new DiagnosticInputError('Invalid diagnostics report kind.')
    const time = typeof receivedAt === 'string' && isoInstant.test(receivedAt) && validDay(receivedAt.slice(0, 10))
      ? Date.parse(receivedAt) : NaN
    if (!Number.isFinite(time) || time > now + DIAGNOSTICS_DAY_MS) {
      throw new DiagnosticInputError('Invalid diagnostics receipt time.')
    }
    const object = requireObject(payload, 'Expected a MetricKit JSON object.')
    if (!validPayload(object)) throw new DiagnosticInputError('Invalid MetricKit JSON object.')
    if (kind === 'diagnostic') for (const key of Object.values(diagnosticTypes)) {
      const entries = object[key]
      if (entries !== undefined && (!Array.isArray(entries) || entries.length > 100 || !entries.every(jsonObject))) {
        throw new DiagnosticInputError('Invalid MetricKit diagnostic list.')
      }
    }
    return { kind, receivedAt: time, payload: object }
  })
  return { client, reports }
}

function knownEntries(value: unknown, names: ReadonlySet<string>) {
  const entries = Object.entries(requireObject(value, 'Invalid diagnostics counters.'))
  if (entries.length > 100) throw new DiagnosticInputError('Send up to 100 names per counts or timings object.')
  return entries.filter(([name]) => names.has(name))
}

function count(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
}

function duration(value: unknown): value is number {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 && value <= Number.MAX_SAFE_INTEGER
}

export function readUsage(value: unknown, now = Date.now()) {
  const body = requireObject(value, 'Invalid diagnostics upload.')
  const client = readClient(body.client)
  const tomorrow = utcDay(now + DIAGNOSTICS_DAY_MS)
  const days = batch(body.days, 'usage days').map((value): DiagnosticUsageDay => {
    const { day, counts, timings } = requireObject(value, 'Invalid diagnostics usage day.')
    if (!validDay(day) || day > tomorrow) throw new DiagnosticInputError('Invalid diagnostics usage date.')
    const validCounts = knownEntries(counts, eventNames).map(([name, value]): [string, number] => {
      if (!count(value)) throw new DiagnosticInputError('Event counts must be nonnegative integers.')
      return [name, value]
    })
    const validTimings = knownEntries(timings, timingNames).map(([name, value]): [string, DiagnosticTiming] => {
      const { count: samples, p50Ms, p90Ms, maxMs } = requireObject(value, 'Invalid diagnostics timing.')
      if (!count(samples) || !duration(p50Ms) || !duration(p90Ms) || !duration(maxMs)
        || p50Ms > p90Ms || p90Ms > maxMs || (samples === 0 && maxMs !== 0)) {
        throw new DiagnosticInputError('Invalid diagnostics timing.')
      }
      return [name, { count: samples, p50Ms, p90Ms, maxMs }]
    })
    return { day, counts: Object.fromEntries(validCounts), timings: Object.fromEntries(validTimings) }
  })
  return { client, days }
}
