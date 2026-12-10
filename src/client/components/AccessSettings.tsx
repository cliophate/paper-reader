import { useEffect, useRef, useState } from 'react'
import { startRegistration, startAuthentication } from '@simplewebauthn/browser'
import type { PublicKeyCredentialCreationOptionsJSON, PublicKeyCredentialRequestOptionsJSON } from '@simplewebauthn/browser'
import { authRequest, signOut, type AuthStatus } from '../auth'
import { clearOffline, setOfflineLocked } from '../offline'
import { ownerSignedOut, signOutKey, signOutPending } from '../offlineAccess'
import { withReplayLock } from '../offlineQueue'
import { SourceSetup } from './SourceSetup'
import { subscribeLoginReturn } from '../subscribe'

interface ReaderStatus { enabled: boolean; username: string; activeApps: number; addresses: { netNewsWire: string; readYou: string; capyReader: string } }
type AppScope = 'paper-app' | 'reader-sync'
const appScopes: Record<AppScope, string> = { 'paper-app': 'Paper app', 'reader-sync': 'Reader sync' }
interface Access {
  username: string; passwordEnabled: boolean
  passkeys: Array<{ id: string; name: string; created: number; used: number | null }>
  sessions: Array<{ id: string; created: number; seen: number; agent: string; current: boolean }>
  apps: Array<{ id: string; name: string; scope: AppScope; articleLabels: boolean; created: number; used: number | null }>
}
const date = (value: number | null) => value ? new Date(value).toLocaleString() : 'Never'
const requestIdPattern = '[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}'

export function authorizeLoginReturn(search: string) {
  const target = new URLSearchParams(search).get('returnTo') || ''
  const match = new RegExp(`^/authorize/?\\?request=(${requestIdPattern})$`, 'i').exec(target)
  return match && match[0] === target ? `/authorize?request=${match[1].toLowerCase()}` : ''
}

export function OwnerForm({ setup, username = '', onSaved }: { setup: boolean; username?: string; onSaved: () => void }) {
  const [name, setName] = useState(username), [password, setPassword] = useState(''), [code, setCode] = useState('')
  const [busy, setBusy] = useState(false), [error, setError] = useState('')
  return <form className="access-form" onSubmit={async event => {
    event.preventDefault(); setBusy(true); setError('')
    try { await authRequest(setup ? '/setup' : '/password', { username: name, password, ...(setup ? { code } : {}) }); setPassword(''); setCode(''); onSaved() }
    catch (reason) { setError((reason as Error).message) } finally { setBusy(false) }
  }}>
    {setup && <><p>Login is off. To enable it, use the setup code from Paper's startup log or run <code>npm run paper-auth -- setup-code</code> in the container. Codes expire after 15 minutes.</p><label>Setup code<input required autoComplete="off" value={code} onChange={event => setCode(event.target.value)} /></label></>}
    <label>Username<input required maxLength={80} autoComplete="username" value={name} onChange={event => setName(event.target.value)} /></label>
    <label>{setup ? 'Password' : 'New password'}<input required type="password" autoComplete="new-password" minLength={12} maxLength={1024} value={password} onChange={event => setPassword(event.target.value)} /></label>
    <p>Use at least 12 characters.{!setup && ' Saving enables password login and signs out other sessions.'}</p>
    {error && <p role="alert" className="form-error">{error}</p>}
    <button disabled={busy} type="submit">{busy ? 'Saving...' : setup ? 'Enable login' : 'Save credentials'}</button>
  </form>
}

export function LoginPage({ status, onSignedIn }: { status: AuthStatus; onSignedIn: () => void }) {
  const [username, setUsername] = useState(''), [password, setPassword] = useState('')
  const [busy, setBusy] = useState(false), [error, setError] = useState('')
  async function login(passkey: boolean) {
    setBusy(true); setError('')
    try {
      await withReplayLock(async () => {
        if (signOutPending()) throw new Error('Sign-out pending.')
        if (passkey) {
          const options = await authRequest<PublicKeyCredentialRequestOptionsJSON>('/passkeys/options', {})
          const response = await startAuthentication({ optionsJSON: options })
          await authRequest('/passkeys/verify', response)
        } else await authRequest('/login', { username, password })
        localStorage.removeItem(signOutKey)
      })
      setPassword(''); localStorage.removeItem('paper-login-required'); onSignedIn()
    } catch { setError('Could not sign in. Check your credentials or try again later. If you lost access, use the recovery command on the server.') }
    finally { setBusy(false) }
  }
  return <main className="login-page"><section className="login-card" aria-labelledby="login-title">
    <h1 id="login-title">Sign in to Paper</h1>
    {status.passwordEnabled && <form className="access-form" onSubmit={event => { event.preventDefault(); void login(false) }}>
      <label>Username<input autoFocus required autoComplete="username" value={username} onChange={event => setUsername(event.target.value)} /></label>
      <label>Password<input required type="password" autoComplete="current-password" value={password} onChange={event => setPassword(event.target.value)} /></label>
      <button type="submit" disabled={busy}>{busy ? 'Signing in...' : 'Sign in'}</button>
    </form>}
    {status.passkeys && <button autoFocus={!status.passwordEnabled} disabled={busy} onClick={() => void login(true)}>Sign in with a passkey</button>}
    {error && <p role="alert" className="form-error">{error}</p>}
  </section></main>
}

function DeviceApprovalPage({ enabled }: { enabled: boolean }) {
  const id = new URLSearchParams(location.search).get('request') || ''
  const requestId = new RegExp(`^${requestIdPattern}$`, 'i').test(id) && id.length === 36 ? id.toLowerCase() : ''
  const [request, setRequest] = useState<{ id: string; name: string; redirectUri: string | null }>()
  const [approved, setApproved] = useState<{ code: string; redirectUrl?: string }>()
  const [busy, setBusy] = useState(false), [error, setError] = useState('')
  useEffect(() => {
    if (!enabled || !requestId) return
    let active = true
    authRequest<NonNullable<typeof request>>(`/device/request/${encodeURIComponent(requestId)}`).then(
      value => { if (active) setRequest(value) },
      reason => { if (active) setError((reason as Error).message) },
    )
    return () => { active = false }
  }, [enabled, requestId])
  async function approve() {
    setBusy(true); setError('')
    try {
      const { code, redirectUrl } = await authRequest<NonNullable<typeof approved>>('/device/approve', { requestId: request!.id })
      const redirect = redirectUrl ? new URL(redirectUrl) : undefined
      // Cookies are scoped to a hostname, even when the callback uses a different port.
      const destination = redirect?.protocol === 'http:' && redirect.hostname === location.hostname ? undefined : redirectUrl
      setApproved({ code, redirectUrl: destination })
      if (destination) location.assign(destination)
    } catch (reason) { setError((reason as Error).message) } finally { setBusy(false) }
  }
  return <main className="login-page"><section className="login-card device-approval" aria-labelledby="device-title">
    <h1 id="device-title">{approved ? 'App approved' : request ? <>Allow <bdi>{request.name}</bdi> to access Paper?</> : 'Connect an app'}</h1>
    {!enabled ? <p>Enable owner login in Settings to connect an app.</p>
      : !requestId ? <p>Start sign-in again from your app.</p>
      : !request && !error ? <p role="status">Opening sign-in request...</p> : null}
    {error && <p className="form-error" role="alert">{error}</p>}
    {approved ? <div className="access-secret">
      <label>Copy this code to your app. It expires in two minutes.<input readOnly autoFocus value={approved.code} onFocus={event => event.target.select()} /></label>
      {approved.redirectUrl && <p><a href={approved.redirectUrl}>Open app</a></p>}
    </div> : request && <div>
      {request.redirectUri && <p>Callback <bdi>{request.redirectUri}</bdi></p>}
      <div className="access-actions">
        <button disabled={busy} onClick={() => void approve()}>{busy ? 'Approving...' : 'Approve'}</button>
        <button disabled={busy} onClick={() => location.replace('/')}>Cancel</button>
      </div>
    </div>}
    {(!enabled || !requestId || (!request && error)) && <a href="/">Go to Paper</a>}
  </section></main>
}

export function AuthBoundary({ children }: { children: React.ReactNode }) {
  const [status, setStatus] = useState<AuthStatus | null>(null), [error, setError] = useState('')
  const requestVersion = useRef(0)
  const authorizePage = /^\/authorize\/?$/i.test(location.pathname)
  const load = async () => {
    const version = ++requestVersion.current
    try {
      const value = await authRequest<AuthStatus>('/status')
      if (version !== requestVersion.current) return
      if (!value.enabled && !signOutPending()) localStorage.removeItem(signOutKey)
      if (ownerSignedOut()) value.authenticated = false
      setOfflineLocked(value.enabled && !value.authenticated)
      if (value.enabled && !value.authenticated) { await withReplayLock(clearOffline); localStorage.setItem('paper-login-required', 'true') }
      if (version !== requestVersion.current) return
      if (value.authenticated || !value.enabled) localStorage.removeItem('paper-login-required')
      localStorage.setItem('paper-login-enabled', String(value.enabled))
      const destination = location.pathname === '/login' ? authorizeLoginReturn(location.search) || subscribeLoginReturn(location.search) : ''
      if (destination && (value.authenticated || !value.enabled)) { location.replace(destination); return }
      if (authorizePage && value.enabled && !value.authenticated) {
        location.replace(`/login?returnTo=${encodeURIComponent(location.pathname + location.search)}`)
        return
      }
      setStatus(value); setError('')
    } catch {
      if (version !== requestVersion.current) return
      // Existing installations retain offline reading. Once login is enabled,
      // an unreachable server cannot prove that a saved session is still valid.
      if (localStorage.getItem('paper-login-enabled') !== 'true' && localStorage.getItem('paper-login-required') !== 'true') {
        setStatus({ enabled: false, authenticated: false, passwordEnabled: false, passkeys: false })
      } else { setStatus(null); setError('Connect to Paper to sign in.'); setOfflineLocked(true) }
    }
  }
  useEffect(() => {
    void load()
    const expired = () => { setStatus({ enabled: true, authenticated: false, passwordEnabled: true, passkeys: true }); void load() }
    const visible = () => { if (document.visibilityState === 'visible') void load() }
    window.addEventListener('paper-login-required', expired)
    document.addEventListener('visibilitychange', visible)
    const timer = window.setInterval(() => { if (document.visibilityState === 'visible') void load() }, 60_000)
    return () => { requestVersion.current++; window.removeEventListener('paper-login-required', expired); document.removeEventListener('visibilitychange', visible); clearInterval(timer) }
  }, [])
  if (signOutPending()) return <main className="login-page"><section className="login-card">
    <h1>Sign in to Paper</h1>
    <p role="status">Paper couldn't end your server session yet. It will keep retrying until you're signed out.</p>
  </section></main>
  if (!status) return <main className="login-page"><section className="login-card"><p role="status">{error || 'Opening Paper...'}</p>{error && <button onClick={() => void load()}>Try again</button>}</section></main>
  if (status.enabled && !status.authenticated) return <LoginPage status={status} onSignedIn={() => void load()} />
  if (authorizePage) return <DeviceApprovalPage enabled={status.enabled} />
  if (status.setup) return <SourceSetup initial={status.setup} onSaved={() => void load()} />
  return children
}

export function AccessSettings() {
  const [reader, setReader] = useState<ReaderStatus | null>(null), [apiUsername, setApiUsername] = useState('')
  const [access, setAccess] = useState<Access | null>(null), [enabled, setEnabled] = useState<boolean | null>(null)
  const [error, setError] = useState(''), [busy, setBusy] = useState(false), [message, setMessage] = useState('')
  const [keyName, setKeyName] = useState(''), [appName, setAppName] = useState('')
  const [appScope, setAppScope] = useState<AppScope>('paper-app')
  const [appSecret, setAppSecret] = useState<{ value: string; label: 'token' | 'password' }>()
  const [articleLabels, setArticleLabels] = useState(false)
  const load = async () => { const status = await authRequest<AuthStatus & { reader?: ReaderStatus }>('/status'); setEnabled(status.enabled); if (status.reader) { setReader(status.reader); setApiUsername(status.reader.username) } if (status.enabled) setAccess(await authRequest<Access>('/access')) }
  useEffect(() => { void load().catch(reason => setError((reason as Error).message)) }, [])
  const run = async (work: () => Promise<unknown>, success = 'Saved.') => {
    setBusy(true); setError(''); setMessage('')
    try { await work(); await load(); setMessage(success) } catch (reason) { setError((reason as Error).message) } finally { setBusy(false) }
  }
  return <section className="settings-page access-settings">
    <header><h3>Access</h3><p>One owner for this Paper library. An authenticated proxy can stay in front of Paper.</p></header>
    {error && <p className="form-error" role="alert">{error}</p>}
    <p>With login on, Paper needs a connection to open. Saved offline articles cannot be opened while signed out.</p>
    <p role="status">{message}</p>
    {enabled === false && <OwnerForm setup onSaved={() => { localStorage.setItem('paper-login-enabled', 'true'); location.assign('/') }} />}
    {access && <>
      <h4>Owner credentials</h4><OwnerForm setup={false} username={access.username} onSaved={() => void load()} />
      <label className="access-toggle"><input type="checkbox" checked={access.passwordEnabled} disabled={busy || (!access.passkeys.length && access.passwordEnabled)} onChange={event => void run(() => authRequest('/password/enabled', { enabled: event.target.checked }))} /> Allow password login</label>
      <h4>Passkeys</h4>
      <form className="access-form" onSubmit={event => { event.preventDefault(); void run(async () => {
        const options = await authRequest<PublicKeyCredentialCreationOptionsJSON>('/passkeys/register/options', {})
        const response = await startRegistration({ optionsJSON: options })
        await authRequest('/passkeys/register/verify', { response, name: keyName }); setKeyName('')
      }, 'Passkey added.') }}>
        <label>Passkey name<input required maxLength={80} value={keyName} onChange={event => setKeyName(event.target.value)} placeholder="Phone" /></label>
        <button disabled={busy}>Add passkey</button>
      </form>
      <div className="settings-list">{access.passkeys.map(key => <article className="settings-list-row" key={key.id}><div><strong>{key.name}</strong><span>Added {date(key.created)} · Last used {date(key.used)}</span></div><button disabled={busy || (!access.passwordEnabled && access.passkeys.length === 1)} aria-label={`Remove passkey ${key.name}`} onClick={() => { if (confirm(`Remove passkey ${key.name}?`)) void run(() => authRequest(`/passkeys/${encodeURIComponent(key.id)}`, undefined, 'DELETE')) }}>Remove</button></article>)}</div>
      <h4>Sessions</h4><div className="access-actions"><button disabled={busy} onClick={() => void run(signOut)}>Sign out</button><button disabled={busy} onClick={() => void run(() => authRequest('/sessions/sign-out-others', {}), 'Other sessions signed out.')}>Sign out other sessions</button></div>
      <div className="settings-list">{access.sessions.map(session => <article className="settings-list-row" key={session.id}>
        <div><strong>{session.current ? 'This session' : 'Other session'}</strong><span>{session.agent || 'Unknown browser'}</span><span>Created {date(session.created)} · Last seen {date(session.seen)}</span></div>
        <button disabled={busy} aria-label={`Sign out ${session.current ? 'this session' : session.agent || 'other session'}`}
          onClick={() => void run(session.current ? signOut : () => authRequest(`/sessions/${session.id}`, undefined, 'DELETE'), 'Session signed out.')}>Sign out</button>
      </article>)}</div>
      <h4>App access</h4><p>Use a Paper app token for native Paper apps or a Reader sync password for Google Reader clients.</p>
      <form className="access-form" onSubmit={event => { event.preventDefault(); void run(async () => {
        const body = { name: appName, scope: appScope, articleLabels }
        if (appScope === 'paper-app') {
          const result = await authRequest<{ token: string }>('/apps', body)
          setAppSecret({ value: result.token, label: 'token' })
        } else {
          const result = await authRequest<{ password: string }>('/apps', body)
          setAppSecret({ value: result.password, label: 'password' })
        }
        setAppName(''); setArticleLabels(false)
      }, 'App credential created.') }}>
        <label>App name<input required maxLength={80} value={appName} onChange={event => setAppName(event.target.value)} placeholder="Phone reader" /></label>
        <label>Scope<select value={appScope} onChange={event => setAppScope(event.target.value as AppScope)}>
          <option value="paper-app">Paper app</option><option value="reader-sync">Reader sync</option>
        </select></label>
        {appScope === 'reader-sync' && <>
          <label className="access-toggle"><input type="checkbox" checked={articleLabels} onChange={event => setArticleLabels(event.target.checked)} /> Article labels</label>
          <p>Some apps show article labels as folders.</p>
        </>}
        <button disabled={busy}>Create {appScope === 'paper-app' ? 'app token' : 'app password'}</button>
      </form>
      {appSecret && <div className="access-secret"><label>Copy this {appSecret.label} now. Paper shows it once.<input readOnly autoFocus value={appSecret.value} onFocus={event => event.target.select()} /></label><div className="access-actions"><button onClick={() => void navigator.clipboard.writeText(appSecret.value).then(() => setMessage('Copied.'), () => setError(`Select and copy the ${appSecret.label} above.`))}>Copy {appSecret.label}</button><button onClick={() => setAppSecret(undefined)}>Done</button></div></div>}
      <div className="settings-list">{access.apps.map(app => <article className="settings-list-row" key={app.id}>
        <div><strong>{app.name}</strong><span>{appScopes[app.scope]}{app.scope === 'reader-sync' && ` · Article labels ${app.articleLabels ? 'on' : 'off'}`} · Created {date(app.created)} · Last used {date(app.used)}</span></div>
        <button disabled={busy} aria-label={`Revoke access for ${app.name}`} onClick={() => { if (confirm(`Revoke access for ${app.name}?`)) void run(() => authRequest(`/apps/${app.id}`, undefined, 'DELETE')) }}>Revoke</button>
      </article>)}</div>
      <button disabled={busy || !access.apps.length} onClick={() => { if (confirm('Revoke access for every app?')) void run(async () => { await authRequest('/apps', undefined, 'DELETE'); setAppSecret(undefined) }) }}>Revoke all app access</button>
    </>}
    {reader && <>
      <h4>Reader apps</h4>
      <p>API {reader.enabled ? 'enabled' : 'disabled'}. {reader.activeApps} active app passwords.</p>
      {access ? <form className="access-form" onSubmit={event => { event.preventDefault(); void run(() => authRequest('/reader', { enabled: reader.enabled, username: apiUsername })) }}>
        <label>API username<input required maxLength={80} value={apiUsername} onChange={event => setApiUsername(event.target.value)} /></label>
        <label className="access-toggle"><input type="checkbox" checked={reader.enabled} disabled={busy} onChange={event => void run(() => authRequest('/reader', { enabled: event.target.checked, username: apiUsername }))} /> Enable reader apps</label>
        <button disabled={busy}>Save API username</button>
      </form> : <>
        <p>With login off, the network or proxy protects the web UI. Reader apps still need app passwords. Manage them in the container CLI.</p>
        <pre>npm run paper-auth -- app-password create &lt;name&gt;{'\n'}npm run paper-auth -- reader-api enable &lt;username&gt;{'\n'}npm run paper-auth -- reader-api disable</pre>
        <p>API username: {reader.username || 'Not configured'}</p>
      </>}
      <p>Choose FreshRSS in each app. Use the API username and its app password. In standalone mode, apps can import subscriptions from OPML and mark a whole stream as read.</p>
      <p>NetNewsWire: <code>{reader.addresses.netNewsWire}</code></p>
      <p>Read You: <code>{reader.addresses.readYou}</code></p>
      <p>Capy Reader: <code>{reader.addresses.capyReader}</code></p>
    </>}
  </section>
}
