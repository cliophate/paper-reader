import { useEffect, useState } from 'react'
import type { ReadwiseSyncStatus } from '../../shared/readwise'
import { ApiError, api } from '../api'

export function ReadwiseSettings() {
  const [status, setStatus] = useState<ReadwiseSyncStatus>()
  const [token, setToken] = useState('')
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

  async function change(action: () => Promise<ReadwiseSyncStatus>, clearInput = false) {
    setBusy(true)
    setError('')
    try {
      setStatus(await action())
      if (clearInput) setToken('')
    } catch (error) {
      setError(error instanceof ApiError ? error.message : 'Could not update Readwise settings.')
    } finally { setBusy(false) }
  }

  const backfill = status?.backfill
  const backfillDone = !!backfill && backfill.completed >= backfill.total
  return <section className="connection-settings" aria-label="Readwise highlights">
    <h3>Readwise</h3>
    <p className="settings-intro">Send Paper highlights and their attached notes to your Readwise library.</p>
    <form className="connection-card" onSubmit={event => {
      event.preventDefault()
      void change(() => api.verifyReadwise(token), true)
    }}>
      <fieldset disabled={busy || !status}>
        <p className="connection-help">Paste your <a href="https://readwise.io/access_token" target="_blank" rel="noreferrer">Readwise access token</a>. Verify checks it and saves it on this server.</p>
        <label className="connection-field">Access token
          <input type="password" autoComplete="new-password" spellCheck={false} maxLength={4096}
            autoCapitalize="none" value={token} onChange={event => setToken(event.target.value)} />
        </label>
        <button type="submit" disabled={!token.trim()}>Verify</button>
        {status?.tokenConfigured && <p className="connection-help">
          {status.tokenVerified ? 'Token verified and saved.' : 'The saved token needs verification.'}{' '}
          <button type="button" onClick={() => void change(api.clearReadwiseToken, true)}>Remove token</button>
        </p>}
        <label className="connection-toggle">
          <input type="checkbox" checked={status?.enabled ?? false} disabled={!status?.tokenVerified}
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
    </form>
  </section>
}
