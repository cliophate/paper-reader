import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { createHash } from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { AuthError, AuthStore, ABSOLUTE_MS, IDLE_MS, SETUP_MS, digest } from '../src/server/auth-store'
import { APP_TOKENS_VERSION, migrateAppTokens, migrateAuth } from '../src/server/auth-schema'
import { PaperDatabase } from '../src/server/db'
import { modelEnvironment } from '../src/server/model-process'

let db: DatabaseSync, store: AuthStore, now: number
const password = 'a synthetic owner password'
beforeEach(() => {
  now = 1_800_000_000_000
  db = new DatabaseSync(':memory:')
  migrateAuth(db)
  db.exec('ALTER TABLE auth_apps ADD COLUMN article_labels INTEGER NOT NULL DEFAULT 0')
  migrateAppTokens(db)
  store = new AuthStore(db, () => now)
})
afterEach(() => db.close())
const setup = async () => { const code = store.setupCode(); await store.setup(code, 'owner', password); return store.newSession('', 'test browser') }

it('backs up v34 and preserves all Reader credential fields during the v35 upgrade', async () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-app-migration-'))
  const file = path.join(directory, 'paper.sqlite')
  try {
    const initialized = new PaperDatabase(file)
    await initialized.auth.setup(initialized.auth.setupCode(), 'owner', password)
    const session = initialized.auth.newSession('', 'migration fixture')
    const live = await initialized.auth.createApp('Reader', session, true)
    const revoked = await initialized.auth.createApp('Old reader', session)
    initialized.auth.revokeApp(revoked.id)
    await initialized.auth.checkApp('owner', live.password, 'fixture')
    initialized.close()

    const previous = new DatabaseSync(file)
    const rows = previous.prepare('SELECT * FROM auth_apps ORDER BY id').all()
    previous.exec(`
      ALTER TABLE auth_apps RENAME TO current_auth_apps;
      CREATE TABLE auth_apps (id TEXT PRIMARY KEY, name TEXT NOT NULL, scope TEXT NOT NULL CHECK(scope = 'reader-sync'),
        hash TEXT NOT NULL, generation INTEGER NOT NULL DEFAULT 0, created INTEGER NOT NULL, used INTEGER, revoked INTEGER,
        article_labels INTEGER NOT NULL DEFAULT 0);
      INSERT INTO auth_apps SELECT * FROM current_auth_apps;
      DROP TABLE current_auth_apps;
      DROP TABLE auth_device_codes;
      PRAGMA user_version = 34;
    `)
    previous.close()

    const upgraded = new PaperDatabase(file)
    try {
      const sql = upgraded.greaderDatabase
      expect(sql.prepare('PRAGMA user_version').get()?.user_version).toBe(APP_TOKENS_VERSION)
      expect(sql.prepare('SELECT * FROM auth_apps ORDER BY id').all()).toEqual(rows)
      const backup = new DatabaseSync(file + '.before-app-tokens-v35', { readOnly: true })
      try {
        expect(backup.prepare('PRAGMA user_version').get()?.user_version).toBe(34)
        expect(backup.prepare('SELECT * FROM auth_apps ORDER BY id').all()).toEqual(rows)
      } finally { backup.close() }
      await expect(upgraded.auth.checkApp('owner', live.password, 'fixture')).resolves.toMatchObject({ scope: 'reader-sync', articleLabels: true })
      await expect(upgraded.auth.checkApp('owner', revoked.password, 'fixture')).rejects.toMatchObject({ status: 401 })
      const app = await upgraded.auth.createApp('Paper', session, { scope: 'paper-app' })
      expect(upgraded.auth.checkBearer(app.password)).toBe(true)
    } finally { upgraded.close() }
  } finally { fs.rmSync(directory, { recursive: true, force: true }) }
})

it('hashes Bearer credentials with SHA-256 and throttles use updates', async () => {
  await expect(store.createApp('Paper', null, { scope: 'paper-app' })).rejects.toMatchObject({ status: 403 })
  const session = await setup()
  const paper = await store.createApp('Paper', session, { scope: 'paper-app', articleLabels: true })
  const reader = await store.createApp('Reader', session, true)
  expect(db.prepare('SELECT hash FROM auth_apps WHERE id = ?').get(paper.id)?.hash).toBe(digest(paper.password))
  expect(store.apps().map(app => app.id)).toEqual([reader.id])
  expect(store.apps('paper-app')[0]).toMatchObject({ articleLabels: false, used: null })
  expect(store.checkBearer(reader.password)).toBe(false)
  expect(store.checkBearer(paper.id + '.' + 'z'.repeat(43))).toBe(false)
  await expect(store.checkApp('owner', paper.password, 'fixture')).rejects.toMatchObject({ status: 401 })
  expect(store.checkBearer(paper.password)).toBe(true)
  expect(store.apps('paper-app')[0].used).toBeNull()
  expect(store.checkBearer(paper.password, true)).toBe(true)
  const firstUse = now
  now += 59_999
  expect(store.checkBearer(paper.password, true)).toBe(true)
  expect(store.apps('paper-app')[0].used).toBe(firstUse)
  now++
  expect(store.checkBearer(paper.password, true)).toBe(true)
  expect(store.apps('paper-app')[0].used).toBe(now)
  store.revokeApp(paper.id)
  expect(store.checkBearer(paper.password)).toBe(false)
})

it('expires pending requests and approved codes, and clears both on blanket revocation', async () => {
  const session = await setup(), verifier = 'x'.repeat(43)
  const challenge = createHash('sha256').update(verifier).digest('base64url')
  const request = store.startDevice('Paper', challenge)
  expect(request.expiresAt).toBe(now + 300_000)
  now += 300_000
  expect(() => store.deviceRequest(request.requestId)).toThrow(/expired/)
  expect(() => store.approveDevice(request.requestId, session)).toThrow(/expired/)
  const started = store.startDevice('Paper', challenge)
  expect(db.prepare('SELECT id FROM auth_device_codes').all()).toEqual([{ id: started.requestId }])
  const approval = store.approveDevice(started.requestId, session)
  expect(db.prepare('SELECT code_hash FROM auth_device_codes').get()?.code_hash).toBe(digest(approval.code))
  now += 120_000
  expect(() => store.exchangeDevice(approval.code, verifier)).toThrow(/expired/)
  const pending = store.startDevice('Paper', challenge)
  const approved = store.startDevice('Paper', challenge)
  const { code } = store.approveDevice(approved.requestId, session)
  store.revokeAllApps()
  expect(() => store.deviceRequest(pending.requestId)).toThrow(/expired/)
  expect(() => store.exchangeDevice(code, verifier)).toThrow(/expired/)
})

describe('owner credentials', () => {
  it('starts off; issues expiring, replaceable, single-use setup codes with hashes only', async () => {
    expect(store.enabled()).toBe(false)
    const expired = store.setupCode(); now += SETUP_MS
    await expect(store.setup(expired, 'owner', password)).rejects.toThrow(/expired/)
    const old = store.setupCode(), code = store.setupCode()
    expect(JSON.stringify(db.prepare('SELECT * FROM auth_setup').all())).not.toContain(code)
    await expect(store.setup(old, 'owner', password)).rejects.toThrow(/expired/)
    await store.setup(code, 'owner', password)
    expect(store.enabled()).toBe(true)
    await expect(store.setup(code, 'other', password)).rejects.toThrow()
    expect(() => store.setupCode()).toThrow(/already/)
    expect(store.owner()?.password_hash).not.toContain(password)
    expect(db.prepare('SELECT * FROM auth_setup').all()).toEqual([])
  })
  it('verifies passwords, rejects unknown users, and survives concurrent setup', async () => {
    const code = store.setupCode()
    const results = await Promise.allSettled([store.setup(code, 'owner', password), store.setup(code, 'other', password)])
    expect(results.filter(result => result.status === 'fulfilled')).toHaveLength(1)
    await store.passwordLogin(store.owner()!.username, password)
    await expect(store.passwordLogin('absent', password)).rejects.toMatchObject({ status: 401 })
    await expect(store.passwordLogin(store.owner()!.username, 'wrong')).rejects.toMatchObject({ status: 401 })
  })
  it('limits failed attempts per pair and globally, expires limits, and bounds hash concurrency', async () => {
    await setup()
    const failure = () => Promise.reject(new Error('failed'))
    for (let i = 0; i < 5; i++) await expect(store.attempt('owner', 'ip', failure)).rejects.toThrow('failed')
    await expect(store.attempt('owner', 'ip', failure)).rejects.toMatchObject({ status: 429, retryAfter: 900 })
    for (let i = 0; i < 25; i++) await expect(store.attempt(`user${i}`, 'ip', failure)).rejects.toThrow('failed')
    await expect(store.attempt('new', 'new', failure)).rejects.toMatchObject({ status: 429 })
    expect(db.prepare('SELECT * FROM auth_limits').all().length).toBeLessThanOrEqual(27)
    now += 900_000
    const results = await Promise.allSettled([1, 2, 3].map(() => store.passwordLogin('owner', password)))
    expect(results.filter(result => result.status === 'rejected' && result.reason.status === 429)).toHaveLength(1)
    for (let i = 0; i < 10; i++) await store.attempt('owner', 'ip', async () => true)
    expect(Number(db.prepare("SELECT count FROM auth_limits WHERE key = 'global'").get()?.count ?? 0)).toBe(0)
  })
  it('drops released limiter rows and caps limiter storage during hash saturation', async () => {
    await setup()
    const busy = () => Promise.reject(new AuthError('Busy.', 429))
    for (let i = 0; i < 200; i++) await expect(store.attempt(`user${i}`, 'ip', busy)).rejects.toMatchObject({ status: 429 })
    expect(Number(db.prepare('SELECT COUNT(*) AS n FROM auth_limits').get()!.n)).toBe(0)
    const failure = () => Promise.reject(new Error('failed'))
    db.prepare('INSERT INTO auth_limits VALUES(?, 1, ?)').run('global', now + 900_000)
    const filler = db.prepare('INSERT INTO auth_limits VALUES(?, 1, ?)')
    for (let i = 0; i < 999; i++) filler.run(`filler${i}`, now + 900_000)
    await expect(store.attempt('fresh', 'ip', failure)).rejects.toMatchObject({ status: 429 })
    expect(Number(db.prepare('SELECT COUNT(*) AS n FROM auth_limits').get()!.n)).toBe(1000)
  })
  it('rotates sessions, expires idle and absolute sessions, logs out and signs out others', async () => {
    const first = await setup(), second = store.newSession(first, 'browser 2')
    expect(store.session(first)).toBeUndefined()
    expect(store.session(second)).toBeDefined()
    expect(db.prepare('SELECT hash FROM auth_sessions').get()!.hash).toBe(digest(second))
    expect(JSON.stringify(store.sessions())).not.toContain(second)
    const other = store.newSession('', 'other'); store.signOutOthers(second)
    expect(store.session(other)).toBeUndefined()
    now += IDLE_MS; expect(store.session(second)).toBeUndefined()
    const active = store.newSession('', 'active')
    for (let i = 0; i < 29; i++) { now += 86400_000; expect(store.session(active, true)).toBeDefined() }
    now += 86400_000; expect(store.session(active)).toBeUndefined()
    expect(ABSOLUTE_MS).toBe(30 * 86400_000)
    const last = store.newSession('', 'last'); store.logout(last); expect(store.session(last)).toBeUndefined()
  })
  it('writes session activity at most once per minute', async () => {
    const token = await setup(), created = now
    now += 59_999
    expect(store.session(token, true)).toBeDefined()
    expect(store.sessions()[0].seen).toBe(created)
    now++
    expect(store.session(token)).toBeDefined()
    expect(store.sessions()[0].seen).toBe(created)
    expect(store.session(token, true)).toBeDefined()
    expect(store.sessions()[0].seen).toBe(now)
    now += 59_999
    expect(store.session(token, true)).toBeDefined()
    expect(store.sessions()[0].seen).toBe(created + 60_000)
  })
  it('never leaves zero login methods and resets credentials without keeping other sessions', async () => {
    const token = await setup(), other = store.newSession('', 'other')
    expect(() => store.passwordEnabled(false)).toThrow(/passkey/)
    store.addPasskey({ id: 'fixture', publicKey: new Uint8Array([1]), counter: 0 }, 'Phone')
    store.passwordEnabled(false)
    await expect(store.passwordLogin('owner', password)).rejects.toMatchObject({ status: 401 })
    expect(() => store.removePasskey('fixture')).toThrow(/Keep/)
    await expect(store.recover('remove-passkeys')).rejects.toThrow(/Reset/)
    await store.changePassword(token, 'new owner', password + ' new')
    expect(store.session(other)).toBeUndefined()
    await store.passwordLogin('new owner', password + ' new')
    store.removePasskey('fixture'); expect(store.passkeys()).toEqual([])
  })
  it('binds expiring single-use challenges to purpose, session and credential revision', async () => {
    const token = await setup()
    const nonce = store.challenge('challenge', 'register', token, store.revision())
    expect(() => store.consumeChallenge(nonce, 'register', 'wrong')).toThrow()
    expect(store.consumeChallenge(nonce, 'register', token).challenge).toBe('challenge')
    expect(() => store.consumeChallenge(nonce, 'register', token)).toThrow()
    const expiring = store.challenge('challenge', 'login', 'client', store.revision())
    now += 300_000; expect(() => store.consumeChallenge(expiring, 'login', 'client')).toThrow()
    const stale = store.challenge('challenge', 'login', 'client', store.revision())
    await store.recover('revoke-all'); expect(() => store.consumeChallenge(stale, 'login', 'client')).toThrow()
  })
  it('creates scoped KDF-hashed app passwords, checks use, and revokes with generations', async () => {
    const token = await setup()
    const first = await store.createApp('Phone', token), second = await store.createApp('Tablet', token)
    expect(JSON.stringify(db.prepare('SELECT * FROM auth_apps').all())).not.toContain(first.password)
    expect(store.apps()).toHaveLength(2)
    expect(store.apps()[0]).toMatchObject({ scope: 'reader-sync', generation: 0, globalGeneration: 0, used: null })
    const used = await store.checkApp('owner', first.password, 'ip')
    expect(used.used).toBe(now)
    await expect(store.passwordLogin('owner', first.password)).rejects.toThrow()
    await expect(store.checkApp('owner', password, 'ip')).rejects.toThrow()
    store.revokeApp(first.id)
    expect(db.prepare('SELECT generation FROM auth_apps WHERE id = ?').get(first.id)!.generation).toBe(1)
    await expect(store.checkApp('owner', first.password, 'ip')).rejects.toThrow()
    await store.checkApp('owner', second.password, 'ip')
    store.revokeAllApps()
    expect(store.generation()).toBe(1); expect(store.apps()).toEqual([])
    await expect(store.checkApp('owner', second.password, 'ip')).rejects.toThrow()
    const next = await store.createApp('New phone', token)
    expect((await store.checkApp('owner', next.password, 'new ip')).globalGeneration).toBe(1)
  })
  it('recovery revokes credentials, sessions and challenges; disable requires fresh setup', async () => {
    const token = await setup(), app = await store.createApp('Phone', token)
    await store.recover('reset-password', password + ' changed')
    expect(store.session(token)).toBeUndefined(); expect(store.apps()).toEqual([])
    await expect(store.passwordLogin('owner', password)).rejects.toThrow()
    await store.passwordLogin('owner', password + ' changed')
    await expect(store.checkApp('owner', app.password, 'ip')).rejects.toThrow()
    await store.recover('disable'); expect(store.enabled()).toBe(false)
    await store.setup(store.setupCode(), 'new', password)
    expect(store.generation()).toBe(2)
  })
  it('does not allow a revoked session or recovery racing a hash to create credentials', async () => {
    const token = await setup()
    const creating = store.createApp('Phone', token); store.logout(token)
    await expect(creating).rejects.toMatchObject({ status: 401 })
    const loggingIn = store.passwordLogin('owner', password); await store.recover('revoke-all')
    await expect(loggingIn).rejects.toMatchObject({ status: 409 })
  })
  it('does not pass owner credentials or arbitrary auth variables to model processes', () => {
    const before = process.env.PAPER_OWNER_PASSWORD
    process.env.PAPER_OWNER_PASSWORD = 'synthetic-owner-secret'
    try { expect(modelEnvironment()).not.toHaveProperty('PAPER_OWNER_PASSWORD'); expect(Object.keys(modelEnvironment()).sort()).toEqual(['CI', 'HOME', 'NO_COLOR', 'PATH']) }
    finally { if (before === undefined) delete process.env.PAPER_OWNER_PASSWORD; else process.env.PAPER_OWNER_PASSWORD = before }
  })
})

it('rejects a full login challenge pool without evicting active login or registration challenges', async () => {
  const token = await setup(), revision = store.revision()
  const registration = store.challenge('registration', 'register', token, revision)
  const login = store.challenge('login', 'login', 'client', revision)
  for (let i = 1; i < 100; i++) store.challenge('other', 'login', `client-${i}`, revision)
  expect(() => store.challenge('overflow', 'login', 'extra-client', revision)).toThrow()
  expect(store.consumeChallenge(login, 'login', 'client').challenge).toBe('login')
  expect(store.consumeChallenge(registration, 'register', token).challenge).toBe('registration')
  expect(db.prepare('SELECT count(*) AS count FROM auth_challenges').get()!.count).toBe(99)
})
it('binds login challenges to their client and does not consume another client ceremony', async () => {
  const nonce = store.challenge('login', 'login', 'client', store.revision())
  expect(() => store.consumeChallenge(nonce, 'login', 'other-client')).toThrow()
  expect(store.consumeChallenge(nonce, 'login', 'client').challenge).toBe('login')
})

it('expires issuance budgets and replaces only a client or session own ceremony', async () => {
  const token = await setup(), revision = store.revision()
  for (let i = 0; i < 10; i++) store.limitChallengeIssuance('client-ip')
  expect(() => store.limitChallengeIssuance('client-ip')).toThrow()
  now += 300_000
  expect(() => store.limitChallengeIssuance('client-ip')).not.toThrow()
  expect(() => store.challenge('registration', 'register', 'invalid-session', revision)).toThrow()
  for (let i = 0; i < 110; i++) {
    store.challenge('login', 'login', 'client', revision)
    store.challenge('registration', 'register', token, revision)
  }
  expect(db.prepare('SELECT count(*) AS count FROM auth_challenges').get()!.count).toBe(2)
})
