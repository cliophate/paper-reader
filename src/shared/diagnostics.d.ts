export type DiagnosticsRange = 7 | 30 | 90
export type DiagnosticType = 'crash' | 'hang' | 'diskWrite' | 'cpuException'

export interface DiagnosticClient {
  platform: 'ipados'
  appVersion: string
  build: string
  os: string
  model: string
  installId: string
}

export interface DiagnosticTiming {
  count: number
  p50Ms: number
  p90Ms: number
  maxMs: number
}

export interface DiagnosticUsageDay {
  day: string
  counts: Record<string, number>
  timings: Record<string, DiagnosticTiming>
}

export interface MetricHighlights {
  launchP50Ms?: number
  launchP90Ms?: number
  hangRateMsPerSecond?: number
  scrollHitchMsPerSecond?: number
  peakMemoryBytes?: number
  cpuTimeMs?: number
  gpuTimeMs?: number
}

export interface DiagnosticVersion {
  appVersion: string
  lastSeen: string
  timings: Record<string, DiagnosticTiming>
  diagnostics: Record<DiagnosticType, number>
  metrics: MetricHighlights
}

export interface DiagnosticsSummary {
  days: DiagnosticsRange
  usage: DiagnosticUsageDay[]
  diagnostics: Array<{ day: string; appVersion: string; counts: Record<DiagnosticType, number> }>
  versions: DiagnosticVersion[]
}

export interface DiagnosticIncident {
  type: DiagnosticType
  appVersion: string
  build: string
  os: string
  model: string
  callStackTree?: Record<string, unknown> | null
}

export interface DiagnosticReport {
  id: number
  receivedAt: string
  incidents: DiagnosticIncident[]
}

export interface DiagnosticsSettings {
  acceptAppDiagnostics: boolean
}
