import { useEffect, useState } from 'react'
import { api } from '../api'
import { Icon } from './Icon'
import type {
  DiagnosticReport, DiagnosticsRange, DiagnosticsSummary, DiagnosticType, DiagnosticVersion, MetricHighlights,
} from '../../shared/diagnostics'
import './DiagnosticsSettings.css'

const incidentLabels: Record<DiagnosticType, string> = {
  crash: 'Crash', hang: 'Hang', diskWrite: 'Disk write exception', cpuException: 'CPU exception',
}
const timingLabels: Record<string, string> = {
  launchToList: 'Launch to list', articleOpen: 'Open article', listLoad: 'Load list',
  syncDuration: 'Sync', fullArticleFetch: 'Fetch full article',
}
const metrics: Array<[keyof MetricHighlights, string, string, number]> = [
  ['launchP50Ms', 'Launch p50', 'ms', 1],
  ['launchP90Ms', 'Launch p90', 'ms', 1],
  ['hangRateMsPerSecond', 'Hang time', 'ms/s', 1],
  ['scrollHitchMsPerSecond', 'Scroll hitch time', 'ms/s', 1],
  ['peakMemoryBytes', 'Peak memory', 'MB', 1e6],
  ['cpuTimeMs', 'Total CPU time', 's', 1000],
  ['gpuTimeMs', 'Total GPU time', 's', 1000],
]
const number = new Intl.NumberFormat(undefined, { maximumFractionDigits: 2 })
const date = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', timeZone: 'UTC' })
const timestamp = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' })

function readableName(name: string) {
  return name[0].toUpperCase() + name.slice(1).replace(/[A-Z]/g, letter => ' ' + letter.toLowerCase())
}

function UsageChart({ usage }: { usage: DiagnosticsSummary['usage'] }) {
  const totals = new Map<string, number>()
  for (const { counts } of usage) {
    for (const [name, count] of Object.entries(counts)) totals.set(name, (totals.get(name) ?? 0) + count)
  }
  const top = [...totals].filter(([, count]) => count > 0).sort(([a, first], [b, second]) => second - first || a.localeCompare(b)).slice(0, 5)
  if (!top.length) return <p className="diagnostics-empty">No usage in this period.</p>
  const peak = Math.max(...usage.flatMap(({ counts }) => top.map(([name]) => counts[name] ?? 0)))
  const yMax = 36
  const gap = 1
  const slot = 360 / usage.length
  return <>
    <div className="diagnostics-usage">
      <div className="diagnostics-usage-axis"><span>{date.format(new Date(usage[0].day))}</span><span>{date.format(new Date(usage.at(-1)!.day))}</span></div>
      {top.map(([name, total]) => <div key={name} className="diagnostics-usage-row">
        <span>{readableName(name)}</span>
        <svg viewBox={`0 0 360 ${yMax}`} preserveAspectRatio="none" role="img" aria-label={`Daily counts for ${readableName(name).toLowerCase()}`}>
          <line x1="0" x2="360" y1={yMax - 0.5} y2={yMax - 0.5} />
          {usage.map(({ day, counts }, index) => {
            const count = counts[name] ?? 0
            if (!count) return null
            const height = Math.max(1, count / peak * yMax)
            return <rect key={day} x={index * slot} width={slot - gap} y={yMax - height} height={height}>
              <title>{day} · {number.format(count)}</title>
            </rect>
          })}
        </svg>
        <strong>{number.format(total)}</strong>
      </div>)}
    </div>
    <details className="diagnostics-daily">
      <summary>Daily counts</summary>
      <div className="diagnostics-table-scroll" tabIndex={0} role="region" aria-label="Daily counts table">
        <table>
          <thead><tr><th scope="col">Date</th>{top.map(([name]) => <th key={name} scope="col">{readableName(name)}</th>)}</tr></thead>
          <tbody>{usage.map(({ day, counts }) => <tr key={day}><th scope="row">{date.format(new Date(day))}</th>
            {top.map(([name]) => <td key={name}>{number.format(counts[name] ?? 0)}</td>)}</tr>)}</tbody>
        </table>
      </div>
    </details>
  </>
}

function Bar({ value, max, inner }: { value: number; max: number; inner?: number }) {
  return <div className="diagnostics-bar" aria-hidden="true">
    <span style={{ width: `${100 * value / max}%` }} />
    {inner !== undefined && <span className="diagnostics-bar-inner" style={{ width: `${100 * inner / max}%` }} />}
  </div>
}

function VersionCharts({ versions }: { versions: DiagnosticVersion[] }) {
  if (!versions.length) return <p className="diagnostics-empty">No app versions in this period.</p>
  const timingMax = new Map<string, number>()
  const metricMax = new Map<keyof MetricHighlights, number>()
  let reportMax = 1
  for (const version of versions) {
    for (const [name, timing] of Object.entries(version.timings)) timingMax.set(name, Math.max(timingMax.get(name) ?? 1, timing.p90Ms))
    for (const [key] of metrics) metricMax.set(key, Math.max(metricMax.get(key) ?? 1, version.metrics[key] ?? 0))
    reportMax = Math.max(reportMax, ...Object.values(version.diagnostics))
  }
  return <div className="diagnostics-versions">
    {versions.map(version => <article key={version.appVersion} className="diagnostics-version">
      <header><h5>{version.appVersion}</h5><span>Last seen <time dateTime={version.lastSeen}>{date.format(new Date(version.lastSeen))}</time></span></header>
      <div className="diagnostics-version-grid">
        <div>
          <h6>Timing estimates</h6>
          {!Object.keys(version.timings).length && <p className="diagnostics-empty">No timings.</p>}
          <dl>{Object.entries(timingLabels).map(([name, label]) => {
            const timing = version.timings[name]
            return timing && <div key={name}>
              <dt>{label}</dt>
              <dd><span>p50 <strong>{number.format(timing.p50Ms)}</strong> / p90 <strong>{number.format(timing.p90Ms)}</strong> ms</span>
                <Bar value={timing.p90Ms} max={timingMax.get(name)!} inner={timing.p50Ms} /></dd>
            </div>
          })}</dl>
        </div>
        <div>
          <h6>Diagnostic counts</h6>
          <dl>{Object.entries(version.diagnostics).map(([type, count]) => <div key={type}>
            <dt>{incidentLabels[type as DiagnosticType]}</dt>
            <dd><strong>{number.format(count)}</strong><Bar value={count} max={reportMax} /></dd>
          </div>)}</dl>
        </div>
        <div>
          <h6>MetricKit highlights</h6>
          {Object.keys(version.metrics).length === 0 && <p className="diagnostics-empty">No metrics.</p>}
          <dl>{metrics.map(([key, label, unit, divisor]) => {
            const value = version.metrics[key]
            return value !== undefined && <div key={key}>
              <dt>{label}</dt><dd><span><strong>{number.format(value / divisor)}</strong> {unit}</span>
                <Bar value={value} max={metricMax.get(key)!} /></dd>
            </div>
          })}</dl>
        </div>
      </div>
    </article>)}
  </div>
}

type StackObject = Record<string, unknown>

function stackObjects(value: unknown): StackObject[] {
  return Array.isArray(value) ? value.filter(item => item && typeof item === 'object' && !Array.isArray(item)) : []
}

function binary(frame: StackObject) {
  return typeof frame.binaryName === 'string' ? frame.binaryName : 'Unknown binary'
}

function frameLabel(frame: StackObject) {
  const symbol = frame.symbolName ?? frame.symbol
  if (typeof symbol === 'string' && symbol) return symbol
  if (typeof frame.offsetIntoBinaryTextSegment === 'number') return '+0x' + frame.offsetIntoBinaryTextSegment.toString(16)
  if (typeof frame.address === 'number') return '0x' + frame.address.toString(16)
  if (typeof frame.address === 'string' && frame.address) return frame.address
  return 'Unknown frame'
}

function FrameTree({ frames, depth = 0 }: { frames: StackObject[]; depth?: number }) {
  if (!frames.length) return null
  return <ul className={depth > 4 ? 'diagnostics-frame-tree compact' : 'diagnostics-frame-tree'}>
    {frames.map((root, index) => {
      const name = binary(root)
      const group = [root]
      let children = stackObjects(root.subFrames)
      // Collapse only a linear run. Each fork keeps its original position.
      while (children.length === 1 && binary(children[0]) === name) {
        group.push(children[0])
        children = stackObjects(children[0].subFrames)
      }
      const own = /^(?:paper(?:\.debug\.dylib|\.app\/Paper)?|io\.github\.cliophate\.paper)$/i.test(name)
      return <li key={index}>
        <div className={own ? 'diagnostics-binary own' : 'diagnostics-binary'}>
          <strong>{name}{own && <span>Paper app</span>}</strong>
          <ol>{group.map((frame, index) => <li key={index}><code>{frameLabel(frame)}</code></li>)}</ol>
        </div>
        <FrameTree frames={children} depth={depth + 1} />
      </li>
    })}
  </ul>
}

function CallStack({ tree }: { tree?: StackObject | null }) {
  const stacks = stackObjects(tree?.callStacks)
  const first = Math.max(0, stacks.findIndex(stack => stack.threadAttributed === true))
  const [expanded, setExpanded] = useState(first)
  if (!stacks.length) return <p className="diagnostics-empty">MetricKit supplied no call stack.</p>
  return <div className="diagnostics-stacks">
    {stacks.map((stack, index) => {
      const open = expanded === index
      const frames = stackObjects(stack.callStackRootFrames)
      return <div key={index}>
        <button type="button" className="settings-refresh" aria-expanded={open} onClick={() => setExpanded(open ? -1 : index)}>
          {tree?.callStackPerThread === false ? 'Stack' : 'Thread'} {index + 1}
          {stack.threadAttributed === true && <span>Attributed</span>}
        </button>
        {open && (frames.length ? <FrameTree frames={frames} /> : <p className="diagnostics-empty">No frames.</p>)}
      </div>
    })}
  </div>
}

function ReportDetail({ report, index }: { report: number; index: number }) {
  const [result, setResult] = useState<DiagnosticReport>()
  const [loading, setLoading] = useState(true)
  const [failed, setFailed] = useState(false)
  const [retry, setRetry] = useState(0)
  useEffect(() => {
    const controller = new AbortController()
    api.diagnosticsReports(controller.signal, report).then(([row]) => setResult(row), () => {
      if (!controller.signal.aborted) setFailed(true)
    }).finally(() => { if (!controller.signal.aborted) setLoading(false) })
    return () => controller.abort()
  }, [report, retry])
  if (loading) return <p role="status" className="diagnostics-empty">Loading call stack…</p>
  if (failed) return <div className="diagnostics-stack-error"><p role="alert">Could not load the call stack.</p>
    <button className="settings-refresh" onClick={() => { setFailed(false); setLoading(true); setRetry(retry + 1) }}>Retry</button></div>
  if (!result?.incidents[index]) return <p className="diagnostics-empty">This report has expired.</p>
  return <CallStack tree={result.incidents[index].callStackTree} />
}

export function DiagnosticsSettings() {
  const [days, setDays] = useState<DiagnosticsRange>(30)
  const [reload, setReload] = useState(0)
  const [accept, setAccept] = useState<boolean>()
  const [saving, setSaving] = useState(false)
  const [summary, setSummary] = useState<DiagnosticsSummary>()
  const [reports, setReports] = useState<DiagnosticReport[]>()
  const [loadError, setLoadError] = useState('')
  const [summaryError, setSummaryError] = useState('')
  const [saveError, setSaveError] = useState('')
  const [openReport, setOpenReport] = useState('')
  useEffect(() => {
    const controller = new AbortController()
    Promise.all([api.diagnosticsSettings(controller.signal), api.diagnosticsReports(controller.signal)])
      .then(([settings, reports]) => {
        setAccept(settings.acceptAppDiagnostics)
        setReports(reports)
      }, () => { if (!controller.signal.aborted) setLoadError('Could not load diagnostics settings or recent reports.') })
    return () => controller.abort()
  }, [reload])
  useEffect(() => {
    const controller = new AbortController()
    api.diagnosticsSummary(days, controller.signal).then(setSummary, () => {
      if (!controller.signal.aborted) setSummaryError('Could not load the diagnostics summary.')
    })
    return () => controller.abort()
  }, [days, reload])

  async function save(next: boolean) {
    setSaving(true)
    setSaveError('')
    try { setAccept((await api.saveDiagnosticsSettings(next)).acceptAppDiagnostics) }
    catch { setSaveError('Could not save diagnostics settings.') }
    finally { setSaving(false) }
  }

  return <section className="settings-page diagnostics-settings">
    <header>
      <div><h3>Diagnostics</h3><p>App usage, timings and MetricKit reports. Paper keeps them on this server for 90 days.</p></div>
      <button className="settings-refresh" disabled={saving} onClick={() => {
        setLoadError(''); setSummaryError(''); setReload(reload + 1)
      }}><Icon name="refresh" /> Refresh</button>
    </header>
    <label className="diagnostics-switch">
      <input type="checkbox" checked={accept ?? false} disabled={accept === undefined || saving}
        onChange={event => void save(event.currentTarget.checked)} />
      <span>Accept app diagnostics</span>
    </label>
    {loadError && <p className="form-error" role="alert">{loadError}</p>}
    {saveError && <p className="form-error" role="alert">{saveError}</p>}
    {accept === false && <p className="diagnostics-empty">Uploads are off. Saved reports still expire after 90 days.</p>}
    <section className="diagnostics-section">
      <div className="diagnostics-section-heading">
        <h4>Daily usage</h4>
        <div className="diagnostics-range" role="group" aria-label="Summary date range">
          {([7, 30, 90] as const).map(range => <button key={range} type="button" aria-pressed={days === range}
            onClick={() => { setSummaryError(''); setDays(range) }}>{range} days</button>)}
        </div>
      </div>
      {summaryError && <p className="form-error" role="alert">{summaryError}</p>}
      {summary?.days === days ? <UsageChart usage={summary.usage} />
        : !summaryError && <p role="status" className="diagnostics-empty">Loading summary…</p>}
    </section>
    <section className="diagnostics-section">
      <h4>Recent reports</h4>
      {!reports?.length && !loadError && <p className="diagnostics-empty">{reports ? 'No recent reports.' : 'Loading reports…'}</p>}
      {reports?.map(report => report.incidents.map((incident, index) => {
        const key = `${report.id}-${index}`
        const open = key === openReport
        return <article className="diagnostics-report" key={key}>
          <button type="button" aria-expanded={open} onClick={() => setOpenReport(open ? '' : key)}>
            <span className="diagnostics-report-name"><strong>{incidentLabels[incident.type]}</strong><span>Paper {incident.appVersion}, build {incident.build}</span></span>
            <span className="diagnostics-report-meta"><time dateTime={report.receivedAt}>{timestamp.format(new Date(report.receivedAt))}</time>
              <span>{incident.model}, {incident.os}</span></span>
            <Icon name="chevron" />
          </button>
          {open && <ReportDetail report={report.id} index={index} />}
        </article>
      }))}
    </section>
    <section className="diagnostics-section">
      <h4>By app version</h4>
      {summary?.days === days && <VersionCharts versions={summary.versions} />}
    </section>
  </section>
}
