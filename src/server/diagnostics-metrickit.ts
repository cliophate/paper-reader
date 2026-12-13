import type { DiagnosticClient, DiagnosticIncident, DiagnosticType, MetricHighlights } from '../shared/diagnostics.js'
import { diagnosticTypes, jsonObject, versionIdentifier } from './diagnostics-input.js'

interface Bucket {
  start: number
  end: number
  count: number
}

interface MetricMeasurement {
  launch: Bucket[]
  foregroundMs?: number
  hangMs?: number
  hangRate?: number
  scrollHitch?: number
  peakMemory?: number
  cpu?: number
  gpu?: number
}

const timeUnits: Record<string, number> = {
  ms: 1, s: 1000, sec: 1000, secs: 1000, ns: 0.000001, 'µs': 0.001, 'μs': 0.001, us: 0.001,
}
const memoryUnits: Record<string, number> = { b: 1, byte: 1, bytes: 1, kb: 1000, mb: 1e6, gb: 1e9 }
const rateUnits: Record<string, number> = { 'ms per s': 1, 'ms/s': 1, 's per s': 1000, 's/s': 1000, '%': 10 }

function measurement(value: unknown, units: Record<string, number>) {
  let number: number
  if (typeof value === 'number') number = value
  else if (typeof value === 'string') {
    // MetricKit formats measurements as strings, including grouping separators.
    const normalized = value.trim().replace(/[\u00a0\u202f]/g, ' ')
    const parts = /^(\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:\.\d+)?)\s*(\D+)$/.exec(normalized)
    if (!parts) return undefined
    const unit = parts[2].trim().toLowerCase()
    const factor = Object.hasOwn(units, unit) ? units[unit] : NaN
    number = Number(parts[1].replaceAll(',', '')) * factor
  } else return undefined
  return Number.isFinite(number) && number >= 0 && number <= Number.MAX_SAFE_INTEGER ? number : undefined
}

function histogram(value: unknown): Bucket[] {
  const contents = jsonObject(value)?.histogramValue
  return Object.values(jsonObject(contents) ?? (Array.isArray(contents) ? contents : {})).flatMap(value => {
    const bucket = jsonObject(value)
    const start = measurement(bucket?.bucketStart, timeUnits)
    const end = measurement(bucket?.bucketEnd, timeUnits)
    const count = bucket?.bucketCount
    return start !== undefined && end !== undefined && end >= start && typeof count === 'number' && Number.isSafeInteger(count) && count > 0
      ? [{ start, end, count }] : []
  })
}

export function metricMeasurement(payload: Record<string, unknown>): MetricMeasurement {
  const launch = jsonObject(payload.applicationLaunchMetrics)
  const responsiveness = jsonObject(payload.applicationResponsivenessMetrics)
  const foregroundMs = measurement(jsonObject(payload.applicationTimeMetrics)?.cumulativeForegroundTime, timeUnits)
  const hangs = histogram(responsiveness?.histogrammedAppHangTime ?? responsiveness?.histogrammedApplicationHangTime)
  return {
    launch: histogram(launch?.histogrammedTimeToFirstDrawKey ?? launch?.histogrammedTimeToFirstDraw),
    foregroundMs,
    hangMs: hangs.length ? hangs.reduce((sum, { start, end, count }) => sum + (start + end) / 2 * count, 0) : undefined,
    hangRate: measurement(responsiveness?.hangTimeRatio, rateUnits),
    scrollHitch: measurement(jsonObject(payload.animationMetrics)?.scrollHitchTimeRatio, rateUnits),
    peakMemory: measurement(jsonObject(payload.memoryMetrics)?.peakMemoryUsage, memoryUnits),
    cpu: measurement(jsonObject(payload.cpuMetrics)?.cumulativeCPUTime, timeUnits),
    gpu: measurement(jsonObject(payload.gpuMetrics)?.cumulativeGPUTime, timeUnits),
  }
}

export function diagnosticIncidents(payload: Record<string, unknown>, client: Omit<DiagnosticClient, 'installId' | 'platform'>, includeStacks: boolean) {
  const incidents: DiagnosticIncident[] = []
  for (const [type, key] of Object.entries(diagnosticTypes)) {
    const entries = payload[key]
    if (!Array.isArray(entries)) continue
    for (const value of entries) {
      const diagnostic = jsonObject(value)
      const metadata = jsonObject(diagnostic?.diagnosticMetaData)
      incidents.push({
        type: type as DiagnosticType,
        appVersion: versionIdentifier(metadata?.appVersion) ? metadata.appVersion : client.appVersion,
        build: versionIdentifier(metadata?.appBuildVersion) ? metadata.appBuildVersion : client.build,
        os: metadataText(metadata?.osVersion) ?? client.os,
        model: metadataText(metadata?.deviceType) ?? client.model,
        ...(includeStacks && { callStackTree: jsonObject(diagnostic?.callStackTree) ?? null }),
      })
    }
  }
  return incidents
}

function metadataText(value: unknown) {
  return typeof value === 'string' && /^[a-zA-Z0-9][a-zA-Z0-9 .()+_,-]{0,79}$/.test(value) ? value : undefined
}

export class MetricTotals {
  private launch = new Map<number, number>()
  private foregroundMs = 0
  private hangMs = 0
  private hangRates = 0
  private hangReports = 0
  private hitchRates = 0
  private hitchReports = 0
  private highlights: MetricHighlights = {}

  add(metric: MetricMeasurement) {
    for (const { end, count } of metric.launch) this.launch.set(end, (this.launch.get(end) ?? 0) + count)
    if (metric.foregroundMs && (metric.hangRate !== undefined || metric.hangMs !== undefined)) {
      this.foregroundMs += metric.foregroundMs
      this.hangMs += metric.hangRate === undefined ? metric.hangMs! : metric.hangRate * metric.foregroundMs / 1000
    } else if (metric.hangRate !== undefined) {
      this.hangRates += metric.hangRate
      this.hangReports++
    }
    if (metric.scrollHitch !== undefined) {
      this.hitchRates += metric.scrollHitch
      this.hitchReports++
    }
    if (metric.peakMemory !== undefined) this.highlights.peakMemoryBytes = Math.max(this.highlights.peakMemoryBytes ?? 0, metric.peakMemory)
    if (metric.cpu !== undefined) this.highlights.cpuTimeMs = (this.highlights.cpuTimeMs ?? 0) + metric.cpu
    if (metric.gpu !== undefined) this.highlights.gpuTimeMs = (this.highlights.gpuTimeMs ?? 0) + metric.gpu
  }

  summary(): MetricHighlights {
    const buckets = [...this.launch].sort(([a], [b]) => a - b)
    const total = buckets.reduce((sum, [, count]) => sum + count, 0)
    const percentile = (fraction: number) => {
      let seen = 0
      return buckets.find(([, count]) => (seen += count) >= total * fraction)?.[0]
    }
    return {
      ...this.highlights, launchP50Ms: percentile(0.5), launchP90Ms: percentile(0.9),
      hangRateMsPerSecond: this.foregroundMs ? 1000 * this.hangMs / this.foregroundMs
        : this.hangReports ? this.hangRates / this.hangReports : undefined,
      scrollHitchMsPerSecond: this.hitchReports ? this.hitchRates / this.hitchReports : undefined,
    }
  }
}
