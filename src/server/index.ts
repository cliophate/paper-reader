import { diagnosticsRouter, diagnosticsSettingsRouter } from './diagnostics-routes.js'
import { ViewConflict } from './saved-views.js'
import { ArticleRuleError, ruleQuery } from './article-rules.js'
import { displayFeedUrl, displayFeedTitle } from './feed-url-display.js'
import { ReadingPreferenceConflict } from './reading-preference-store.js'
import { validReadingWrite } from './reading-preference-values.js'
import { AiLimitError, AiPolicyError } from './ai-activity.js'
import { labelId } from './greader-labels.js'
import { GreaderAuth, ReaderError } from './greader-auth.js'
import { greaderRoutes } from './greader-routes.js'
import { RetentionService } from './retention.js'
import { AnnotationError } from './annotations.js'
import { retentionRouter } from './retention-routes.js'
import { AuthConnections } from './auth-connections.js'
import { cookie } from './auth-routes.js'
import { resolveFeedRepair } from './feed-maintenance.js'
import { privateFeedRef, subscriptionUrl } from './subscription-url.js'
import { feedCheckRouter } from './feed-check-routes.js'
import { withRequestSignal } from './request-signal.js'
import { AI_UNAVAILABLE, warnUnsafeAi } from './ai-client.js'
import { StateConflictError, UndoExpiredError } from './state-errors.js'
import { organizationRouter } from './organization-routes.js'
import { sendConditionalJson } from './response-headers.js'
import { openApi, serverVersion } from './openapi.js'
import { ACTIVE_WINDOW, ARCHIVE_AFTER } from './pulse-rules.js'
import crypto from 'node:crypto'
import { once } from 'node:events'
import { setImmediate as nextTurn } from 'node:timers/promises'
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http'
import type { Socket } from 'node:net'
import express, { type NextFunction, type Request, type Response } from 'express'
import { BriefingGenerationError, BriefingService } from './briefing.js'
import type { BriefingGenerationStatus } from '../shared/briefings.js'
import { Webhooks } from './webhooks.js'
import { webhookRoutes } from './webhook-routes.js'
import { PushDevices } from './push-devices.js'
import { BriefingDelivery } from './briefing-delivery.js'
import { sendSmtp, SmtpError } from './smtp.js'
import { createAiChatModel, providerConfigured, providerAvailability, runAiBatch, aiEnabled } from './ai-provider.js'
import { testOpenaiConnection } from './openai.js'
import { BriefingLibraryService, BriefingReadError } from './briefing-library.js'
import { DiscussionService, discussionSource } from './discussion.js'
import { CollectionDiscussionError } from './collection-discussion.js'
import { HeadlineService } from './headlines.js'
import { openRuntimeStorage } from './runtime-storage.js'
import { StandaloneBackend } from './standalone-backend.js'
import { StandaloneRuntime } from './standalone-runtime.js'
import { localImportStore } from './subscription-import-local.js'
import { asyncRoute, drainRequests } from './request-work.js'
import { ConnectionSettings, SettingsValidationError } from './connections.js'
import { KirbyPublisher } from './kirby.js'
import { PaperRepository, switchingEntrySource } from './repository.js'
import { serveClient, webAccess } from './web-access.js'
import { savedSource } from './reader-source.js'
import { mountSourceRoutes } from './source-routes.js'
import { subscriptionList } from './opml.js'
import { previewFeed } from './feed-repair.js'
import { FeedHttpError } from './feed-http.js'
import { FeedIconService } from './feed-icons.js'
import { feedIconPath, FEED_ICON_TYPES } from './feed-icon-format.js'
import { FEED_ICON_CACHE_SECONDS } from './feed-icon-store.js'
import { subscriptionToolsRoutes } from './subscription-tools-routes.js'
import { freshRssImportStore } from './subscription-import-freshrss.js'
import { minifluxImportStore } from './subscription-import-miniflux.js'
import { discoveryTransport } from './discovery-transport.js'
import { ReaderService } from './reader.js'
import { saveLibraryUrl } from './library-save.js'
import { fullTextRoute } from './fulltext-route.js'
import { DestinationError, destinationIds, isDestination } from './save-destinations.js'
import { ReadwiseClient } from './readwise.js'
import { ReadwiseSync } from './readwise-sync.js'
import { readwiseSyncRoutes } from './readwise-sync-routes.js'
import { SearchService, SearchSnapshotError, SearchUnavailableError } from './search-service.js'
import { uniqueFeeds } from './db.js'
import { checkSearchSize, MAX_DISPLAYED_SEARCH_IDS, parseSearch, SearchLimitError } from './search-query.js'
import { ArticleSearchEvaluator, usesFolder } from './search.js'
import { BackendSynchronizer } from './sync.js'
import { escapeHtml } from './text.js'
import { TopicService } from './topics.js'
import { PulseService, storedPulseCollections, type PulseModel } from './pulse.js'
import { streamXMedia } from './x-media.js'
import { XThreadService } from './x-thread.js'
import { BackendValidationError, type EntryStateOperation, type ReaderBackend } from './backend.js'
import type { Entry } from './types.js'
import type { StreamKind, StreamRef } from './types.js'

const ENTRY_PAGE_SIZE = 80
const SEARCH_SCAN_SIZE = 80
const UNDO_LIFETIME_MS = 20_000

warnUnsafeAi()
const app = express()
let handler = app
const server = createServer((request, response) => handler(request, response))
let shuttingDown = false
const shutdownController = new AbortController()
// Reverse proxies reuse idle upstream connections for up to two minutes (Caddy's
// default). Node closes them after five seconds, so a request sent as the socket
// closes gets reset and the proxy answers 502. Outlast the proxy instead.
server.keepAliveTimeout = 130_000
server.headersTimeout = 131_000
// close() would wait out the keep-alive on sockets between requests, so
// shutdown ends each socket once it has no response in progress.
const openResponses = new Map<Socket, number>()
server.on('connection', (socket: Socket) => {
  openResponses.set(socket, 0)
  socket.once('close', () => openResponses.delete(socket))
})
server.on('request', ({ socket }: IncomingMessage, response: ServerResponse) => {
  openResponses.set(socket, (openResponses.get(socket) ?? 0) + 1)
  response.once('close', () => {
    if (!openResponses.has(socket)) return
    const open = openResponses.get(socket)! - 1
    openResponses.set(socket, open)
    if (shuttingDown && !open) socket.end()
  })
})

const storage = await openRuntimeStorage((pending, database) => new Promise<ReaderBackend | undefined>(resolve => {
  const setup = express()
  const ready = once(server, 'reader-ready')
  async function finish(backend?: ReaderBackend) {
    resolve(backend)
    await ready
  }
  setup.get('/api/auth/status', async (req, res, next) => {
    if (!savedSource(pending.stateDir)) return next()
    await finish()
    handler(req, res)
  })
  webAccess(setup, pending.publicUrl, database.auth, new AuthConnections(database.auth), undefined, pending.backend === 'miniflux' ? 'miniflux' : 'freshrss')
  mountSourceRoutes(setup, pending, database, finish)
  serveClient(setup)
  handler = setup
  server.listen(pending.port, pending.host, () => {
    console.log(`Paper setup is listening on port ${(server.address() as { port: number }).port}`)
    if (!database.auth.enabled()) console.log(`Paper owner setup code, valid for 15 minutes: ${database.auth.setupCode()}`)
  })
}))
const { config, database, backend } = storage
// Bulk Reader writes run elsewhere. Web requests must fail promptly on contention.
database.greaderDatabase.exec('PRAGMA busy_timeout = 50; PRAGMA wal_autocheckpoint = 0')
const eventResponses = new Set<Response>()
const libraryEventResponses = new Set<Response>()
const authConnections = new AuthConnections(database.auth)
const connectionSettings = new ConnectionSettings(config)
const connectionListeners = new Set<() => void>()
const navigationListeners = new Set<() => void>()
const discussionEnabled = () => providerConfigured(config) && config.ai.discussionEnabled
logMemory('database ready')
const repository = new PaperRepository(database)
const search = new SearchService(database)
const standalone = backend instanceof StandaloneBackend ? backend : null
const feedIcons = standalone && config.sync.enabled ? new FeedIconService(database.feedIcons, backend.identity.id,
  config.publicUrl, config.trustedFeedOrigins, () => { for (const listener of navigationListeners) listener() }) : null
const synchronizer = standalone ? new StandaloneRuntime(database, standalone, config.sync.enabled, config.trustedFeedOrigins)
  : new BackendSynchronizer(database, backend, config.sync.enabled, config.sync.minutes)
const readwise = new ReadwiseClient(config.readwise)
const readwiseSync = new ReadwiseSync(database.readwiseOutbox, connectionSettings, config.stateDir, config.publicUrl)
const kirby = new KirbyPublisher(config.kirby)
const retention = new RetentionService(database, backend.identity, standalone?.state)
retention.start()
const reader = new ReaderService(database, config.readerFallbackEnabled)
const headlines = new HeadlineService(database, (url, entryId) => reader.fetch(url, 0, undefined, entryId), (stage, prompt, input, schema) =>
  runAiBatch(config, 'headlines', stage === 'write' ? config.headlines.writerModel : config.headlines.reviewerModel,
    prompt, input, schema, 'medium', undefined, database.aiActivity), providerConfigured(config) && config.headlines.enabled,
  () => config.ai.provider === 'openai' ? `openai:${config.openai.baseUrl}:${config.openai.headlinesModel}` : `${config.headlines.writerModel}:${config.headlines.reviewerModel}`)
const xThreads = new XThreadService(config.rssHub.baseUrl)
let localReadsActive = Boolean(standalone) || config.sync.localReads && database.getSyncValue('backfill_complete') === 'true'
const entriesSource = switchingEntrySource(() => localReadsActive, repository, backend)
const webhooks = new Webhooks(database.webhooks, config.stateDir, config.trustedSaveOrigins, entriesSource.navigation)
const pushDevices = new PushDevices(database.pushDevices, config.trustedSaveOrigins, () => synchronizer.syncing())
database.aiActivity.navigation = signal => entriesSource.navigation(signal)
const pulseModel = (feature: 'grouping' | 'catchUp'): PulseModel => (prompt, input, schema) =>
  runAiBatch(config, 'grouping', config.collections.model, prompt, input, schema, 'low', undefined, database.aiActivity, feature)
const groupingModel = pulseModel('grouping')
const pulse = new PulseService(database, groupingModel, providerConfigured(config) && config.collections.enabled,
  Date.now, groupingModel, pulseModel('catchUp'), { minBatchSize: 40, maxWaitMs: 60 * 60_000 })
const pulseInstance = crypto.randomUUID()
let pulseStarted = false
let pulseRevision = 0
pulse.onUpdated(() => { pulseRevision++ })
const topics = new TopicService(database, entriesSource, () => storedPulseCollections(database).collections)
const briefings = new BriefingService(config, database, entriesSource, reader, topics)
const briefingDelivery = new BriefingDelivery(config, database, briefings)
const briefingLibrary = new BriefingLibraryService(database, ids => synchronizer.editEntries(ids, 'read', 'briefing'))
const briefingConfigured = () => config.ai.briefingsEnabled && providerConfigured(config)
let briefingJob: BriefingGenerationStatus = { status: 'idle' }
let briefingWork: Promise<void> | undefined
const discussions = new DiscussionService(database, createAiChatModel(config, database.aiActivity), {
  enabled: discussionEnabled,
  get: id => pulse.list().collections.find(collection => collection.id === id),
  model: (prompt, input, schema, signal, feature) => runAiBatch(config, 'discussion', config.codex.discussionModel, prompt, input, schema, 'low', signal, database.aiActivity, feature),
})
logMemory('services ready')

let arrivalSequence = database.lastArrivalSequence()
synchronizer.onStateChanged(change => {
  broadcastEvent('state', change)
  pushDevices.wake('state')
})
synchronizer.onSyncCompleted(() => {
  if (shuttingDown) return
  localReadsActive = Boolean(standalone) || config.sync.localReads && database.getSyncValue('backfill_complete') === 'true'
  // The worker also releases old batches if a concurrent writer holds the database.
  try { database.webhooks.finishBatch() } catch { console.error('Paper could not close the webhook batch after sync.') }
  const latest = database.lastArrivalSequence()
  if (latest > arrivalSequence) pushDevices.wake('new_entries')
  arrivalSequence = latest
  void headlines.run('sync')
  if (pulseStarted) void pulse.refresh('sync')
  topics.invalidate()
  void topics.refresh().catch(error => console.error('Coverage index refresh failed', error))
})

// The CLI can save briefings in a separate process. Read only committed rows.
let briefingRowId = database.lastBriefingRowId()
const briefingEventsTimer = setInterval(() => {
  try {
    for (const { rowid, id, kind } of database.briefingsAfter(briefingRowId)) {
      broadcastEvent('briefing', { id, kind })
      pushDevices.wake('briefing_ready')
      briefingRowId = rowid
    }
  } catch { console.error('Paper could not check for new briefings.') }
}, 1000).unref()
await database.aiActivity.recoverInterrupted()
synchronizer.start()
headlines.start()
logMemory('headlines started')
await database.aiActivity.pruneActivity()
const activityTimer = setInterval(() => { void database.aiActivity.pruneActivity() }, 3_600_000)
activityTimer.unref()
const memoryTimer = setInterval(() => logMemory('running'), 60_000)
memoryTimer.unref()

const readerAuth = new GreaderAuth(database.greaderDatabase, database.auth, !!standalone, config.publicUrl)
app.use((_request, response, next) => {
  if (shuttingDown) return response.status(503).json({ error: 'Paper is shutting down.' })
  next()
})
webAccess(app, config.publicUrl, database.auth, authConnections, readerAuth)
const greader = greaderRoutes(database, readerAuth, backend.identity.id, standalone?.state, authConnections, discoveryTransport(config.trustedFeedOrigins))
app.use(greader.handler)
mountSourceRoutes(app, config, database)
app.use('/api/settings/readwise', readwiseSyncRoutes(readwiseSync))
app.use('/api/subscription-tools', subscriptionToolsRoutes(standalone ? localImportStore(database, backend.identity.id)
  : backend.identity.kind === 'miniflux' ? minifluxImportStore(backend, synchronizer) : freshRssImportStore(backend, synchronizer), discoveryTransport(config.trustedFeedOrigins)))
app.use('/api/diagnostics', diagnosticsRouter(database.diagnostics))
app.use('/api/settings/diagnostics', diagnosticsSettingsRouter(database.diagnostics))
app.use(express.json({ limit: '2mb' }))
app.use(express.urlencoded({ extended: false }))
function privateJsonError(error: unknown, request: Request, response: Response, _next: NextFunction) {
  // Body-parser errors can quote submitted JSON. Do not log or return tokens.
  const tooLarge = (error as { status?: number })?.status === 413
  const connection = request.baseUrl === '/api/settings/connections'
  const message = connection ? (tooLarge ? 'Connection settings are too large.' : 'Could not read connection settings. Send valid JSON.')
    : (tooLarge ? 'The request is too large.' : 'Send valid JSON.')
  response.status(tooLarge ? 413 : 400).set('Cache-Control', 'no-store').json({ error: message })
}
app.use(['/api/settings/connections', '/api/feed-overrides', '/api/fulltext'], privateJsonError)

app.use('/api/push/devices', privateJsonError, (_request: Request, response: Response, next: NextFunction) => {
  response.set('Cache-Control', 'no-store')
  if (!database.auth.enabled()) return response.status(401).json({ error: 'Enable owner login to register push devices.' })
  next()
})
app.get('/api/push/devices', (_request, response) => response.json({ devices: pushDevices.store.list() }))
app.post('/api/push/devices', asyncRoute(async (request, response) => {
  try {
    const device = await withRequestSignal(request, response, signal => pushDevices.register(request.body, signal))
    response.json({ device })
  } catch (error) {
    if (error instanceof SettingsValidationError) return response.status(400).json({ error: error.message })
    throw error
  }
}))
app.delete('/api/push/devices/:id', (request, response) => {
  if (!pushDevices.store.remove(request.params.id)) return response.status(404).json({ error: 'Push device not found.' })
  response.json({ ok: true })
})

app.use('/api/settings/connections/webhooks', webhookRoutes(webhooks, () => { for (const listener of connectionListeners) listener() }))
app.post('/api/entries/send-to-webhook', asyncRoute(async (request, response) => {
  const id = request.body?.id
  if (typeof id !== 'string') return response.status(400).json({ error: 'Choose an article to send.' })
  const { count, message } = await webhooks.sendArticle(id)
  if (!count && message) return response.status(503).json({ error: message })
  if (!count) return response.status(404).json({ error: 'No manual delivery target matches this article.' })
  response.status(202).json({ count, message })
}))

if (standalone) app.get('/feed-icons/:icon', (request, response) => {
  const icon = feedIconPath(request.path)
  const bytes = icon && database.feedIcons.get(icon.hash, icon.extension)
  if (!icon || !bytes) return response.status(404).set('Cache-Control', 'no-store').end()
  return response.set({
    'Content-Type': FEED_ICON_TYPES[icon.extension],
    'X-Content-Type-Options': 'nosniff',
    'Content-Security-Policy': "default-src 'none'; sandbox",
    'Cache-Control': `public, max-age=${FEED_ICON_CACHE_SECONDS}, immutable`,
  }).send(bytes)
})

// Shutdown ends event streams before it stops the services that notify them.
// Writing to an ended response emits ERR_STREAM_WRITE_AFTER_END.
function writeEvent(response: Response, chunk: string) {
  if (!response.writableEnded && !response.destroyed) response.write(chunk)
}

function broadcastEvent(event: 'state' | 'annotations' | 'reading' | 'playback' | 'readingPreferences' | 'briefing', payload: unknown) {
  if (!libraryEventResponses.size) return
  const chunk = `event: ${event}\ndata: ${JSON.stringify(payload)}\n\n`
  for (const response of libraryEventResponses) writeEvent(response, chunk)
}

function broadcastProgress(event: 'reading' | 'playback', ids: string[]) {
  if (ids.length) broadcastEvent(event, { entryIds: [...new Set(ids)] })
}

// Article discussion has no subscription, read-state or publishing capabilities.
app.get('/api/discussion', (request, response) => response.json({ discussion: discussions.get(String(request.query.entryId || '')), enabled: discussionEnabled(), provider: connectionSettings.discussionProvider() }))
app.get('/api/discussion/events', (request, response) => {
  if (!authConnections.register(cookie(request), response)) return
  const id = String(request.query.entryId || '')
  response.set({ 'Content-Type': 'text/event-stream', 'Cache-Control': database.auth.enabled() ? 'no-store' : 'no-cache', Connection: 'keep-alive' })
  response.flushHeaders()
  eventResponses.add(response)
  response.on('close', () => eventResponses.delete(response))
  const unsubscribe = discussions.subscribe(id, value => {
    const event = value && 'delta' in value ? 'event: delta\n' : ''
    writeEvent(response, `${event}data: ${JSON.stringify(value)}\n\n`)
  })
  writeEvent(response, `data: ${JSON.stringify(discussions.get(id))}\n\n`)
  const timer = setInterval(() => writeEvent(response, ': keepalive\n\n'), 15000).unref()
  response.on('close', () => { clearInterval(timer); unsubscribe() })
})
app.post('/api/discussion', asyncRoute(async (request, response) => {
  if (!discussionEnabled()) return response.status(503).json({ error: providerConfigured(config) ? 'Enable article discussions and select an AI provider in Settings.' : AI_UNAVAILABLE })
  const entry = database.localEntry(String(request.body?.entryId || ''))
  if (!entry) return response.status(404).json({ error: 'Article is not available in Paper.' })
  const full = request.body?.fullText === true ? database.getArticleForEntry(entry.id) : null
  if (request.body?.fullText === true && !full) return response.status(409).json({ error: 'Reload the full article before starting its discussion.' })
  try {
    const source = discussionSource(entry.title, entry.author, entry.url, full?.contentHtml || entry.contentHtml, full ? 'fulltext' : 'feed')
    response.json(discussions.create(entry.id, source))
  } catch (error) { response.status(400).json({ error: error instanceof Error ? error.message : 'Could not open discussion' }) }
}))
app.post('/api/discussion/message', (request, response) => {
  if (!discussionEnabled()) return response.status(503).json({ error: providerConfigured(config) ? 'Article discussion is disabled.' : AI_UNAVAILABLE })
  try { response.json(discussions.send(String(request.body?.entryId || ''), String(request.body?.requestId || ''), String(request.body?.question || ''), String(request.body?.quote || ''))) }
  catch (error) { response.status(409).json({ error: error instanceof Error ? error.message : 'Could not send message' }) }
})
app.post('/api/discussion/stop', (request, response) => { discussions.stop(String(request.body?.entryId || '')); response.json({ ok: true }) })
app.delete('/api/discussion', (request, response) => {
  try { discussions.remove(String(request.body?.entryId || request.query.entryId || '')); response.json({ ok: true }) }
  catch (error) { response.status(409).json({ error: error instanceof Error ? error.message : 'Could not delete discussion' }) }
})

const collectionDiscussionRoute = (kind: 'suggestions' | 'answer') => asyncRoute(async (request, response) => {
  response.set('Cache-Control', 'no-store')
  const id = String(request.params.id)
  const { revision, refresh, question, previousAnswer } = request.body || {}
  if (typeof revision !== 'string' || !/^[a-f0-9]{64}$/.test(revision) || (kind === 'answer'
    && (typeof question !== 'string' || (previousAnswer !== undefined && typeof previousAnswer !== 'string')))) {
    return response.status(400).json({ error: 'Invalid collection question request.' })
  }
  try {
    const result = kind === 'suggestions'
      ? { questions: await discussions.suggest(id, revision, refresh === true) }
      : await withRequestSignal(request, response, signal => discussions.answer(id, revision, question, previousAnswer, signal))
    if (!response.destroyed) response.json(result)
  } catch (error) {
    if (response.destroyed) return
    if (error instanceof AiLimitError) return response.status(429).json({ error: error.message })
    if (error instanceof CollectionDiscussionError) return response.status(error.status).json({ error: error.message })
    response.status(502).json({ error: kind === 'suggestions' ? 'Paper could not get suggested questions. Try again.' : 'Paper could not answer right now. Try again.' })
  }
})
app.post('/api/discussion/collection/:id/suggestions', collectionDiscussionRoute('suggestions'))
app.post('/api/discussion/collection/:id/answer', collectionDiscussionRoute('answer'))

app.get('/api/status', (_request, response) => response.json({
  apiVersion: 1,
  serverVersion,
  auth: { enabled: database.auth.enabled(), bearerTokens: true, pkceDeviceFlow: true },
  features: {
    pulse: providerConfigured(config) && config.collections.enabled,
    briefings: briefingConfigured(),
    discussions: discussionEnabled(),
    retention: true,
    diagnostics: database.diagnostics.accepting(),
    feedChecks: !!standalone,
    articleLabels: !!standalone,
    saveLibraryUrl: !!standalone,
    readerApi: readerAuth.enabled(),
  },
  publicUrl: process.env.PUBLIC_URL ? new URL(config.publicUrl).origin : '',
  backend: backend.identity.kind,
  backendInstance: backend.identity.id,
  discussionConfigured: discussionEnabled(),
  rssHubConfigured: Boolean(config.rssHub.baseUrl),
  readwiseConfigured: readwise.configured,
  manualWebhooks: database.webhooks.targets().filter(target => target.events.includes('save_entry')).map(({ feedId, folderId }) => ({ feedId, folderId })),
  saveDestinations: destinationIds.map(id => connectionSettings.destination(id)).filter(client => client.configured)
    .map(({ id, name }) => ({ id, name })),
  kirbyConfigured: kirby.configured,
  briefingConfigured: briefingConfigured(),
  unreadBriefings: database.unreadBriefingCount(),
  localReadsConfigured: config.sync.localReads,
  localReadsActive,
  sync: synchronizer.status(),
  storage: database.storageStatus(),
  muteFilters: database.rules.count(),
  openReports: database.openArticleReportCount(),
  headlines: headlines.status(),
}))
app.get('/api/openapi.json', (_request, response) => response.type('json').send(openApi))

app.get('/api/settings/reading', (request, response) => {
  sendConditionalJson(request, response, database.readingPreferencesRevision(), () => database.readingPreferences.snapshot())
})
app.patch('/api/settings/reading', (request, response) => {
  if (!validReadingWrite(request.body)) return response.status(400).json({ error: 'Invalid reading preference.' })
  const { result, changed } = database.transaction(() => {
    const previous = Number(database.getSyncValue('reading_preferences_revision'))
    const result = database.readingPreferences.write(request.body)
    return { result, changed: result.revision !== previous }
  })
  if (changed) broadcastEvent('readingPreferences', { revision: result.revision, generation: result.generation })
  response.json(result)
})

app.get('/api/settings/connections', async (_request, response) => {
  response.set('Cache-Control', 'no-store').json({ ...connectionSettings.view(), aiRuntime: await providerAvailability(config) })
})
app.patch('/api/settings/connections', async (request, response) => {
  response.set('Cache-Control', 'no-store')
  try {
    const settings = connectionSettings.update(request.body)
    readwiseSync.connectionChanged()
    headlines.setEnabled(providerConfigured(config) && config.headlines.enabled)
    pulse.setEnabled(providerConfigured(config) && config.collections.enabled)
    if (!discussionEnabled()) discussions.stopAll()
    briefingDelivery.settingsChanged()
    for (const listener of connectionListeners) listener()
    response.json({ ...settings, aiRuntime: await providerAvailability(config) })
  } catch (error) {
    response.status(error instanceof SettingsValidationError ? 400 : 500).json({
      error: error instanceof SettingsValidationError ? error.message : 'Could not save connection settings. Check the data directory permissions.',
    })
  }
})

app.post('/api/settings/connections/test-ai', async (request, response) => {
  response.set('Cache-Control', 'no-store')
  const controller = new AbortController()
  const cancel = () => controller.abort()
  response.once('close', cancel)
  try {
    const settings = connectionSettings.openaiTestConfig(request.body?.openai ?? {})
    const result = await testOpenaiConnection(settings, controller.signal, database.aiActivity.attempt('connection', 'openai', settings.discussionModel, controller.signal))
    response.json(result)
  } catch (error) {
    response.json({ available: false, message: error instanceof Error ? error.message : 'AI connection failed.' })
  } finally { response.off('close', cancel) }
})

app.get('/api/settings/ai/activity', (request, response) => {
  response.set('Cache-Control', 'no-store').json(database.aiActivity.view(String(request.query.feature || ''), String(request.query.outcome || '')))
})
app.put('/api/settings/ai/controls', (request, response) => {
  response.set('Cache-Control', 'no-store')
  try {
    database.aiActivity.savePolicy(request.body)
    response.json({ ok: true })
  } catch (error) {
    if (error instanceof AiPolicyError) return response.status(400).json({ error: error.message })
    throw error
  }
})

app.get('/api/settings/connections/briefing-delivery', (_request, response) => {
  response.set('Cache-Control', 'no-store').json(database.briefingDelivery.history())
})

let testingSmtp = false
app.post('/api/settings/connections/test-smtp', asyncRoute(async (request, response) => {
  response.set('Cache-Control', 'no-store')
  if (testingSmtp) return response.status(429).json({ error: 'A test email is already in progress.' })
  testingSmtp = true
  try {
    const smtp = connectionSettings.smtpTestConfig(request.body?.smtp ?? {})
    const code = await sendSmtp(smtp, { subject: 'Paper test email', text: 'Paper sent this email to test your briefing delivery settings.' })
    response.json({ message: `The mail server accepted the test email (SMTP ${code}).` })
  } catch (error) {
    response.status(error instanceof SettingsValidationError ? 400 : 422).json({
      error: error instanceof SettingsValidationError || error instanceof SmtpError ? error.message : 'Could not send the test email. Check the SMTP settings.',
    })
  } finally { testingSmtp = false }
}))

app.get('/api/events', (request, response) => {
  if (!authConnections.register(cookie(request), response)) return
  response.status(200)
  response.set({
    'Content-Type': 'text/event-stream',
    'Cache-Control': database.auth.enabled() ? 'no-store, no-transform' : 'no-cache, no-transform',
    Connection: 'keep-alive',
  })
  response.flushHeaders()
  eventResponses.add(response)
  libraryEventResponses.add(response)
  writeEvent(response, 'retry: 3000\n\n')

  const unsubscribe = synchronizer.onSyncCompleted(completedAt => {
    writeEvent(response, `event: sync\ndata: ${JSON.stringify({ completedAt })}\n\n`)
  })
  const unsubscribePulse = pulse.onUpdated(() => { writeEvent(response, 'event: pulse\ndata: {}\n\n') })
  const connectionsChanged = () => writeEvent(response, 'event: connections\ndata: {}\n\n')
  connectionListeners.add(connectionsChanged)
  const navigationChanged = () => writeEvent(response, 'event: navigation\ndata: {}\n\n')
  navigationListeners.add(navigationChanged)
  const keepAlive = setInterval(() => writeEvent(response, ': keep-alive\n\n'), 25_000)
  keepAlive.unref()
  response.on('close', () => {
    eventResponses.delete(response)
    libraryEventResponses.delete(response)
    clearInterval(keepAlive)
    unsubscribe()
    unsubscribePulse()
    connectionListeners.delete(connectionsChanged)
    navigationListeners.delete(navigationChanged)
  })
})

app.get('/api/annotations', (request, response) => {
  const entryId = request.query.entryId
  if (entryId !== undefined && typeof entryId !== 'string') throw new AnnotationError(400, 'Choose an article.')
  const { before, limit, q } = request.query
  if ((before !== undefined && typeof before !== 'string') || (limit !== undefined && typeof limit !== 'string'))
    throw new AnnotationError(400, 'Invalid annotation page.')
  if (q !== undefined && typeof q !== 'string') throw new AnnotationError(400, 'Invalid annotation search.')
  response.set('Cache-Control', 'no-store').json(database.annotations.list(entryId, before === undefined ? undefined : Number(before),
    limit === undefined ? undefined : Number(limit), q))
})
app.get('/api/annotations/articles', (request, response) => {
  const { after = '' } = request.query
  if (typeof after !== 'string') throw new AnnotationError(400, 'Invalid article cursor.')
  response.set('Cache-Control', 'no-store').json(database.annotations.articleIds(after))
})
app.post('/api/annotations', (request, response) => {
  const { id, created } = database.annotations.createWithReceipt(request.body)
  if (created) broadcastEvent('annotations', { entryId: request.body.entryId, action: 'create' })
  response.status(created ? 201 : 200).json({ id })
})
app.patch('/api/annotations/:id', (request, response) => {
  const id = Number(request.params.id)
  const entryId = database.transaction(() => {
    const entryId = database.annotationEntryId(id)
    database.annotations.change(id, request.body?.revision, { note: request.body?.note })
    return entryId
  })
  broadcastEvent('annotations', { entryId, action: 'edit' })
  response.json({ ok: true })
})
app.delete('/api/annotations/:id', (request, response) => {
  const id = Number(request.params.id)
  const entryId = database.transaction(() => {
    const entryId = database.annotationEntryId(id)
    database.annotations.change(id, deleteRevision(request))
    return entryId
  })
  broadcastEvent('annotations', { entryId, action: 'delete' })
  response.json({ ok: true })
})

app.use('/api/retention', retentionRouter(retention))
app.use('/api/feed-checks', feedCheckRouter(database, backend.identity, synchronizer instanceof StandaloneRuntime ? synchronizer : undefined))

app.use('/api/organization', organizationRouter({ database, backend, synchronizer, navigation: () => entriesSource.navigation() }))

app.get('/api/navigation', asyncRoute(async (request, response) => {
  if (localReadsActive) {
    return sendConditionalJson(request, response, database.snapshotRevision('navigation'),
      () => ({ ...database.numberNavigation(database.localNavigation()), savedViews: database.savedViews.list(), labels: database.labels.list() }))
  }
  const payload = { ...database.numberNavigation(await entriesSource.navigation()), savedViews: database.savedViews.list(), labels: database.labels.list() }
  sendConditionalJson(request, response, undefined, () => payload)
}))

app.post('/api/reload', asyncRoute(async (_request, response) => {
  if (!(synchronizer instanceof StandaloneRuntime)) await synchronizer.syncNow('manual')
  response.json({ ok: true, sync: synchronizer.status() })
}))

app.post('/api/sync', asyncRoute(async (_request, response) => {
  await synchronizer.syncNow('manual')
  response.json({ ok: true, sync: synchronizer.status() })
}))

app.get('/api/sync/parity', asyncRoute(async (_request, response) => {
  response.json(await synchronizer.parity())
}))

app.get('/api/sync/history', (request, response) => {
  response.json(database.syncAudit(Number(request.query.limit) || 100))
})

app.get('/api/sync/changes', (request, response) => {
  const { since = '0', afterLinkNumber = '0' } = request.query
  const timestamp = typeof since === 'string' && /^\d+$/.test(since) ? Number(since) : NaN
  const linkNumber = typeof afterLinkNumber === 'string' && /^\d+$/.test(afterLinkNumber) ? Number(afterLinkNumber) : NaN
  if (!Number.isSafeInteger(timestamp) || timestamp > 253402300799999 || !Number.isSafeInteger(linkNumber)) {
    return response.status(400).json({ error: 'Invalid change cursor.' })
  }
  const changes = database.mobileChanges(timestamp, linkNumber, queryLimit(request.query.limit, 200, 500))
  const now = changes.serverTimeMs
  const revisions = {
    organization: revisionHash([standalone ? database.organization.revision(backend.identity.id) : database.getSyncValue('navigation_synced_at'),
      database.savedViews.list()]),
    readingPreferences: database.readingPreferencesRevision(),
    pulse: revisionHash([pulseInstance, pulseRevision, database.pulseSourceRevision(now, now - ACTIVE_WINDOW, now - ARCHIVE_AFTER, now + 60_000)]),
  }
  // An idle poll advances the wall clock without changing what the client stores.
  const { serverTimeMs, cursor, ...content } = changes
  const tag = revisionHash([changes.hasMore ? cursor : null, content, revisions])
  sendConditionalJson(request, response, tag, () => ({ ...changes, revisions }))
})

app.get('/api/activity', (request, response) => {
  response.json(database.activity(Number(request.query.limit) || 100))
})

function runRuleBackfill() {
  void database.backfillMuteFilters().then(async () => {
    if (shuttingDown) return
    if (synchronizer instanceof BackendSynchronizer) await synchronizer.flushRuleState()
    else standalone?.state.invalidate()
  }).catch(() => console.error('Paper could not finish applying article rules. Pending work will resume after restart.'))
}

function viewsChanged() {
  for (const listener of navigationListeners) listener()
}

app.post('/api/views', (request, response) => {
  const id = database.savedViews.save(request.body)
  viewsChanged()
  response.status(201).json({ id })
})

app.patch('/api/views/:id', (request, response) => {
  database.savedViews.save(request.body, request.params.id)
  viewsChanged()
  response.json({ ok: true })
})

app.delete('/api/views/:id', (request, response) => {
  database.savedViews.remove(request.params.id, deleteRevision(request))
  viewsChanged()
  response.json({ ok: true })
})

app.post('/api/views/:id/move', (request, response) => {
  const conflict = database.savedViews.move(request.params.id, request.body?.direction, request.body?.expectedOrderRevision)
  if (conflict) return response.status(409).json({ error: 'The saved view order changed. Check the new order and try again.', ...conflict })
  viewsChanged()
  response.json({ ok: true })
})

function labelsChanged() {
  if (standalone) standalone.state.invalidate()
  else viewsChanged()
}

app.get('/api/labels', (_request, response) => {
  response.json(database.labels.list())
})

app.post('/api/labels', (request, response) => {
  const label = database.labels.save(request.body?.title)
  labelsChanged()
  response.status(201).json(label)
})

app.patch('/api/labels/:id', (request, response) => {
  const label = database.labels.save(request.body?.title, labelId(request.params.id))
  labelsChanged()
  response.json(label)
})

app.delete('/api/labels/:id', (request, response) => {
  database.labels.remove(labelId(request.params.id))
  labelsChanged()
  response.json({ ok: true })
})

app.post('/api/entries/:id/labels', (request, response) => {
  const labels = database.labels.edit(request.params.id, request.body ?? {}, true)
  labelsChanged()
  response.json({ labels })
})

app.delete('/api/entries/:id/labels/:labelId', (request, response) => {
  const labels = database.labels.edit(request.params.id, { labelId: request.params.labelId }, false)
  labelsChanged()
  response.json({ labels })
})

app.get('/api/views/counts', asyncRoute(async (request, response) => {
  response.json(await withRequestSignal(request, response, signal => search.savedViewCounts(signal)))
}))

app.post('/api/views/count', asyncRoute(async (request, response) => {
  const query = ruleQuery(request.body?.query)
  const result = await withRequestSignal(request, response, signal => search.select(
    { kind: 'all', id: 'all', title: 'All articles' }, { query, unreadOnly: request.body?.unreadOnly === true }, { kind: 'view-count' }, signal))
  response.json({ count: result.count, capped: result.capped })
}))

function previewRule(query: string, signal: AbortSignal) {
  return search.select({ kind: 'all', id: 'all', title: 'All articles' }, { query }, { kind: 'rule' }, signal)
}

app.post('/api/rules/preview', asyncRoute(async (request, response) => {
  const query = ruleQuery(request.body?.query, 'rule')
  const preview = await withRequestSignal(request, response, signal => previewRule(query, signal))
  const items = preview.ids.flatMap(id => {
    const entry = database.localEntry(id)
    return entry ? [{ id, title: entry.title, feedTitle: entry.feedTitle }] : []
  })
  response.json({ count: preview.count, capped: preview.capped, items })
}))

app.post('/api/rules', asyncRoute(async (request, response) => {
  const input = request.body || {}
  const id = await withRequestSignal(request, response, signal => database.rules.save(input, query => previewRule(query, signal)))
  const rule = database.muteFilters(id)[0]
  if (rule.matching) runRuleBackfill()
  response.status(201).json(rule)
}))

app.patch('/api/rules/:id', asyncRoute(async (request, response) => {
  const id = await withRequestSignal(request, response, signal => database.rules.save(
    request.body ?? {}, query => previewRule(query, signal), String(request.params.id)))
  const rule = database.muteFilters(id)[0]
  if (rule.matching) runRuleBackfill()
  else standalone?.state.invalidate()
  response.json(rule)
}))

app.get('/api/rules/:id/hidden', (request, response) => {
  response.json(database.rules.hidden(request.params.id, String(request.query.after || '')))
})

app.get('/api/filters', (_request, response) => {
  response.json(database.muteFilters())
})

app.post('/api/filters', asyncRoute(async (request, response) => {
  const phrase = String(request.body?.phrase || '').trim().slice(0, 240)
  const scope = String(request.body?.scope || 'title')
  const feedId = String(request.body?.feedId || '').trim()
  if (phrase.length < 2) return response.status(400).json({ error: 'Enter at least two characters to mute' })
  if (!['title', 'content', 'any'].includes(scope)) return response.status(400).json({ error: 'Unknown filter scope' })
  try { if (feedId) backend.validateFeedId(feedId, 'filter') }
  catch (error) {
    if (error instanceof BackendValidationError) return response.status(400).json({ error: 'Unknown feed' })
    throw error
  }
  const filter = await database.createMuteFilter(phrase, scope as import('./db.js').MuteFilterScope, feedId)
  response.status(201).json(filter)
}))

app.delete('/api/filters/:id', (request, response) => {
  const id = String(request.params.id)
  const filter = database.muteFilters(id)[0]
  if (!filter || !database.deleteMuteFilter(id)) return response.status(404).json({ error: 'Filter not found' })
  database.recordActivity({ kind: 'filter', origin: 'settings', summary: `Removed article rule "${filter.phrase}"`, count: filter.matchCount, details: { filterId: id } })
  response.json({ ok: true })
})

app.post('/api/filters/preview', asyncRoute(async (request, response) => {
  const phrase = String(request.body?.phrase || '').trim().slice(0, 240)
  const scope = String(request.body?.scope || 'title')
  if (phrase.length < 2 || !['title', 'content', 'any'].includes(scope)) return response.status(400).json({ error: 'Enter a phrase and choose where to match it.' })
  response.json(await database.previewMuteFilter(phrase, scope as 'title' | 'content' | 'any', String(request.body?.feedId || '')))
}))

app.post('/api/playback', (request, response) => {
  const { id, url, position, updatedAt } = request.body || {}
  if (typeof id !== 'string' || typeof url !== 'string' || !Number.isFinite(position) || position < 0 || !Number.isSafeInteger(updatedAt) || updatedAt < 0) {
    return response.status(400).json({ error: 'Invalid playback position' })
  }
  const result = database.savePlaybackPosition(id, url, position, updatedAt, undefined, () => broadcastProgress('playback', [id]))
  if (!result) return response.status(404).json({ error: 'Enclosure not found' })
  response.json(result)
})

interface PlaybackReplayItem {
  entryId: string
  url: string
  position: number
  duration?: number
  updatedAt?: number
}

app.post('/api/playback/batch', (request, response) => {
  const items: PlaybackReplayItem[] = request.body?.items
  if (!Array.isArray(items) || items.length > 200 || items.some(item => !item || typeof item.entryId !== 'string' || !item.entryId
    || typeof item.url !== 'string' || !item.url || !Number.isFinite(item.position) || item.position < 0
    || (item.duration !== undefined && (!Number.isFinite(item.duration) || item.duration < 0))
    || (item.updatedAt !== undefined && (!Number.isSafeInteger(item.updatedAt) || item.updatedAt < 0)))) {
    return response.status(400).json({ error: 'Send up to 200 valid playback positions.' })
  }
  const savedIds: string[] = []
  const results = database.transaction(() => items.map(({ entryId, url, position, duration, updatedAt }) => {
    const current = database.savePlaybackPosition(entryId, url, position, updatedAt ?? Date.now(), duration, () => { savedIds.push(entryId) })
    return { entryId, url, status: current ? 'ok' : 'missing', position: current?.position ?? null, updatedAt: current?.updatedAt ?? null }
  }))
  broadcastProgress('playback', savedIds)
  response.json({ results })
})

app.get('/api/reading', (_request, response) => response.json(database.recentReading()))
app.post('/api/reading', (request, response) => {
  const position = Number(request.body?.position)
  if (!Number.isFinite(position) || position < 0 || position > 1) return response.status(400).json({ error: 'Invalid reading position' })
  const id = String(request.body?.id || '')
  if (database.saveReadingProgress(id, position).outcome === 'saved') broadcastProgress('reading', [id])
  response.json({ ok: true })
})

app.post('/api/reading/offline', (request, response) => {
  const { id, kind, position, base } = request.body || {}
  if (typeof id !== 'string' || !id || kind !== 'progress' || !Number.isFinite(position) || position < 0 || position > 1
    || !(base === null || typeof base === 'string')) {
    return response.status(400).json({ error: 'Invalid offline reading position.' })
  }
  const result = database.saveReadingProgress(id, position, base)
  if (result.outcome === 'saved') broadcastProgress('reading', [id])
  response.json(result)
})

interface ReadingReplayItem {
  id: string
  position: number
  updatedAt: string
  base: string | null
}

app.post('/api/reading/batch', (request, response) => {
  const items: ReadingReplayItem[] = request.body?.items
  if (!Array.isArray(items) || items.length > 200 || items.some(item => !item || typeof item.id !== 'string' || !item.id
    || !Number.isFinite(item.position) || item.position < 0 || item.position > 1 || typeof item.updatedAt !== 'string'
    || !Number.isFinite(Date.parse(item.updatedAt)) || !(item.base === null || typeof item.base === 'string'))) {
    return response.status(400).json({ error: 'Send up to 200 valid reading positions.' })
  }
  const results = database.transaction(() => items.map(({ id, position, base }) => {
    const result = database.saveReadingProgress(id, position, base)
    const status = { saved: 'saved', superseded: 'conflict', removed: 'missing' }[result.outcome]
    return { id, status, position: result.current.readingPosition ?? null, updatedAt: result.current.lastReadAt ?? null }
  }))
  broadcastProgress('reading', results.filter(result => result.status === 'saved').map(result => result.id))
  response.json({ results })
})

app.post('/api/entries/offline-state', asyncRoute(async (request, response) => {
  const ids = request.body?.ids
  if (ids !== undefined) {
    if (!Array.isArray(ids) || ids.length > 500 || ids.some(id => typeof id !== 'string' || !id)) {
      return response.status(400).json({ error: 'Send up to 500 valid article IDs.' })
    }
    const uniqueIds = [...new Set<string>(ids)]
    const local = new Map(uniqueIds.map(id => [id, database.offlineState(id)]))
    if (standalone) return response.json({ states: Object.fromEntries(uniqueIds.map(id => [id, local.get(id) ?? null])) })
    const entries = await withRequestSignal(request, response, signal => backend.entriesByIds(uniqueIds, signal))
    const current = new Map(entries.map(({ id, read, starred }) => {
      const state = local.get(id)
      const matches = state && state.read === read && state.starred === starred
      return [id, { read, starred, stateRevision: matches ? state.stateRevision : null, modifiedAtMs: matches ? state.modifiedAtMs : null }]
    }))
    return response.json({ states: Object.fromEntries(uniqueIds.map(id => [id, current.get(id) ?? null])) })
  }
  const id = request.body?.id
  if (typeof id !== 'string' || !id) return response.status(400).json({ error: 'Missing article ID.' })
  if (standalone) return response.json({ state: database.offlineState(id) ?? null })
  const entry = await withRequestSignal(request, response, signal => backend.entry(id, signal))
  response.json({ state: entry && { read: entry.read, starred: entry.starred } })
}))

app.get('/api/reports', (request, response) => {
  response.json(database.articleReports(Number(request.query.limit) || 100))
})

app.post('/api/reports', asyncRoute(async (request, response) => {
  const entryId = String(request.body?.entryId || '')
  const issue = String(request.body?.issue || 'other')
  const note = String(request.body?.note || '').trim().slice(0, 4000)
  if (!['content', 'media', 'metadata', 'social', 'other'].includes(issue)) return response.status(400).json({ error: 'Choose a report type' })
  const entry = database.localEntry(entryId) || await entriesSource.entry(entryId)
  if (!entry) return response.status(404).json({ error: 'Paper could not find that article' })
  const rawClient = request.body?.client && typeof request.body.client === 'object' ? request.body.client as Record<string, unknown> : {}
  const client = {
    location: String(rawClient.location || '').slice(0, 1000),
    viewport: String(rawClient.viewport || '').slice(0, 80),
    userAgent: String(rawClient.userAgent || '').slice(0, 500),
    theme: String(rawClient.theme || '').slice(0, 80),
    fullText: Boolean(rawClient.fullText),
  }
  const report = database.createArticleReport({ entry, issue: issue as import('./db.js').ArticleReportIssue, note, client })
  database.recordActivity({ kind: 'report', origin: 'reader', summary: `Reported ${entry.feedTitle}: ${entry.title}`, count: 1, details: { reportId: report.id, entryId, issue } })
  response.status(201).json(report)
}))

app.patch('/api/reports/:id', (request, response) => {
  const id = String(request.params.id)
  const status = String(request.body?.status || '')
  if (!['open', 'resolved'].includes(status)) return response.status(400).json({ error: 'Unknown report status' })
  if (!database.setArticleReportStatus(id, status as 'open' | 'resolved')) return response.status(404).json({ error: 'Report not found' })
  response.json({ ok: true })
})

app.get('/api/briefings', (request, response) => {
  sendConditionalJson(request, response, database.snapshotRevision('briefings'), () => database.listBriefings())
})

app.get('/api/briefings/generate/status', (_request, response) => {
  response.set('Cache-Control', 'no-store').json(briefingJob)
})

app.post('/api/briefings/generate', (request, response) => {
  if (shuttingDown || !briefingConfigured()) return response.status(503).json({ error: 'Briefing generation is unavailable. Check your AI settings.' })
  if (briefingJob.status === 'running') return response.status(409).json({ error: 'A briefing is already being generated.' })
  const kind = request.body?.kind === undefined ? 'morning' : request.body.kind
  if (kind !== 'morning' && kind !== 'evening') return response.status(400).json({ error: 'Choose a morning or evening briefing.' })
  const job = { kind, startedAt: new Date().toISOString(), jobId: crypto.randomUUID() }
  briefingJob = { ...job, status: 'running' }
  response.set('Cache-Control', 'no-store').status(202).json(briefingJob)
  briefingWork = nextTurn().then(async () => {
    try {
      const briefing = await briefings.generateOnDemand(kind, shutdownController.signal)
      briefingJob = { ...job, status: 'completed', finishedAt: new Date().toISOString(), briefingId: briefing.id }
    } catch (reason) {
      const error = shutdownController.signal.aborted ? 'Briefing generation stopped.'
        : reason instanceof BriefingGenerationError || reason instanceof AiLimitError ? reason.message
        : 'Paper could not generate a briefing. Try again.'
      briefingJob = { ...job, status: 'failed', finishedAt: new Date().toISOString(), error }
    }
  })
})

app.get('/api/topics', asyncRoute(async (request, response) => {
  response.json(await topics.list(Number(request.query.hours) || 24))
}))

// Tabs loaded before the collections update use the hours query and old payload.
app.get('/api/pulse', asyncRoute(async (request, response) => {
  const payload = request.query.hours !== undefined ? await topics.list(Number(request.query.hours) || 24) : pulse.list()
  sendConditionalJson(request, response, undefined, () => payload)
}))

app.post('/api/pulse/choice', (request, response) => {
  try {
    const { collectionId, kind, until } = request.body || {}
    response.json(pulse.setChoice(String(collectionId || ''), kind, until))
  } catch (error) {
    response.status(400).json({ error: error instanceof Error ? error.message : 'Could not save story choice' })
  }
})

app.post('/api/pulse/briefing-settings', (request, response) => {
  if (typeof request.body?.enabled !== 'boolean') return response.status(400).json({ error: 'Choose whether to use story choices in briefings' })
  pulse.setBriefingChoices(request.body.enabled)
  response.json({ ok: true })
})

app.post('/api/pulse/visit', (request, response) => {
  try {
    const result = pulse.visit(String(request.body?.collectionId || ''), Number(request.body?.sequence))
    pulseRevision++
    response.json(result)
  }
  catch (error) { response.status(400).json({ error: error instanceof Error ? error.message : 'Could not save visit' }) }
})

app.post('/api/pulse/feedback', asyncRoute(async (request, response) => {
  const action = String(request.body?.action || '')
  const clusterId = String(request.body?.clusterId || '')
  const entryId = String(request.body?.entryId || '')
  const targetClusterId = String(request.body?.targetClusterId || '')
  if (!['not_same', 'not_useful', 'merge'].includes(action)) return response.status(400).json({ error: 'Unknown Pulse feedback' })
  if (!clusterId) return response.status(400).json({ error: 'Choose a Pulse cluster' })
  try {
    const input = { action: action as import('./db.js').CoverageFeedbackAction, clusterId, entryId, targetClusterId }
    response.status(201).json(clusterId.startsWith('collection-') ? pulse.feedback(input) : await topics.feedback(input))
  }
  catch (error) { response.status(400).json({ error: error instanceof Error ? error.message : 'Could not save correction' }) }
}))

app.delete('/api/pulse/feedback/:id', (request, response) => {
  if (!pulse.removeFeedback(String(request.params.id))) return response.status(404).json({ error: 'Pulse feedback not found' })
  response.json({ ok: true })
})

app.post('/api/briefings/read', (_request, response) => {
  response.json(briefingLibrary.markAllRead())
})

app.get('/api/briefings/:id', (request, response) => {
  const briefing = database.getBriefing(String(request.params.id))
  if (!briefing) return response.status(404).json({ error: 'Briefing not found' })
  response.json(briefingLibrary.detail(briefing))
})

app.post('/api/briefings/:id/read', asyncRoute(async (request, response) => {
  try { response.json(await briefingLibrary.markRead(String(request.params.id))) }
  catch (error) {
    if (error instanceof BriefingReadError) return response.status(error.status).json({ error: error.message })
    throw error
  }
}))

app.post('/api/briefings/:id/feedback', (request, response) => {
  const id = String(request.params.id)
  if (!database.getBriefing(id)) return response.status(404).json({ error: 'Briefing not found' })
  const feedback = String(request.body?.feedback || '')
  if (!['useful', 'too_broad', 'missed'].includes(feedback)) return response.status(400).json({ error: 'Unknown briefing feedback' })
  database.setBriefingFeedback(id, feedback as import('./db.js').BriefingFeedback)
  response.json({ ok: true, feedback })
})

app.post('/api/streams/order', (request, response) => {
  const input = request.body?.stream
  if (!input || !['all', 'starred', 'feed', 'category', 'view', 'label'].includes(input.kind) || typeof input.id !== 'string' || !input.id || input.id.length > 512) return response.status(400).json({ error: 'Choose a feed or folder' })
  const order = request.body?.order
  if (!['newest', 'oldest'].includes(order)) return response.status(400).json({ error: 'Unknown article order' })
  if (!localReadsActive && input.kind !== 'view' && input.kind !== 'label') return response.status(409).json({ error: 'Article ordering needs the local Paper index' })
  database.setStreamOrder(parseStreamBody(input), order)
  response.json({ ok: true, order })
})

app.get('/api/entries', asyncRoute(async (request, response) => {
  const stream = parseStream(request)
  const limit = queryLimit(request.query.limit, ENTRY_PAGE_SIZE, 250)
  const slim = request.query.includeContent === '0' || request.query.includeContent === 'false'
  const listPage = <T extends { items: Entry[] }>(page: T): T => {
    const decorated = headlines.page(page)
    if (slim) decorated.items = decorated.items.map(entry => ({ ...entry, contentHtml: '' }))
    return decorated
  }
  const useIndex = localReadsActive || stream.kind === 'view' || stream.kind === 'label'
  const unreadOnly = (stream.kind !== 'starred' || Boolean(request.query.q)) && request.query.unread !== '0'
  const rawQuery = String(request.query.q || '')
  checkSearchSize(rawQuery)
  const query = rawQuery.trim()
  let continuation = String(request.query.continuation || '')
  const reverse = request.query.reverse === '1'
  if (reverse && query) return response.status(400).json({ error: 'Backward paging is only available outside search.' })
  if (!useIndex && (request.query.after || request.query.before)) return response.status(409).json({ error: 'Date filters need the local Paper index.' })
  if (useIndex) {
    const order = database.streamOrder(stream)
    // Scope continuation tokens to their order, including changes from another device.
    if (continuation) {
      const prefix = `${order}|`
      if (!continuation.startsWith(prefix)) return response.status(409).json({ error: 'Article order changed. Refresh this list to continue.' })
      continuation = continuation.slice(prefix.length)
    }
    const controller = new AbortController()
    const disconnected = () => { if (!response.writableEnded) controller.abort() }
    const useWorker = Boolean(query) || stream.kind === 'view'
    if (useWorker) {
      response.once('close', disconnected)
      if (response.destroyed) controller.abort()
    }
    try {
      const options = {
        unreadOnly,
        limit,
        reverse,
        continuation,
        query,
        after: String(request.query.after || ''),
        before: String(request.query.before || ''),
      }
      const page = useWorker ? await search.search(stream, options, controller.signal) : await repository.entriesPage(stream, options)
      if (response.destroyed) return
      if (database.streamOrder(stream) !== order) return response.status(409).json({ error: 'Article order changed. Refresh this list to continue.' })
      const cursor = page.continuation ? `${order}|${page.continuation}` : ''
      const decorated = listPage(page)
      return response.json({ ...decorated, order, items: reverse ? decorated.items.reverse() : decorated.items, continuation: reverse ? '' : cursor, previousContinuation: reverse ? cursor : '' })
    } finally { response.removeListener('close', disconnected) }
  }
  if (!query) {
    const page = await backend.entriesPage(stream, { unreadOnly, limit, continuation, reverse })
    return response.json({ ...listPage({ ...page, items: database.numberEntries(reverse ? page.items.reverse() : page.items) }), continuation: reverse ? '' : page.continuation, previousContinuation: reverse ? page.continuation : '' })
  }

  const items: Entry[] = []
  const parsed = parseSearch(query)
  const folders = usesFolder(parsed.root) ? await backend.navigation() : undefined
  const feeds = folders && uniqueFeeds(folders)
  const folderIds = new Map<string, string[]>()
  for (const folder of folders?.folders || []) {
    for (const feed of folder.feeds) {
      const ids = folderIds.get(feed.id) || []
      ids.push(folder.id)
      folderIds.set(feed.id, ids)
    }
  }
  const evaluator = new ArticleSearchEvaluator()
  const matches = evaluator.remoteMatcher(parsed, Date.now())
  try {
    const seenContinuations = new Set<string>()
    for (let pages = 0; pages < 10 && items.length < limit; pages += 1) {
      const page = await backend.entriesPage(stream, { unreadOnly, limit: Math.min(SEARCH_SCAN_SIZE, limit - items.length), continuation })
      items.push(...page.items.filter(entry => matches(entry, feeds?.get(entry.feedId)?.categories, folderIds.get(entry.feedId))))
      if (!page.continuation || page.continuation === continuation || seenContinuations.has(page.continuation)) {
        continuation = ''
        break
      }
      seenContinuations.add(page.continuation)
      continuation = page.continuation
    }
  } finally { evaluator.close() }
  response.json(listPage({ items: database.numberEntries(items), continuation }))
}))

const enclosureChecks = new Map<string, Promise<void>>()
async function openedEntry(entry: Entry, useLocal: boolean) {
  if (!useLocal) return database.numberEntries([entry])[0]
  if (!entry.enclosuresUnchecked || backend.identity.kind !== 'freshrss') return entry
  let check = enclosureChecks.get(entry.id)
  if (!check) {
    check = backend.entry(entry.id, AbortSignal.timeout(5000)).then(remote => {
      if (!remote || remote.id === entry.id) database.cacheUncheckedEnclosures(entry.id, remote?.enclosures || [])
      enclosureChecks.delete(entry.id)
    }).catch(() => {
      // Share the failed lookup briefly, including across tabs and route requests.
      setTimeout(() => enclosureChecks.delete(entry.id), 30_000).unref()
    })
    enclosureChecks.set(entry.id, check)
  }
  await check
  return database.localEntry(entry.id) || entry
}

app.get('/api/entries/number/:number', asyncRoute(async (request, response) => {
  const number = Number(request.params.number)
  if (!/^[1-9][0-9]*$/.test(String(request.params.number)) || !Number.isSafeInteger(number)) return response.status(400).json({ error: 'Invalid article number' })
  const cached = database.entryByNumber(number)
  const useLocal = localReadsActive
  const entry = cached && (useLocal ? cached : await entriesSource.entry(cached.id))
  if (!entry) {
    const removal = standalone && database.retention.removal(number)
    if (removal) return response.status(410).json({ code: 'removed_by_retention', removal,
      error: `This article was removed by your retention settings on ${new Date(removal.removedAt).toISOString().slice(0, 10)}.` })
    return response.status(404).json({ error: 'Article not found' })
  }
  response.json({ entry: headlines.decorate(await openedEntry(entry, useLocal)) })
}))

app.post('/api/entries/item', asyncRoute(async (request, response) => {
  const useLocal = localReadsActive
  const entry = await entriesSource.entry(String(request.body?.id || ''))
  if (!entry) return response.status(404).json({ error: 'Paper could not find this article' })
  response.json({ entry: headlines.decorate(await openedEntry(entry, useLocal)) })
}))

app.post('/api/entries/state', asyncRoute(async (request, response) => {
  const ids = stringArray(request.body?.ids)
  if (ids.length > 1000) return response.status(400).json({ error: 'Send at most 1000 article IDs per state request.' })
  const operation = String(request.body?.operation || '')
  if (!['read', 'unread', 'star', 'unstar'].includes(operation)) return response.status(400).json({ error: 'Unknown state operation' })
  const origin = ['reader', 'pulse', 'automatic'].includes(String(request.body?.origin)) ? String(request.body.origin) : 'reader'
  if (standalone) {
    const expectedRevisions = parseRevisions(request.body?.expectedRevisions)
    const undo = request.body?.undo === true ? { token: crypto.randomBytes(24).toString('base64url'), expiresAt: new Date(Date.now() + UNDO_LIFETIME_MS).toISOString() } : undefined
    return response.json(database.transaction(() => {
      const change = standalone.state.editEntries(ids, operation as EntryStateOperation, { expectedRevisions, origin, undo })
      return { ok: true, ...change, modifiedAtMs: ids.length === 1 ? database.offlineState(ids[0])?.modifiedAtMs : undefined }
    }))
  }
  await synchronizer.editEntries(ids, operation as EntryStateOperation, origin)
  response.json({ ok: true })
}))

interface BulkPreview {
  ids: string[]
  expires: number
  revisions?: Record<string, number>
  scope?: { stream: StreamRef; viewRevision?: number; options: { query: string; after: string; before: string } }
}
const bulkPreviews = new Map<string, BulkPreview>()
app.post('/api/streams/preview-read', asyncRoute(async (request, response) => {
  const input = request.body || {}
  const stream = parseStreamBody(input.stream)
  if (!localReadsActive && stream.kind !== 'view' && stream.kind !== 'label' && (input.query || input.after || input.before)) return response.status(409).json({ error: 'Search actions need the local Paper index.' })
  const query = String(input.query || '')
  checkSearchSize(query)
  const options = { query, after: String(input.after || ''), before: String(input.before || '') }
  const scope = stream.kind === 'view' || stream.kind === 'label'
    ? { stream, viewRevision: stream.kind === 'view' ? stream.revision : undefined, options } : undefined
  const selection = localReadsActive || stream.kind === 'view' || stream.kind === 'label'
    ? await withRequestSignal(request, response, signal => search.select(stream, options, { kind: 'preview', withRevisions: Boolean(standalone) }, signal))
    : { ids: await backend.entryIds(stream, true) }
  const now = Date.now()
  for (const [key, preview] of bulkPreviews) if (preview.expires <= now) bulkPreviews.delete(key)
  if (bulkPreviews.size >= 64) bulkPreviews.delete(bulkPreviews.keys().next().value!)
  const token = crypto.randomUUID()
  bulkPreviews.set(token, { ...selection, scope, expires: now + 60000 })
  response.json({ token, count: selection.ids.length })
}))
app.post('/api/streams/confirm-read', asyncRoute(async (request, response) => {
  const token = String(request.body?.token || '')
  const preview = bulkPreviews.get(token)
  if (!preview || preview.expires < Date.now()) return response.status(409).json({ error: 'The preview expired. Check the count again.' })
  const { count, undoToken } = await markReadWithUndo(async () => {
    const scope = preview.scope
    let ids = preview.ids
    const checkScope = () => {
      if (scope?.stream.kind === 'view') database.savedViews.get(scope.stream.id, scope.viewRevision)
      if (scope?.stream.kind === 'label') database.labels.require(labelId(scope.stream.id))
    }
    checkScope()
    if (scope || (localReadsActive && !standalone)) {
      const stream = scope?.stream ?? { kind: 'all', id: 'all', title: 'All' }
      // Search previews can include unsubscribed feeds. Recheck those IDs across the archive.
      const options = scope?.options ?? { includeMuted: true, includeInactive: true }
      ids = (await withRequestSignal(request, response, signal => search.select(stream, options,
        { kind: 'preview', withRevisions: false, ids }, signal))).ids
    }
    if (!standalone && ids.length) {
      const unread = new Set(await withRequestSignal(request, response, signal =>
        backend.entryIds({ kind: 'all', id: 'all', title: 'All' }, true, signal)))
      ids = ids.filter(id => unread.has(id))
    }
    checkScope()
    if (!bulkPreviews.delete(token) || preview.expires < Date.now())
      throw new SearchSnapshotError('The preview expired. Check the count again.')
    return { ids, revisions: preview.revisions }
  })
  response.json({ count, undoToken })
}))

app.post('/api/streams/mark-read', asyncRoute(async (request, response) => {
  const { count, undoToken } = await markReadWithUndo(async () => {
    const stream = parseStreamBody(request.body)
    const remoteIds = standalone || stream.kind === 'view' || stream.kind === 'label' ? [] : await backend.entryIds(stream, true)
    const localIds = localReadsActive || stream.kind === 'view' || stream.kind === 'label'
      ? (await withRequestSignal(request, response, signal => search.select(stream, {}, { kind: 'preview', withRevisions: false }, signal))).ids
      : []
    return { ids: [...new Set([...remoteIds, ...localIds])] }
  })
  response.json({ ok: true, count, undoToken })
}))

app.post('/api/streams/mark-relative-read', asyncRoute(async (request, response) => {
  const input = request.body || {}
  const anchorId = String(input.anchorId || '')
  const direction = String(input.direction || '')
  const rawQuery = String(input.query || '')
  checkSearchSize(rawQuery)
  const query = rawQuery.trim()
  if (!anchorId) return response.status(400).json({ error: 'An article is required' })
  if (direction !== 'above' && direction !== 'below') return response.status(400).json({ error: 'Unknown relative direction' })

  const result = await markReadWithUndo(async () => {
    const stream = parseStreamBody(input.stream)
    const checkOrder = () => {
      if (input.order && input.order !== database.streamOrder(stream))
        throw new SearchSnapshotError('Article order changed. Refresh before marking above or below.')
    }
    checkOrder()
    if (localReadsActive || stream.kind === 'view' || stream.kind === 'label') {
      const unreadOnly = (stream.kind !== 'starred' || Boolean(query)) && input.unreadOnly !== false
      const options = { unreadOnly, query, after: String(input.after || ''), before: String(input.before || '') }
      const snapshot = String(input.snapshot || '')
      const displayedIds: unknown = input.displayedIds
      if (displayedIds !== undefined && (!Array.isArray(displayedIds) || displayedIds.length > MAX_DISPLAYED_SEARCH_IDS ||
        !displayedIds.every(id => typeof id === 'string') || !displayedIds.includes(anchorId)))
        throw new BackendValidationError('Invalid displayed search results. Refresh the search.')
      if (displayedIds && !snapshot) throw new SearchSnapshotError('The search results changed. Refresh the search.')
      const selection = await withRequestSignal(request, response, signal => search.select(stream, options,
        { kind: 'relative', anchorId, direction, snapshot, displayedIds, withRevisions: Boolean(standalone) }, signal))
      if (stream.kind === 'view') database.savedViews.get(stream.id, stream.revision)
      checkOrder()
      return selection
    }
    if (query) throw new SearchSnapshotError('Relative read actions need the local Paper index while searching')
    const [orderedIds, unreadIds] = await Promise.all([backend.entryIds(stream, false), backend.entryIds(stream, true)])
    const anchorIndex = orderedIds.indexOf(anchorId)
    const candidates = anchorIndex < 0 ? [] : direction === 'above' ? orderedIds.slice(0, anchorIndex) : orderedIds.slice(anchorIndex + 1)
    const unreadSet = new Set(unreadIds)
    return { ids: candidates.filter(id => unreadSet.has(id)) }
  })
  response.json({ ok: true, ...result })
}))

app.post('/api/undo', asyncRoute(async (request, response) => {
  const token = String(request.body?.token || '')
  if (standalone) {
    const change = standalone.state.undo(token)
    return response.json({ ok: true, count: change.ids.length, ...change })
  }
  const undo = database.getUndo(token)
  if (!undo) return response.status(410).json({ error: 'That undo has expired' })
  await synchronizer.editEntries(undo.entryIds, undo.operation, 'undo')
  database.deleteUndo(token)
  response.json({ ok: true, count: undo.entryIds.length })
}))

app.post('/api/settings/connections/test-save/:destination', asyncRoute(async (request, response) => {
  response.set('Cache-Control', 'no-store')
  const id = String(request.params.destination)
  if (!isDestination(id)) return response.status(404).json({ error: 'Unknown save destination.' })
  try {
    await connectionSettings.destinationTestClient(id, request.body).test()
    response.json({ ok: true })
  } catch (error) {
    response.status(error instanceof SettingsValidationError ? 400 : 422).json({
      error: error instanceof SettingsValidationError || error instanceof DestinationError ? error.message : 'Could not test the connection.',
    })
  }
}))

app.post('/api/save/library', (request, response) => {
  if (!standalone) return response.status(422).json({ error: 'Saving links requires a standalone library.' })
  const { id, created } = saveLibraryUrl(database, backend.identity.id, request.body ?? {})
  if (created) standalone.state.invalidate()
  response.status(created ? 201 : 200).json({ id })
})

app.post('/api/save/:destination', asyncRoute(async (request, response) => {
  const id = String(request.params.destination)
  if (!isDestination(id)) return response.status(404).json({ error: 'Unknown save destination.' })
  const client = connectionSettings.destination(id)
  const { name } = client
  if (!client.configured) return response.status(503).json({ error: `${name} is not configured.` })
  const { url, title, tags = [] } = request.body ?? {}
  const articleUrl = typeof url === 'string' && url.length <= 8192 ? URL.parse(url) : null
  if (!articleUrl || !['http:', 'https:'].includes(articleUrl.protocol) || articleUrl.username || articleUrl.password) {
    return response.status(400).json({ error: 'A valid article URL is required.' })
  }
  if (typeof title !== 'string' || title.length > 8192) {
    return response.status(400).json({ error: 'Paper accepts article titles up to 8192 characters long.' })
  }
  if (!Array.isArray(tags) || tags.length > 256) {
    return response.status(400).json({ error: 'Paper accepts a list of up to 256 tags per article.' })
  }
  if (tags.some(tag => typeof tag !== 'string' || tag.length > 1024)) {
    return response.status(400).json({ error: 'Paper accepts tag names up to 1024 characters long.' })
  }
  try {
    const note = await client.save({ url, title, tags })
    response.json({ ok: true, note })
  } catch (error) {
    response.status(502).json({ error: error instanceof DestinationError ? error.message : `Could not save to ${name}.` })
  }
}))

app.post('/api/readwise', asyncRoute(async (request, response) => {
  if (!readwise.configured) return response.status(503).json({ error: 'Readwise is not configured.' })
  const url = String(request.body?.url || '')
  const title = String(request.body?.title || '')
  if (!/^https?:\/\//i.test(url)) return response.status(400).json({ error: 'A valid article URL is required' })
  const result = await readwise.save(url, title)
  database.recordReadwiseSave(url)
  response.json({ ok: true, result, savedAt: new Date().toISOString() })
}))

app.post('/api/notes', asyncRoute(async (request, response) => {
  if (!kirby.configured) return response.status(503).json({ error: 'Kirby note publishing is not configured.' })
  const title = String(request.body?.title || '').trim().slice(0, 240)
  const sourceUrl = String(request.body?.sourceUrl || '').trim()
  const quote = String(request.body?.quote || '').trim().slice(0, 50_000)
  if (!title) return response.status(400).json({ error: 'The source article needs a title' })
  if (!/^https?:\/\//i.test(sourceUrl)) return response.status(400).json({ error: 'The source article needs a valid URL' })
  if (!quote) return response.status(400).json({ error: 'Select some article text first' })
  response.status(201).json({ ok: true, result: await kirby.createNote({ title, sourceUrl, quote }) })
}))

app.get('/api/feed-overrides/:id', (request, response) => {
  response.set('Cache-Control', 'no-store').json(database.feedOverrides.view(request.params.id))
})
app.put('/api/feed-overrides/:id', (request, response) => {
  response.set('Cache-Control', 'no-store').json(database.feedOverrides.save(request.params.id, request.body))
})

app.post('/api/fulltext', fullTextRoute(reader))

app.post('/api/x/thread', asyncRoute(async (request, response) => {
  if (!config.rssHub.baseUrl) return response.status(503).json({ error: 'X threads need an RSSHub connection.' })
  response.json({ posts: await xThreads.load(String(request.body?.url || '')) })
}))

app.get('/api/x/media', asyncRoute(async (request, response) => {
  if (!authConnections.register(cookie(request), response)) return
  await withRequestSignal(request, response, signal => streamXMedia(String(request.query.url || ''), request, response,
    database.auth.enabled(), AbortSignal.any([signal, shutdownController.signal])))
}))

app.post('/api/feeds/preview', asyncRoute(async (request, response) => {
  const preview = await previewFeed(String(request.body?.url || ''), config.trustedFeedOrigins)
  response.json({ ...preview, url: displayFeedUrl(preview.url), title: displayFeedTitle(preview.title) })
}))
app.post('/api/feeds/repair', asyncRoute(async (request, response) => {
  const id = String(request.body?.id || '')
  backend.validateFeedId(id, 'repair')
  if (request.body?.suggested === true) throw new BackendValidationError('Reload feed details before using the suggested address.')
  const { repairRef, expectedUrl } = request.body ?? {}
  const state = () => standalone ? database.feedFetch.get(backend.identity.id, id) : null
  const suggestedAddress = () => resolveFeedRepair(state(), repairRef)
  const preview = await previewFeed(repairRef === undefined ? String(request.body?.url || '') : suggestedAddress(), config.trustedFeedOrigins)
  // Recheck after network I/O. A poll or another repair can change the suggestion.
  const url = repairRef === undefined ? preview.url : suggestedAddress()
  let expected = String(expectedUrl || '')
  if (expected && !/^https?:\/\//i.test(expected)) {
    const current = standalone ? state()?.url : subscriptionList(await backend.navigation()).find(({ feed }) => feed.id === id)?.feed.url
    if (!current || expected !== privateFeedRef(id, current)) throw new BackendValidationError('The feed URL changed. Reload subscriptions.')
    expected = current
  }
  await synchronizer.repairFeed(id, url, expected)
  response.json({ ok: true })
}))

app.post('/api/feeds', asyncRoute(async (request, response) => {
  const url = subscriptionUrl(String(request.body?.url || ''))
  const title = String(request.body?.title || '').trim().slice(0, 240)
  const folder = String(request.body?.folder || '').trim().slice(0, 120)
  if (!url) return response.status(400).json({ error: 'Enter a complete feed URL without embedded credentials.' })
  await synchronizer.addFeed(url, title, folder)
  response.status(201).json({ ok: true })
}))

app.patch('/api/feeds', asyncRoute(async (request, response) => {
  const id = String(request.body?.id || '').trim()
  const title = String(request.body?.title || '').trim().slice(0, 240)
  const folder = String(request.body?.folder || '').trim().slice(0, 120)
  const currentFolder = String(request.body?.currentFolder || '').trim().slice(0, 120)
  backend.validateFeedId(id, 'edit')
  if (!title) return response.status(400).json({ error: 'The feed needs a title' })
  await synchronizer.editFeed(id, title, folder, currentFolder)
  response.json({ ok: true })
}))

app.delete('/api/feeds', asyncRoute(async (request, response) => {
  const query = request.query.id
  const ids = request.body?.id !== undefined || query === undefined
    ? [String(request.body?.id || '').trim()]
    : [...new Set((Array.isArray(query) ? query : [query]).flatMap(value => String(value).split(',').map(id => id.trim())))]
  for (const id of ids) backend.validateFeedId(id, 'remove')
  for (const id of ids) await synchronizer.removeFeed(id)
  response.json({ ok: true })
}))

app.post('/api/internal/briefings/generate', requireInternalSecret, asyncRoute(async (request, response) => {
  if (!providerConfigured(config)) return response.status(503).json({ error: AI_UNAVAILABLE })
  if (!config.ai.briefingsEnabled || !aiEnabled(config)) return response.status(503).json({ error: 'Briefing generation is disabled. Enable it in Settings.' })
  const kind = request.body?.kind === 'evening' ? 'evening' : 'morning'
  const briefing = await withRequestSignal(request, response, signal => briefings.generate(kind, false, signal, 'scheduled'))
  response.json({
    id: briefing.id,
    subject: briefing.subject,
    html: briefing.html,
    text: briefing.text,
    entryCount: database.entryIdsForBriefing(briefing.id).length,
    cutoff: briefing.cutoff,
  })
}))

app.post('/api/internal/briefings/:id/render', requireInternalSecret, asyncRoute(async (request, response) => {
  const rendered = await briefings.renderExisting(String(request.params.id))
  if (!rendered) return response.status(404).json({ error: 'Briefing not found' })
  response.json({
    id: String(request.params.id),
    subject: rendered.subject,
    html: rendered.html,
    text: rendered.text,
    entryCount: database.entryIdsForBriefing(String(request.params.id)).length,
  })
}))

app.post('/api/internal/briefings/:id/delivered', requireInternalSecret, asyncRoute(async (request, response) => {
  const briefing = database.getBriefing(String(request.params.id))
  if (!briefing) return response.status(404).json({ error: 'Briefing not found' })
  database.markDelivered(briefing.id)
  response.json({ ok: true })
}))

app.get('/briefings/:id/confirm', (request, response) => {
  response.set('Cache-Control', 'no-store')
  const briefing = database.getBriefing(String(request.params.id))
  const token = String(request.query.token || '')
  if (!briefing || !token || !briefings.verifyToken(briefing, token)) return response.status(404).send(messagePage('This link is not valid.', 'Paper could not find this briefing.'))
  const counts = database.briefingReadCounts(briefing.id)
  const count = counts.entryCount - counts.missingCount
  if (briefing.acknowledgedAt && !counts.unreadCount) return response.send(messagePage('Already marked read.',
    counts.missingCount ? `${count} available ${count === 1 ? 'entry from this briefing is' : 'entries from this briefing are'} read in Paper. ${counts.missingCount} source ${counts.missingCount === 1 ? 'story is' : 'stories are'} unavailable.` : `${count} entries from this briefing are read in Paper.`))
  response.send(confirmPage(briefing.id, token, count, briefing.kind, counts.missingCount))
})

app.post('/briefings/:id/confirm', asyncRoute(async (request, response) => {
  response.set('Cache-Control', 'no-store')
  const briefing = database.getBriefing(String(request.params.id))
  const token = String(request.body?.token || '')
  if (!briefing || !token || !briefings.verifyToken(briefing, token)) return response.status(404).send(messagePage('This link is not valid.', 'Paper did not change article state.'))
  let result
  try { result = await briefingLibrary.markRead(briefing.id) }
  catch (error) {
    if (error instanceof BriefingReadError) return response.status(error.status).send(messagePage('Could not mark this briefing read.', error.message))
    throw error
  }
  response.send(messagePage('You are caught up.', result.briefing.missingCount
    ? `Paper marked ${result.sourceIds.length} available ${result.sourceIds.length === 1 ? 'entry' : 'entries'} in this briefing as read. ${result.briefing.missingCount} source ${result.briefing.missingCount === 1 ? 'story is' : 'stories are'} unavailable.`
    : 'Paper marked the entries in this briefing as read.'))
}))

serveClient(app)

app.use((error: Error & { type?: string; status?: number }, request: Request, response: Response, next: NextFunction) => {
  if (response.destroyed) return
  if (response.headersSent) return next(error)
  if (error.type === 'entity.parse.failed' || (error instanceof SyntaxError && error.status === 400)) return response.status(400).json({ error: 'Invalid JSON body.' })
  if ([5, 6].includes((error as Error & { errcode?: number }).errcode || 0)) return response.status(503).set('Retry-After', '1').json({ error: 'The library is busy. Try again.' })
  if (error instanceof SearchSnapshotError) return response.status(409).json({ error: error.message })
  if (error instanceof ViewConflict) return response.status(409).json({ error: error.message })
  if (error instanceof ReaderError || error instanceof ArticleRuleError) return response.status(error.status).json({ error: error.message })
  if (error instanceof SearchLimitError) return response.status(400).json({ error: error.message })
  if (error instanceof AnnotationError) return response.status(error.status).json({ error: error.message })
  if (error instanceof AiLimitError) return response.status(429).json({ error: error.message })
  if (error instanceof SearchUnavailableError) return response.status(503).json({ error: error.message })
  if (error.type === 'entity.too.large') return response.status(413).json({ error: 'Request body is too large.' })
  if (error instanceof ReadingPreferenceConflict) return response.status(409).json({ error: error.message, code: error.code, snapshot: error.snapshot })
  if (error instanceof StateConflictError) return response.status(409).json({ code: 'state-conflict', error: error.message, states: error.states })
  if (error instanceof UndoExpiredError) return response.status(410).json({ error: error.message })
  if (error instanceof BackendValidationError || (error instanceof FeedHttpError && error.code === 'policy')) return response.status(400).json({ error: error.message })
  console.error(`${request.method} ${request.path}`, error)
  response.status(500).json({ error: 'Internal server error.' })
})

handler = app
function onListening() {
  const listeningMs = Math.round(process.uptime() * 1000)
  server.emit('reader-ready')
  console.log(`Paper is listening on port ${(server.address() as { port: number }).port}`)
  if (!database.auth.enabled()) console.log(`Paper owner setup code, valid for 15 minutes: ${database.auth.setupCode()}`)
  logMemory('listening')
  feedIcons?.start()
  webhooks.start()
  readwiseSync.start()
  briefingDelivery.start()
  runRuleBackfill()
  setImmediate(async () => {
    if (shuttingDown) return
    const started = performance.now()
    pulseStarted = true
    await pulse.start()
    console.info(`HTTP listening after ${listeningMs} ms, Pulse first tick took ${Math.round(performance.now() - started)} ms`)
  })
}
if (server.listening) onListening()
else server.listen(config.port, config.host, onListening)

function parseRevisions(value: unknown): Record<string, number> | undefined {
  if (value === undefined) return undefined
  if (!value || typeof value !== 'object' || Array.isArray(value) || Object.values(value).some(revision => !Number.isSafeInteger(revision) || Number(revision) < 0)) throw new BackendValidationError('Send valid article revisions.')
  return value as Record<string, number>
}
async function markReadWithUndo(select: () => Promise<{ ids: string[]; revisions?: Record<string, number> }>) {
  const token = crypto.randomBytes(24).toString('base64url')
  const expiresAt = new Date(Date.now() + UNDO_LIFETIME_MS).toISOString()
  if (synchronizer instanceof BackendSynchronizer) {
    const ids = await synchronizer.editSelectedEntries(async () => (await select()).ids, 'read', 'stream')
    if (ids.length) database.createUndo({ token, operation: 'unread', entryIds: ids, expiresAt })
    return { ids, count: ids.length, undoToken: ids.length ? token : '' }
  }
  const { ids, revisions } = await select()
  const change = standalone!.state.editEntries(ids, 'read', { origin: 'stream', expectedRevisions: revisions, undo: { token, expiresAt } })
  return { ids, count: change.ids.length, undoToken: change.undoToken }
}

async function shutdown() {
  if (shuttingDown) return
  shuttingDown = true
  shutdownController.abort()
  const iconsStopped = feedIcons?.stop()
  const hooksStopped = webhooks.stop()
  const readwiseStopped = readwiseSync.stop()
  const pushStopped = pushDevices.stop()
  const deliveryStopped = briefingDelivery.stop()
  await greader.close()
  clearInterval(activityTimer)
  clearInterval(memoryTimer)
  clearInterval(briefingEventsTimer)
  // Native SQLite can delay both worker termination and process.exit(). At the
  // deadline, OS teardown kills every thread and releases its locks without
  // cleanup. SQLite crash recovery applies on the next open.
  const deadline = setTimeout(() => process.kill(process.pid, 'SIGKILL'), 30_000)
  const stopped = new Promise<void>(resolve => server.close(() => resolve()))
  for (const [socket, open] of openResponses) if (!open) socket.end()
  const searchStopped = search.close()
  for (const response of eventResponses) response.end()
  headlines.setEnabled(false)
  pulse.setEnabled(false)
  pulse.stop()
  discussions.stopAll()
  await retention.stop()
  await synchronizer.stop()
  await stopped
  await drainRequests()
  await Promise.all([headlines.drain(), pulse.drain(), topics.drain(), discussions.drain()])
  await searchStopped
  await iconsStopped
  await hooksStopped
  await readwiseStopped
  await pushStopped
  await deliveryStopped
  await briefingWork
  await database.drain(true)
  storage.close()
  clearTimeout(deadline)
}
for (const signal of ['SIGINT', 'SIGTERM'] as const) process.once(signal, () => {
  void shutdown().catch(() => {
    // Keep the referenced deadline and storage lock alive. process.exit() here
    // could block the main thread while joining a busy native worker.
    console.error('Paper could not finish shutdown; waiting for forced termination.')
    process.exitCode = 1
  })
})

function logMemory(stage: string) {
  const { rss, heapUsed, heapTotal } = process.memoryUsage()
  const mb = (bytes: number) => Math.round(bytes / 1024 / 1024)
  console.log(`Paper memory ${stage}: rss=${mb(rss)}MB heap=${mb(heapUsed)}/${mb(heapTotal)}MB`)
}

function parseStream(request: Request): StreamRef {
  if (request.query.label !== undefined) return parseStreamBody({ kind: 'label', id: request.query.label })
  return parseStreamBody({ kind: request.query.kind, id: request.query.id, title: request.query.title })
}

function queryLimit(value: unknown, fallback: number, max: number) {
  const limit = typeof value === 'string' && value.trim() ? Number(value) : NaN
  return Number.isFinite(limit) ? Math.min(max, Math.max(1, Math.trunc(limit))) : fallback
}

function revisionHash(value: unknown) {
  return crypto.createHash('sha256').update(JSON.stringify(value)).digest('hex')
}

function deleteRevision(request: Request) {
  if (request.body?.revision !== undefined) return request.body.revision
  const query = request.query.revision
  if (query !== undefined) return typeof query === 'string' && /^\d+$/.test(query) ? Number(query) : undefined
  const header = /^(?:(?:W\/)?"(\d+)"|(\d+))$/.exec(request.get('If-Match')?.trim() || '')
  return header ? Number(header[1] ?? header[2]) : undefined
}

function parseStreamBody(input: Record<string, unknown> | undefined) {
  const kind = String(input?.kind || 'all') as StreamKind
  if (!['all', 'starred', 'category', 'feed', 'view', 'label'].includes(kind)) throw new BackendValidationError('Unknown stream')
  const id = String(input?.id || kind)
  const title = String(input?.title || '')
  if (kind === 'view') {
    const { query: viewQuery, revision } = database.savedViews.get(id)
    if (input?.viewQuery !== undefined && input.viewQuery !== viewQuery) throw new ViewConflict('This view changed. Refresh before continuing.')
    return { kind: 'view' as const, id, title, viewQuery, revision }
  }
  if (kind === 'label') database.labels.require(labelId(input?.id))
  return { kind, id, title }
}

function stringArray(input: unknown): string[] {
  return Array.isArray(input) ? input.map(String).filter(Boolean) : []
}

function requireInternalSecret(request: Request, response: Response, next: NextFunction) {
  const supplied = String(request.header('x-paper-secret') || '')
  const actual = Buffer.from(supplied)
  const expected = Buffer.from(config.internalSecret)
  if (actual.length !== expected.length || !crypto.timingSafeEqual(actual, expected)) return response.status(401).json({ error: 'Unauthorized' })
  next()
}


function confirmPage(id: string, token: string, count: number, kind: string, missingCount = 0): string {
  return pageShell(`
    <p class="eyebrow">Paper ${escapeHtml(kind)} briefing</p>
    <h1>Mark this briefing read?</h1>
    <p>Paper will mark ${count} represented ${count === 1 ? 'entry' : 'entries'} as read. Other unread entries will stay untouched.</p>
    ${missingCount ? `<p>${missingCount} source ${missingCount === 1 ? 'story is' : 'stories are'} unavailable. The remaining stories and the briefing will be marked read.</p>` : ''}
    <form method="post" action="/briefings/${escapeHtml(id)}/confirm">
      <input type="hidden" name="token" value="${escapeHtml(token)}">
      <button type="submit">Mark ${count} ${count === 1 ? 'entry' : 'entries'} read</button>
    </form>
    <a class="quiet" href="/">Go to Paper</a>
  `)
}

function messagePage(title: string, copy: string): string {
  return pageShell(`<p class="eyebrow">Paper</p><h1>${escapeHtml(title)}</h1><p>${escapeHtml(copy)}</p><a class="button" href="/">Open Paper</a>`)
}

function pageShell(content: string): string {
  return `<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><title>Paper</title><style>
    *{box-sizing:border-box}body{margin:0;background:#f5f0eb;color:#2d2d2d;font-family:Inter,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;min-height:100vh;display:grid;place-items:center;padding:24px}.card{width:min(560px,100%);background:#faf5f0;border:1px solid #e1dcd7;border-radius:24px;padding:42px;box-shadow:0 20px 60px rgba(30,30,25,.1)}.eyebrow{font-size:12px;text-transform:uppercase;letter-spacing:.14em;font-weight:800;margin:0 0 28px}h1{font-size:36px;line-height:1.05;letter-spacing:-.04em;margin:0 0 16px}p{font-size:17px;line-height:1.55;color:#616161}button,.button{display:inline-block;border:0;border-radius:9px;background:#fe852e;color:#2d2d2d;font:700 15px inherit;padding:14px 18px;text-decoration:none;cursor:pointer;margin:16px 0}.quiet{display:block;color:#616161;margin-top:8px}@media(max-width:600px){.card{padding:30px 24px}h1{font-size:31px}}
  </style></head><body><main class="card">${content}</main></body></html>`
}
