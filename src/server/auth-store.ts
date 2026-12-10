import { createHash, randomBytes, randomUUID, scrypt, timingSafeEqual } from 'node:crypto'
import type { DatabaseSync } from 'node:sqlite'
import { transaction } from './transaction.js'

export const IDLE_MS = 7 * 86400_000
export const ABSOLUTE_MS = 30 * 86400_000
export const SETUP_MS = 15 * 60_000
const LIMIT_MS = 15 * 60_000
const LIMIT_ROWS = 1000
const DEVICE_REQUEST_MS = 300_000
const DEVICE_CODE_MS = 120_000
const secret = () => randomBytes(32).toString('base64url')
export const digest = (value: string) => createHash('sha256').update(value).digest('hex')
export class AuthError extends Error {
  constructor(message = 'Could not sign in.', readonly status = 400, readonly retryAfter = 0) { super(message) }
}
let hashing = 0
async function derive(password: string, salt: string): Promise<Buffer> {
  if (hashing >= 2) throw new AuthError('Try again shortly.', 429, 2)
  hashing++
  try {
    return await new Promise((resolve, reject) => scrypt(password, salt, 32, { N: 65536, r: 8, p: 1, maxmem: 96 * 1024 * 1024 }, (error, value) => error ? reject(error) : resolve(value)))
  } finally { hashing-- }
}
export async function hashPassword(password: string) {
  const salt = secret()
  return `scrypt1:${salt}:${(await derive(password, salt)).toString('hex')}`
}
const dummyHash = `scrypt1:${'0'.repeat(43)}:${'0'.repeat(64)}`
async function verifyPassword(password: string, hash = dummyHash) {
  const [version, salt, expected] = hash.split(':')
  if (version !== 'scrypt1' || !salt || !/^[a-f0-9]{64}$/.test(expected || '')) return false
  return timingSafeEqual(await derive(password, salt), Buffer.from(expected, 'hex'))
}
export function authText(value: unknown, kind: 'name' | 'username' | 'password') {
  if (typeof value !== 'string') throw new AuthError(`Enter a ${kind}.`)
  const text = kind === 'password' ? value : value.trim()
  const min = kind === 'password' ? 12 : 1
  const max = kind === 'password' ? 1024 : 80
  if (text.length < min || text.length > max || (kind !== 'password' && /[\x00-\x1f\x7f]/.test(text))) throw new AuthError(`${kind === 'password' ? 'Password' : 'Name'} must be ${min} to ${max} characters.`)
  return text
}
interface Owner { username: string; password_hash: string; password_enabled: number; user_id: string }
// id is an independent display identifier, never the cookie or its hash.
export interface Session { id: string; created: number; seen: number; agent: string }
export type AppScope = 'reader-sync' | 'paper-app'
export interface AppCredential { id: string; name: string; scope: AppScope; articleLabels: boolean; generation: number; globalGeneration: number; created: number; used: number | null }
export interface Passkey { id: string; name: string; public_key: Uint8Array; counter: number; transports: string; created: number; used: number | null }

function deviceRedirect(value: unknown) {
  if (value === undefined) return null
  const invalid = new AuthError('Use an app callback or a loopback HTTP address.')
  if (typeof value !== 'string' || value.length > 2048 || /[\s\\\x00-\x1f\x7f]/.test(value)
    || !/^[a-z][a-z0-9+.-]*:\/\/[^/?#]/i.test(value)) throw invalid
  const url = URL.parse(value)
  if (!url || url.username || url.password) throw invalid
  if (url.protocol === 'http:') {
    if (!/^http:\/\/(?:127\.0\.0\.1|localhost):[0-9]{1,5}(?:[/?#]|$)/i.test(value)) throw invalid
  } else if (['https:', 'javascript:', 'data:', 'file:', 'blob:', 'about:', 'view-source:', 'intent:', 'ftp:', 'ws:', 'wss:'].includes(url.protocol)) throw invalid
  return url.href
}

export class AuthStore {
  constructor(private db: DatabaseSync, private now = Date.now) {}
  owner() { return this.db.prepare('SELECT * FROM auth_owner WHERE id = 1').get() as unknown as Owner | undefined }
  revision() { return Number(this.db.prepare('SELECT revision FROM auth_meta WHERE id = 1').get()!.revision) }
  generation() { return Number(this.db.prepare('SELECT generation FROM auth_meta WHERE id = 1').get()!.generation) }
  enabled() { return !!this.owner() }
  assertRevision(revision: number) { if (revision !== this.revision()) throw new AuthError('Access settings changed. Try again.', 409) }
  setupCode() {
    return transaction(this.db, () => {
      if (this.enabled()) throw new AuthError('An owner already exists.', 409)
      const code = secret()
      this.db.prepare('INSERT OR REPLACE INTO auth_setup VALUES(1, ?, ?)').run(digest(code), this.now() + SETUP_MS)
      return code
    })
  }
  private validSetup(code: string) { return !!this.db.prepare('SELECT 1 FROM auth_setup WHERE id = 1 AND hash = ? AND expires > ?').get(digest(code), this.now()) && !this.enabled() }
  async setup(code: string, username: string, password: string) {
    if (!this.validSetup(code)) throw new AuthError('Setup code is invalid or expired.', 401)
    username = authText(username, 'username'); password = authText(password, 'password')
    const revision = this.revision()
    const hash = await hashPassword(password)
    return transaction(this.db, () => {
      this.assertRevision(revision)
      if (!this.validSetup(code)) throw new AuthError('Setup code is invalid or expired.', 401)
      this.db.prepare('INSERT INTO auth_owner VALUES(1, ?, ?, 1, ?)').run(username, hash, secret())
      this.db.exec('DELETE FROM auth_setup; DELETE FROM auth_sessions; DELETE FROM auth_passkeys; DELETE FROM auth_challenges; UPDATE auth_meta SET revision = revision + 1')
      return this.revision()
    })
  }
  // Reserve a failed attempt before asynchronous verification. Success releases it.
  // The global budget bounds the number of live per-user/IP buckets to 30.
  async attempt<T>(username: string, ip: string, work: () => Promise<T>): Promise<T> {
    const keys = ['global', digest(`${username.toLowerCase().slice(0, 80)}\0${ip}`)]
    const expires = transaction(this.db, () => {
      this.db.prepare('DELETE FROM auth_limits WHERE expires <= ?').run(this.now())
      // Bound limiter storage even when hash capacity rejects attempts early.
      if (!this.db.prepare('SELECT 1 FROM auth_limits WHERE key = ?').get(keys[1])
        && Number(this.db.prepare('SELECT COUNT(*) AS n FROM auth_limits').get()!.n) >= LIMIT_ROWS) throw new AuthError('Too many attempts. Try again later.', 429, Math.ceil(LIMIT_MS / 1000))
      for (const [i, key] of keys.entries()) {
        const row = this.db.prepare('SELECT * FROM auth_limits WHERE key = ?').get(key)
        if (row && Number(row.count) >= (i ? 5 : 30)) throw new AuthError('Too many attempts. Try again later.', 429, Math.max(1, Math.ceil((Number(row.expires) - this.now()) / 1000)))
      }
      return keys.map(key => {
        this.db.prepare('INSERT INTO auth_limits VALUES(?, 1, ?) ON CONFLICT(key) DO UPDATE SET count = count + 1').run(key, this.now() + LIMIT_MS)
        return Number(this.db.prepare('SELECT expires FROM auth_limits WHERE key = ?').get(key)!.expires)
      })
    })
    const release = () => transaction(this.db, () => keys.forEach((key, i) => {
      this.db.prepare('UPDATE auth_limits SET count = max(0, count - 1) WHERE key = ? AND expires = ?').run(key, expires[i])
      this.db.prepare('DELETE FROM auth_limits WHERE key = ? AND count <= 0').run(key)
    }))
    try { const result = await work(); release(); return result }
    catch (error) { if (error instanceof AuthError && error.status === 429) release(); throw error }
  }
  async passwordLogin(username: string, password: string) {
    const owner = this.owner(), revision = this.revision()
    const valid = await verifyPassword(password.slice(0, 1024), owner?.password_hash)
    this.assertRevision(revision)
    if (!valid || !owner?.password_enabled || owner.username !== username || password.length > 1024) throw new AuthError('Could not sign in.', 401)
    return revision
  }
  newSession(oldToken: string, agent: string, revision = this.revision()) {
    return transaction(this.db, () => {
      this.assertRevision(revision)
      if (!this.enabled()) throw new AuthError('Sign in first.', 401)
      this.logout(oldToken)
      this.pruneSessions()
      this.db.exec('DELETE FROM auth_sessions WHERE hash IN (SELECT hash FROM auth_sessions ORDER BY seen DESC LIMIT -1 OFFSET 99)')
      const token = secret()
      this.db.prepare('INSERT INTO auth_sessions VALUES(?, ?, ?, ?, ?)').run(digest(token), randomUUID(), this.now(), this.now(), agent.replace(/[\x00-\x1f\x7f]/g, '').slice(0, 200))
      return token
    })
  }
  session(token: string, touch = false): Session | undefined {
    if (!token) return undefined
    const now = this.now(), hash = digest(token)
    const row = this.db.prepare('SELECT id, created, seen, agent FROM auth_sessions WHERE hash = ? AND created > ? AND seen > ?').get(hash, now - ABSOLUTE_MS, now - IDLE_MS) as unknown as Session | undefined
    if (row && touch && now - row.seen >= 60_000) this.db.prepare('UPDATE auth_sessions SET seen = ? WHERE hash = ? AND seen <= ?').run(now, hash, now - 60_000)
    return row
  }
  requireSession(token: string) { if (!this.session(token)) throw new AuthError('Sign in first.', 401) }
  private pruneSessions() { this.db.prepare('DELETE FROM auth_sessions WHERE created <= ? OR seen <= ?').run(this.now() - ABSOLUTE_MS, this.now() - IDLE_MS) }
  sessions() { this.pruneSessions(); return this.db.prepare('SELECT id, created, seen, agent FROM auth_sessions ORDER BY seen DESC').all() as unknown as Session[] }
  logout(token: string) { this.db.prepare('DELETE FROM auth_sessions WHERE hash = ?').run(digest(token)) }
  revokeSession(id: string) { this.db.prepare('DELETE FROM auth_sessions WHERE id = ?').run(id) }
  signOutOthers(token: string) { this.requireSession(token); this.db.prepare('DELETE FROM auth_sessions WHERE hash != ?').run(digest(token)) }
  async changePassword(token: string, username: string, password: string) {
    this.requireSession(token)
    const revision = this.revision()
    const hash = await hashPassword(authText(password, 'password'))
    username = authText(username, 'username')
    return transaction(this.db, () => {
      this.assertRevision(revision); this.requireSession(token)
      this.db.prepare('UPDATE auth_owner SET username = ?, password_hash = ?, password_enabled = 1 WHERE id = 1').run(username, hash)
      this.db.exec('UPDATE auth_meta SET revision = revision + 1; DELETE FROM auth_challenges')
      this.signOutOthers(token)
      return this.revision()
    })
  }
  passwordEnabled(enabled: boolean) {
    transaction(this.db, () => {
      if (!enabled && !this.passkeys().length) throw new AuthError('Add a passkey before disabling password login.')
      this.db.prepare('UPDATE auth_owner SET password_enabled = ? WHERE id = 1').run(enabled ? 1 : 0)
      this.db.exec('UPDATE auth_meta SET revision = revision + 1; DELETE FROM auth_challenges')
    })
  }
  passkeys() { return this.db.prepare('SELECT * FROM auth_passkeys ORDER BY created').all() as unknown as Passkey[] }
  addPasskey(key: { id: string; publicKey: Uint8Array; counter: number; transports?: string[] }, name: string) {
    if (this.passkeys().length >= 20) throw new AuthError('Remove a passkey before adding another.')
    this.db.prepare('INSERT INTO auth_passkeys VALUES(?, ?, ?, ?, ?, ?, NULL)').run(key.id, authText(name, 'name'), key.publicKey, key.counter, JSON.stringify(key.transports || []), this.now())
  }
  registerPasskey(key: Parameters<AuthStore['addPasskey']>[0], name: string, token: string, revision: number) {
    transaction(this.db, () => {
      this.assertRevision(revision); this.requireSession(token)
      this.addPasskey(key, name)
    })
  }
  removePasskey(id: string) {
    transaction(this.db, () => {
      if (!this.owner()?.password_enabled && this.passkeys().filter(key => key.id !== id).length === 0) throw new AuthError('Keep a passkey or enable password login first.')
      this.db.prepare('DELETE FROM auth_passkeys WHERE id = ?').run(id)
      this.db.exec('UPDATE auth_meta SET revision = revision + 1; DELETE FROM auth_challenges')
    })
  }
  usePasskey(id: string, previousCounter: number, counter: number, revision: number) {
    this.assertRevision(revision)
    const result = this.db.prepare('UPDATE auth_passkeys SET counter = ?, used = ? WHERE id = ? AND counter = ?').run(counter, this.now(), id, previousCounter)
    if (!result.changes) throw new AuthError('Could not sign in.', 401)
  }
  limitChallengeIssuance(ip: string, purpose: 'passkey' | 'device-start' | 'device-exchange' = 'passkey') {
    // Successful issuance spends the budget too. No anonymous request can grow
    // the IP table beyond the global issuance budget, even behind a proxy.
    transaction(this.db, () => {
      this.db.prepare('DELETE FROM auth_limits WHERE expires <= ?').run(this.now())
      const pool = purpose === 'passkey' ? 'challenge' : purpose
      const keys = [`${pool}:global`, `${pool}:ip:${digest(ip)}`]
      for (const [i, key] of keys.entries()) {
        const row = this.db.prepare('SELECT * FROM auth_limits WHERE key = ?').get(key)
        if (row && Number(row.count) >= (i ? 10 : 100)) throw new AuthError(`Too many ${purpose === 'passkey' ? 'passkey' : 'device sign-in'} requests. Try again later.`, 429, Math.max(1, Math.ceil((Number(row.expires) - this.now()) / 1000)))
      }
      for (const key of keys) this.db.prepare('INSERT INTO auth_limits VALUES(?, 1, ?) ON CONFLICT(key) DO UPDATE SET count = count + 1').run(key, this.now() + 300_000)
    })
  }
  challenge(challenge: string, purpose: 'register' | 'login', token: string, revision: number) {
    return transaction(this.db, () => {
      this.assertRevision(revision)
      if (purpose === 'register') this.requireSession(token)
      if (!token) throw new AuthError('Passkey request expired. Try again.', 401)
      this.db.prepare('DELETE FROM auth_challenges WHERE expires <= ?').run(this.now())
      // Separate budgets for registration and login. Replace only this client's
      // previous ceremony; reject a full pool instead of evicting another client.
      this.db.prepare('DELETE FROM auth_challenges WHERE purpose = ? AND session_hash = ?').run(purpose, digest(token))
      const count = Number(this.db.prepare('SELECT count(*) AS count FROM auth_challenges WHERE purpose = ?').get(purpose)!.count)
      if (count >= 100) throw new AuthError('Too many passkey requests. Try again later.', 429, 300)
      const nonce = secret()
      this.db.prepare('INSERT INTO auth_challenges VALUES(?, ?, ?, ?, ?, ?)').run(digest(nonce), challenge, purpose, digest(token), revision, this.now() + 300_000)
      return nonce
    })
  }
  consumeChallenge(nonce: string, purpose: string, token: string) {
    const row = this.db.prepare('DELETE FROM auth_challenges WHERE hash = ? AND purpose = ? AND session_hash = ? RETURNING *').get(digest(nonce), purpose, digest(token))
    if (!token || !row || Number(row.expires) <= this.now() || Number(row.revision) !== this.revision()) throw new AuthError('Passkey request expired. Try again.', 401)
    if (purpose === 'register') this.requireSession(token)
    return { challenge: String(row.challenge), revision: Number(row.revision) }
  }
  startDevice(name: unknown, codeChallenge: unknown, redirectUri?: unknown, state?: unknown) {
    const appName = authText(name, 'name')
    if (typeof codeChallenge !== 'string' || !/^[A-Za-z0-9_-]{43,128}$/.test(codeChallenge)) throw new AuthError('Send a valid PKCE challenge.')
    if (state !== undefined && (typeof state !== 'string' || state.length > 1024 || /[\x00-\x1f\x7f]/.test(state))) throw new AuthError('Send a valid device sign-in state.')
    const redirect = deviceRedirect(redirectUri)
    return transaction(this.db, () => {
      if (!this.enabled()) throw new AuthError('Enable owner login before connecting an app.', 403)
      const now = this.now(), revision = this.revision(), requestId = randomUUID(), expiresAt = now + DEVICE_REQUEST_MS
      this.db.prepare('DELETE FROM auth_device_codes WHERE expires <= ? OR revision != ?').run(now, revision)
      if (Number(this.db.prepare('SELECT count(*) AS count FROM auth_device_codes').get()!.count) >= 100) {
        throw new AuthError('Too many device sign-in requests. Try again later.', 429, 300)
      }
      this.db.prepare('INSERT INTO auth_device_codes VALUES(?, ?, ?, ?, ?, NULL, ?, ?)')
        .run(requestId, appName, codeChallenge, redirect, state ?? null, expiresAt, revision)
      return { requestId, authorizeUrl: `/authorize?request=${requestId}`, expiresAt }
    })
  }
  private pendingDevice(id: string) {
    return this.db.prepare('SELECT name, redirect_uri, state, expires FROM auth_device_codes WHERE id = ? AND code_hash IS NULL AND expires > ? AND revision = ?')
      .get(id, this.now(), this.revision())
  }
  deviceRequest(id: string) {
    const row = this.pendingDevice(id)
    if (!row) throw new AuthError('This sign-in request has expired or was already approved.', 404)
    return { id, name: String(row.name), redirectUri: row.redirect_uri as string | null, expiresAt: Number(row.expires) }
  }
  approveDevice(id: string, token: string) {
    return transaction(this.db, () => {
      this.requireSession(token)
      const row = this.pendingDevice(id)
      if (!row) throw new AuthError('This sign-in request has expired or was already approved.', 404)
      const code = secret()
      this.db.prepare('UPDATE auth_device_codes SET code_hash = ?, expires = ? WHERE id = ?')
        .run(digest(code), this.now() + DEVICE_CODE_MS, id)
      if (!row.redirect_uri) return { code }
      const redirect = new URL(String(row.redirect_uri))
      redirect.searchParams.set('code', code)
      if (row.state !== null) redirect.searchParams.set('state', String(row.state))
      return { code, redirectUrl: redirect.href }
    })
  }
  exchangeDevice(code: unknown, codeVerifier: unknown) {
    if (typeof code !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(code)
      || typeof codeVerifier !== 'string' || !/^[A-Za-z0-9._~-]{43,128}$/.test(codeVerifier)) throw new AuthError('Send a valid device code and PKCE verifier.')
    return transaction(this.db, () => {
      const row = this.db.prepare('DELETE FROM auth_device_codes WHERE code_hash = ? AND expires > ? AND revision = ? RETURNING name, code_challenge')
        .get(digest(code), this.now(), this.revision())
      const actual = createHash('sha256').update(codeVerifier).digest('base64url')
      const expected = String(row?.code_challenge ?? '')
      if (!row || !this.enabled() || actual.length !== expected.length || !timingSafeEqual(Buffer.from(actual), Buffer.from(expected))) {
        throw new AuthError('The device code or verifier is invalid or expired.')
      }
      const name = String(row.name), id = randomUUID(), token = `${id}.${secret()}`
      this.insertApp(id, name, 'paper-app', digest(token), false)
      return { id, name, scope: 'paper-app' as const, token }
    })
  }
  // Reader API and CLI callers use the default scope.
  apps(scope: AppScope | 'all' = 'reader-sync'): AppCredential[] {
    const globalGeneration = this.generation()
    return this.db.prepare("SELECT id, name, scope, generation, created, used, article_labels AS articleLabels FROM auth_apps WHERE revoked IS NULL AND (scope = ? OR ? = 'all') ORDER BY created")
      .all(scope, scope).map(row => ({ ...row, articleLabels: Boolean(row.articleLabels), globalGeneration })) as unknown as AppCredential[]
  }
  private insertApp(id: string, name: string, scope: AppScope, hash: string, articleLabels: boolean) {
    if (Number(this.db.prepare('SELECT count(*) AS count FROM auth_apps WHERE revoked IS NULL').get()!.count) >= 100) throw new AuthError('Revoke an app credential before adding another.')
    this.db.prepare('INSERT INTO auth_apps(id, name, scope, hash, created, article_labels) VALUES(?, ?, ?, ?, ?, ?)')
      .run(id, name, scope, hash, this.now(), Number(scope === 'reader-sync' && articleLabels))
  }
  async createApp(name: string, token: string | null, options: boolean | { scope: AppScope; articleLabels?: boolean } = false) {
    name = authText(name, 'name'); if (token !== null) this.requireSession(token)
    const { scope, articleLabels = false } = typeof options === 'boolean' ? { scope: 'reader-sync' as const, articleLabels: options } : options
    if (scope === 'paper-app' && !this.enabled()) throw new AuthError('Enable owner login before connecting an app.', 403)
    const revision = this.revision(), generation = this.generation()
    const id = randomUUID(), password = `${id}.${secret()}`
    const hash = scope === 'paper-app' ? digest(password) : await hashPassword(password)
    transaction(this.db, () => {
      this.assertRevision(revision); if (token !== null) this.requireSession(token)
      if (generation !== this.generation()) throw new AuthError('Access settings changed. Try again.', 409)
      this.insertApp(id, name, scope, hash, articleLabels)
    })
    return { id, password }
  }
  checkBearer(token: string, touch = false) {
    if (!/^[a-f0-9-]{36}\.[A-Za-z0-9_-]{43}$/.test(token)) return false
    const id = token.slice(0, 36)
    const row = this.db.prepare("SELECT hash, used FROM auth_apps WHERE id = ? AND scope = 'paper-app' AND revoked IS NULL AND EXISTS (SELECT 1 FROM auth_owner WHERE id = 1)").get(id)
    const hash = Buffer.from(String(row?.hash ?? ''), 'hex')
    if (!row || hash.length !== 32 || !timingSafeEqual(Buffer.from(digest(token), 'hex'), hash)) return false
    if (touch) {
      const now = this.now()
      if (row.used === null || Number(row.used) <= now - 60_000) {
        this.db.prepare('UPDATE auth_apps SET used = ? WHERE id = ? AND revoked IS NULL AND (used IS NULL OR used <= ?)')
          .run(now, id, now - 60_000)
      }
    }
    return true
  }
  // Reader API credentials only. This never creates an owner session.
  async checkApp(username: string, password: string, ip: string, apiUsername?: string): Promise<AppCredential> {
    return this.attempt(username, ip, async () => {
      const row = this.db.prepare("SELECT * FROM auth_apps WHERE id = ? AND scope = 'reader-sync' AND revoked IS NULL").get(password.slice(0, 36))
      const generation = this.generation(), revision = this.revision()
      const valid = await verifyPassword(password.slice(0, 1024), row ? String(row.hash) : undefined)
      return transaction(this.db, () => {
        const current = row && this.apps().find(app => app.id === row.id)
        if (!valid || !current || (apiUsername === undefined ? !this.enabled() || username !== this.owner()?.username : username !== apiUsername) || generation !== this.generation() || revision !== this.revision() || current.generation !== row!.generation) throw new AuthError('Could not sign in.', 401)
        this.db.prepare('UPDATE auth_apps SET used = ? WHERE id = ?').run(this.now(), current.id)
        return { ...current, used: this.now() }
      })
    })
  }
  revokeApp(id: string) { this.db.prepare("UPDATE auth_apps SET revoked = ?, hash = '', generation = generation + 1 WHERE id = ? AND revoked IS NULL").run(this.now(), id) }
  revokeAllApps() {
    transaction(this.db, () => {
      this.db.prepare("UPDATE auth_apps SET revoked = ?, hash = '', generation = generation + 1 WHERE revoked IS NULL").run(this.now())
      this.db.exec('UPDATE auth_meta SET generation = generation + 1; DELETE FROM auth_device_codes')
    })
  }
  async recover(action: 'reset-password' | 'remove-passkeys' | 'revoke-all' | 'disable', password?: string) {
    const hash = action === 'reset-password' ? await hashPassword(authText(password, 'password')) : ''
    transaction(this.db, () => {
      if (action === 'reset-password') {
        if (!this.enabled()) throw new AuthError('No owner exists. Use setup-code first.')
        this.db.prepare('UPDATE auth_owner SET password_hash = ?, password_enabled = 1 WHERE id = 1').run(hash)
      }
      if (action === 'remove-passkeys' && this.enabled() && !this.owner()?.password_enabled) throw new AuthError('Reset the password before removing the last login method.')
      if (action === 'remove-passkeys' || action === 'disable') this.db.exec('DELETE FROM auth_passkeys')
      if (action === 'disable') {
        this.db.exec('DELETE FROM auth_owner; DELETE FROM auth_setup')
        if (this.db.prepare("SELECT 1 FROM sqlite_master WHERE name = 'greader_settings'").get()) this.db.exec('UPDATE greader_settings SET enabled = 0')
      }
      this.db.exec('DELETE FROM auth_sessions; DELETE FROM auth_challenges; DELETE FROM auth_limits; UPDATE auth_meta SET revision = revision + 1')
      this.revokeAllApps()
    })
  }
}
