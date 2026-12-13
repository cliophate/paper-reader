import { useEffect, useState } from 'react'
import type { ReadwiseSyncStatus } from '../../shared/readwise'
import { ApiError, api } from '../api'

export function ReadwiseSettings({ onOpenConnections }: { onOpenConnections: () => void }) {
  const [status, setStatus] = useState<ReadwiseSyncStatus>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [loadFailed, setLoadFailed] = useState(false)

  useEffect(() => {
    if (busy) return
    let active = true
    let timer: ReturnType<typeof setTimeout>
    const refresh = async () => {
      try {
        const next = await api.readwiseSync()
        if (active) {
          setStatus(next)
          setLoadFailed(false)
        }
      } catch {
        if (active) setLoadFailed(true)
      } finally {
        if (active) timer = setTimeout(() => void refresh(), 2000)
      }
    }
    void refresh()
    return () => { active = false; clearTimeout(timer) }
  }, [busy])

  async function change(action: () => Promise<ReadwiseSyncStatus>) {
    setBusy(true)
    setError('')
    try {
      setStatus(await action())
    } catch (error) {
      setError(error instanceof ApiError ? error.message : 'Could not update Readwise settings.')
    } finally { setBusy(false) }
  }

  const backfill = status?.backfill
  const backfillDone = !!backfill && backfill.completed >= backfill.total
  return <section className="connection-settings" aria-label="Readwise highlights">
    <h3>Readwise</h3>
    <p className="settings-intro">Send Paper highlights and their attached notes to your Readwise library.</p>
    <div className="connection-card">
      {status && <p className="connection-help">{status.tokenConfigured ? 'Readwise connection token configured.' : <>
        Readwise connection token required. <button type="button" onClick={onOpenConnections}>Open connection settings</button>
      </>}</p>}
      <fieldset disabled={busy || !status}>
        <label className="connection-toggle">
          <input type="checkbox" checked={status?.enabled ?? false} disabled={!status?.tokenConfigured}
            onChange={event => void change(() => api.setReadwiseSync(event.target.checked))} />
          <span>Send highlights to Readwise</span>
        </label>
        <button type="button" disabled={!status?.enabled || !!backfill} onClick={() => void change(api.backfillReadwise)}>Send existing highlights</button>
      </fieldset>
      {status && <div role="status">
        {backfill && <p>{backfillDone ? 'Finished processing existing highlights.' : `Processed ${backfill.completed} of ${backfill.total} existing highlights.`}</p>}
        <p>{status.lastSyncedAt ? `Last synced ${new Date(status.lastSyncedAt).toLocaleString()}.` : 'No highlights synced yet.'}
          {status.pending > 0 && ` ${status.pending} pending.`}</p>
        {status.retryAt && <p>Retry after {new Date(status.retryAt).toLocaleString()}</p>}
      </div>}
      {error && <p role="alert">{error}</p>}
      {loadFailed && <p role="alert">Could not load Readwise settings.</p>}
      {status?.lastError && status.lastError !== error && <p role="alert">{status.lastError}</p>}
    </div>
  </section>
}
