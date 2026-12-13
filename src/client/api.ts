import type { DiagnosticReport, DiagnosticsRange, DiagnosticsSettings, DiagnosticsSummary } from '../shared/diagnostics'
import type { ArticleLabel, LabelSummary } from '../shared/article-labels'
import type { SavedView, ViewCount } from '../shared/saved-views'
import type { OfflineEdit, OfflineReceipt } from '../shared/offline'
import type { FeedOverrideView, FeedOverrideUpdate } from '../shared/feed-overrides'
import { PlaybackQueue, type PlaybackPosition } from './playback'
import { checkSearchSize, SEARCH_SIZE_HINT } from '../server/search-query'
import type { Annotation, AnnotationPage, NewAnnotation } from '../shared/annotations'
import type { ReadwiseSyncStatus } from '../shared/readwise'
import type { ReadingSnapshot, ReadingWrite, ReadingWriteResult } from '../server/reading-preference-values'
import type { WebhookCreate, WebhookSettings, WebhookSubscription } from '../shared/webhooks'
import type { AiActivityView, AiPolicy } from '../shared/ai-activity'
import type { RetentionPolicy, RetentionPreview, RetentionView } from '../shared/retention'
import type { FeedMaintenance, StaleDays, FeedCheckResult, FeedChecksView, FeedCheckRevision, FeedCheckTarget } from '../shared/feed-checks'
import type { OrganizationRequest, OrganizationResponse, OrganizationView } from '../shared/organization'
import type { PulsePayload, StoryChoice } from '../shared/pulse'
import type { CollectionAnswer } from '../shared/discussion'
import type { ConnectionsSettings, ConnectionsUpdate, DestinationUpdate, SaveDestination, SaveDestinationId } from '../shared/connections'
import type { BriefingGenerationStatus, BriefingKind, BriefingReadResult } from '../shared/briefings'
import type { DeliveryHistoryItem, SmtpUpdate } from '../shared/briefing-delivery'
import type { ActivityRecord, ArticleReport, BriefingDetail, BriefingSummary, CoverageFeedback, Entry, EntryPage, FullArticle, MuteFilter, NavigationPayload, StreamRef, XThreadPost } from './types'

export class ApiError extends Error {
  constructor(message: string, readonly status: number, readonly code?: string, readonly currentRevision?: number, readonly states?: Record<string, { read: boolean; starred: boolean; revision: number }>, readonly snapshot?: ReadingSnapshot) { super(message) }
}

async function request<T>(url: string, init?: RequestInit): Promise<T> {
  const response = await fetch(url, {
    ...init,
    signal: init?.signal || (typeof AbortSignal.timeout === 'function' ? AbortSignal.timeout(90000) : undefined),
    headers: { 'Content-Type': 'application/json', ...init?.headers },
  })
  const payload = await response.json().catch(() => null)
  if (!response.ok) throw new ApiError(payload?.error || `Request failed with ${response.status}`, response.status, payload?.code, payload?.currentRevision, payload?.states, payload?.snapshot)
  return payload as T
}

function sourceRequestSignal(signal?: AbortSignal): AbortSignal | undefined {
  return signal && typeof AbortSignal.any === 'function' && typeof AbortSignal.timeout === 'function'
    ? AbortSignal.any([signal, AbortSignal.timeout(90000)]) : signal
}

export const playback = new PlaybackQueue(item => request<PlaybackPosition>('/api/playback', {
  method: 'POST', body: JSON.stringify(item), keepalive: true,
}))

const webhooks = '/api/settings/connections/webhooks'
const readwiseSettings = '/api/settings/readwise'
function annotationPage({ entryId, before, limit, query, signal }: {
  entryId?: string; before?: number; limit?: number; query?: string; signal?: AbortSignal
}): Promise<AnnotationPage> {
  const params = new URLSearchParams()
  if (entryId !== undefined) params.set('entryId', entryId)
  if (before !== undefined) params.set('before', String(before))
  if (limit !== undefined) params.set('limit', String(limit))
  if (query) params.set('q', query)
  return request('/api/annotations?' + params, { signal })
}

export const api = {
  saveLabel: (title: string, id?: number) => request<LabelSummary>(id === undefined ? '/api/labels' : `/api/labels/${id}`, {
    method: id === undefined ? 'POST' : 'PATCH', body: JSON.stringify({ title }),
  }),
  deleteLabel: (id: number) => request<{ ok: boolean }>(`/api/labels/${id}`, { method: 'DELETE' }),
  attachLabel: (entryId: string, input: { labelId: number } | { title: string }) =>
    request<{ labels: ArticleLabel[] }>(`/api/entries/${encodeURIComponent(entryId)}/labels`, { method: 'POST', body: JSON.stringify(input) }),
  detachLabel: (entryId: string, labelId: number) =>
    request<{ labels: ArticleLabel[] }>(`/api/entries/${encodeURIComponent(entryId)}/labels/${labelId}`, { method: 'DELETE' }),
  viewCounts: (signal: AbortSignal) => request<Record<string, ViewCount>>('/api/views/counts', { signal }),
  viewCount: (query: string, unreadOnly: boolean, signal: AbortSignal) => request<ViewCount>('/api/views/count', { method: 'POST', body: JSON.stringify({ query, unreadOnly }), signal }),
  saveView: (title: string, query: string, view?: SavedView) => request(view ? '/api/views/' + view.id : '/api/views', {
    method: view ? 'PATCH' : 'POST', body: JSON.stringify({ title, query, revision: view?.revision }),
  }),
  deleteView: (view: SavedView) => request('/api/views/' + view.id, { method: 'DELETE', body: JSON.stringify({ revision: view.revision }) }),
  moveView: (id: string, direction: 'up' | 'down', expectedOrderRevision: string) => request('/api/views/' + id + '/move', { method: 'POST', body: JSON.stringify({ direction, expectedOrderRevision }) }),
  annotationPage,
  annotationArticleIds: (after: string) => request<string[]>('/api/annotations/articles?' + new URLSearchParams({ after })),
  async annotations(entryId: string, signal?: AbortSignal) {
    const items: Annotation[] = []
    let before: number | undefined
    do {
      const page = await annotationPage({ entryId, before, signal })
      items.push(...page.items)
      before = page.next ?? undefined
    } while (before)
    return items
  },
  addAnnotation: (data: NewAnnotation) => request<{ id: number }>('/api/annotations', { method: 'POST', body: JSON.stringify(data) }),
  editNote: (id: number, revision: number, note: string) => request<{ ok: boolean }>(`/api/annotations/${id}`, { method: 'PATCH', body: JSON.stringify({ revision, note }) }),
  removeAnnotation: (id: number, revision: number) => request<{ ok: boolean }>(`/api/annotations/${id}`, { method: 'DELETE', body: JSON.stringify({ revision }) }),
  readingPreferences: () => request<ReadingSnapshot>('/api/settings/reading', { cache: 'no-store' }),
  saveReadingPreferences: (write: ReadingWrite) => request<ReadingWriteResult>('/api/settings/reading', { method: 'PATCH', body: JSON.stringify(write) }),
  webhooks: () => request<WebhookSettings>(webhooks),
  createWebhook: (settings: WebhookCreate) => request<{ secret?: string }>(webhooks, { method: 'POST', body: JSON.stringify(settings) }),
  updateWebhook: (id: string, settings: WebhookSubscription) => request(webhooks + '/' + id, { method: 'PATCH', body: JSON.stringify(settings) }),
  removeWebhook: (id: string) => request(webhooks + '/' + id, { method: 'DELETE' }),
  testWebhook: (id: string) => request(webhooks + '/' + id + '/test', { method: 'POST' }),
  rotateWebhook: (id: string) => request<{ secret: string }>(webhooks + '/' + id + '/rotate', { method: 'POST' }),
  retryWebhook: (id: string) => request(webhooks + '/deliveries/' + id + '/retry', { method: 'POST' }),
  sendToWebhook: (id: string) => request<{ count: number; message: string }>('/api/entries/send-to-webhook', { method: 'POST', body: JSON.stringify({ id }) }),
  retention: () => request<RetentionView>('/api/retention'),
  previewRetention: (policy: RetentionPolicy) => request<RetentionPreview>('/api/retention/preview', { method: 'POST', body: JSON.stringify({ policy }) }),
  saveRetention: (policy: RetentionPolicy, revision: number, token?: string) => request<RetentionView>('/api/retention', { method: 'POST', body: JSON.stringify({ policy, revision, token }) }),
  feedMaintenance: () => request<FeedMaintenance>('/api/feed-checks/maintenance'),
  saveStaleDays: (staleDays: number[]) => request<{ staleDays: StaleDays }>('/api/feed-checks/maintenance', { method: 'PATCH', body: JSON.stringify({ staleDays }) }),
  feedOverrides: (feedId: string) => request<FeedOverrideView>(`/api/feed-overrides/${encodeURIComponent(feedId)}`),
  saveFeedOverrides: (feedId: string, overrides: FeedOverrideUpdate) =>
    request<FeedOverrideView>(`/api/feed-overrides/${encodeURIComponent(feedId)}`, { method: 'PUT', body: JSON.stringify(overrides) }),
  previewFeedOverrides: (feedId: string, entryId: string, overrides: FeedOverrideUpdate) =>
    request<FullArticle>('/api/fulltext', { method: 'POST', body: JSON.stringify({ entryId, preview: { feedId, overrides } }) }),
  feedChecks: () => request<FeedChecksView>('/api/feed-checks'),
  checkFeeds: (body: FeedCheckRevision & FeedCheckTarget) => request<{ results: FeedCheckResult[]; snapshot: FeedChecksView }>('/api/feed-checks/now', { method: 'POST', body: JSON.stringify(body) }),
  setCheckInterval: (body: FeedCheckRevision & { feedId?: string; intervalMinutes: number | null }) => request<{ snapshot: FeedChecksView }>('/api/feed-checks/interval', { method: 'POST', body: JSON.stringify(body) }),
  organization: (refresh = false, signal?: AbortSignal) => request<OrganizationView>(`/api/organization${refresh ? '?refresh=1' : ''}`, { signal: sourceRequestSignal(signal) }),
  organize: (requestBody: OrganizationRequest) => request<OrganizationResponse>('/api/organization/commands', { method: 'POST', body: JSON.stringify(requestBody) }),
  testSaveDestination: (id: SaveDestinationId, settings: DestinationUpdate) =>
    request<{ ok: boolean }>(`/api/settings/connections/test-save/${id}`, { method: 'POST', body: JSON.stringify(settings) }),
  saveArticle: (id: SaveDestinationId, url: string, title: string, tags: string[]) =>
    request<{ ok: boolean; note?: string }>(`/api/save/${id}`, { method: 'POST', body: JSON.stringify({ url, title, tags }) }),
  testAiConnection: (openai: ConnectionsUpdate['openai']) => request<{ available: boolean; message: string }>('/api/settings/connections/test-ai', { method: 'POST', body: JSON.stringify({ openai }) }),
  testSmtp: (smtp: SmtpUpdate) => request<{ message: string }>('/api/settings/connections/test-smtp', { method: 'POST', body: JSON.stringify({ smtp }) }),
  aiActivity: (feature: string, outcome: string) => request<AiActivityView>(`/api/settings/ai/activity?${new URLSearchParams({ feature, outcome })}`),
  saveAiPolicy: (policy: AiPolicy) => request<{ ok: boolean }>('/api/settings/ai/controls', { method: 'PUT', body: JSON.stringify(policy) }),
  briefingDeliveryHistory: () => request<DeliveryHistoryItem[]>('/api/settings/connections/briefing-delivery'),
  connections: () => request<ConnectionsSettings>('/api/settings/connections'),
  readwiseSync: () => request<ReadwiseSyncStatus>(readwiseSettings),
  verifyReadwise: (token: string) => request<ReadwiseSyncStatus>(readwiseSettings + '/verify', { method: 'POST', body: JSON.stringify({ token }) }),
  setReadwiseSync: (enabled: boolean) => request<ReadwiseSyncStatus>(readwiseSettings, { method: 'PATCH', body: JSON.stringify({ enabled }) }),
  clearReadwiseToken: () => request<ReadwiseSyncStatus>(readwiseSettings, { method: 'DELETE' }),
  backfillReadwise: () => request<ReadwiseSyncStatus>(readwiseSettings + '/backfill', { method: 'POST' }),
  updateConnections: (settings: ConnectionsUpdate) => request<ConnectionsSettings>('/api/settings/connections', { method: 'PATCH', body: JSON.stringify(settings) }),
  recentReading: (signal?: AbortSignal) => request<Entry[]>('/api/reading', { signal: sourceRequestSignal(signal) }),
  offlineState: async (id: string, signal?: AbortSignal) => {
    const { state } = await request<{ state: { read: boolean; starred: boolean; stateRevision?: number; modifiedAtMs?: number } | null }>(
      '/api/entries/offline-state', { method: 'POST', body: JSON.stringify({ id }), signal: sourceRequestSignal(signal) })
    if (state !== null && (typeof state?.read !== 'boolean' || typeof state.starred !== 'boolean')) throw new Error('Incomplete article state.')
    return state
  },
  reconcileOffline: (edit: Extract<OfflineEdit, { kind: 'progress' }>) => request<OfflineReceipt>('/api/reading/offline', { method: 'POST', body: JSON.stringify(edit) }),
  saveProgress: (id: string, position: number) => request<{ ok: boolean }>('/api/reading', { method: 'POST', body: JSON.stringify({ id, position }), keepalive: true }),
  previewRule: (query: string) => request<{ count: number; capped?: boolean; items: Array<Pick<Entry, 'id' | 'title' | 'feedTitle'>> }>('/api/rules/preview', { method: 'POST', body: JSON.stringify({ query }) }),
  addRule: (query: string, actions: MuteFilter['actions'], targetId: string, applyExisting: boolean) =>
    request<MuteFilter>('/api/rules', { method: 'POST', body: JSON.stringify({ query, actions, targetId, applyExisting }) }),
  editRule: (id: string, match: { query: string } | { phrase: string; scope: string; feedId: string },
    actions: MuteFilter['actions'], targetId: string, applyExisting: boolean) =>
    request<MuteFilter>('/api/rules/' + encodeURIComponent(id), {
      method: 'PATCH', body: JSON.stringify({ ...match, actions, targetId, applyExisting }),
    }),
  hiddenByRule: (id: string, after = '') => request<{ items: Array<Pick<Entry, 'id' | 'title'>>; next: string }>(
    '/api/rules/' + encodeURIComponent(id) + '/hidden?after=' + encodeURIComponent(after)),
  previewFilter: (phrase: string, scope: string, feedId: string) => request<{ count: number; items: Entry[]; truncated: boolean }>('/api/filters/preview', { method: 'POST', body: JSON.stringify({ phrase, scope, feedId }) }),
  previewFeed: (url: string) => request<{ url: string; title: string; items: Array<{ title: string; date: string }> }>('/api/feeds/preview', { method: 'POST', body: JSON.stringify({ url }) }),
  repairFeed: (id: string, target: { url: string } | { repairRef: string }, expectedUrl: string) => request<{ ok: boolean }>('/api/feeds/repair', { method: 'POST', body: JSON.stringify({ id, ...target, expectedUrl }) }),
  previewRead: (stream: StreamRef, query: string, after: string, before: string) => request<{ token: string; count: number }>('/api/streams/preview-read', { method: 'POST', body: JSON.stringify({ stream, query, after, before }) }),
  confirmRead: (token: string) => request<{ count: number; undoToken: string }>('/api/streams/confirm-read', { method: 'POST', body: JSON.stringify({ token }) }),
  navigation: () => request<NavigationPayload>('/api/navigation'),
  briefings: (signal?: AbortSignal) => request<BriefingSummary[]>('/api/briefings', { signal: sourceRequestSignal(signal) }),
  briefing: (id: string, signal?: AbortSignal) => request<BriefingDetail>(`/api/briefings/${encodeURIComponent(id)}`, { signal: sourceRequestSignal(signal) }),
  generateBriefing: (kind: BriefingKind) => request<BriefingGenerationStatus>('/api/briefings/generate', { method: 'POST', body: JSON.stringify({ kind }) }),
  briefingGenerationStatus: (signal: AbortSignal) => request<BriefingGenerationStatus>('/api/briefings/generate/status', { signal: sourceRequestSignal(signal) }),
  markBriefingRead: (id: string) => request<BriefingReadResult>(`/api/briefings/${encodeURIComponent(id)}/read`, { method: 'POST', body: '{}' }),
  briefingFeedback: (id: string, feedback: 'useful' | 'too_broad' | 'missed') =>
    request<{ ok: boolean; feedback: string }>(`/api/briefings/${encodeURIComponent(id)}/feedback`, { method: 'POST', body: JSON.stringify({ feedback }) }),
  pulse: () => request<PulsePayload>('/api/pulse'),
  collectionSuggestions: (id: string, revision: string, refresh: boolean, signal: AbortSignal) =>
    request<{ questions: string[] }>(`/api/discussion/collection/${encodeURIComponent(id)}/suggestions`, { method: 'POST', body: JSON.stringify({ revision, refresh }), signal: sourceRequestSignal(signal) }),
  collectionAnswer: (id: string, revision: string, question: string, previousAnswer: string | undefined, signal: AbortSignal) =>
    request<CollectionAnswer>(`/api/discussion/collection/${encodeURIComponent(id)}/answer`, { method: 'POST', body: JSON.stringify({ revision, question, previousAnswer }), signal: sourceRequestSignal(signal) }),
  setStoryChoice: (collectionId: string, choice: StoryChoice | null) => request<{ ok: boolean }>('/api/pulse/choice', {
    method: 'POST', body: JSON.stringify({ collectionId, ...(choice ?? { kind: 'clear' }) }),
  }),
  setBriefingStoryChoices: (enabled: boolean) => request<{ ok: boolean }>('/api/pulse/briefing-settings', { method: 'POST', body: JSON.stringify({ enabled }) }),
  visitPulse: (collectionId: string, sequence: number) => request<{ ok: boolean }>('/api/pulse/visit', { method: 'POST', body: JSON.stringify({ collectionId, sequence }), keepalive: true }),
  pulseFeedback: (action: 'not_same' | 'not_useful' | 'merge', clusterId: string, entryId = '', targetClusterId = '') =>
    request<CoverageFeedback>('/api/pulse/feedback', { method: 'POST', body: JSON.stringify({ action, clusterId, entryId, targetClusterId }) }),
  removePulseFeedback: (id: string) => request<{ ok: boolean }>(`/api/pulse/feedback/${encodeURIComponent(id)}`, { method: 'DELETE' }),
  diagnosticsSettings: (signal: AbortSignal) =>
    request<DiagnosticsSettings>('/api/settings/diagnostics', { signal: sourceRequestSignal(signal) }),
  saveDiagnosticsSettings: (acceptAppDiagnostics: boolean) =>
    request<DiagnosticsSettings>('/api/settings/diagnostics', { method: 'PUT', body: JSON.stringify({ acceptAppDiagnostics }) }),
  diagnosticsSummary: (days: DiagnosticsRange, signal: AbortSignal) =>
    request<DiagnosticsSummary>(`/api/diagnostics/summary?days=${days}`, { signal: sourceRequestSignal(signal) }),
  diagnosticsReports: (signal: AbortSignal, id?: number) =>
    request<DiagnosticReport[]>(`/api/diagnostics/reports?kind=diagnostic&${id === undefined ? 'includeStacks=false' : 'id=' + id}`,
      { signal: sourceRequestSignal(signal) }),
  activity: (limit = 100) => request<ActivityRecord[]>(`/api/activity?limit=${limit}`),
  filters: () => request<MuteFilter[]>('/api/filters'),
  addFilter: (phrase: string, scope: MuteFilter['scope'], feedId = '') =>
    request<MuteFilter>('/api/filters', { method: 'POST', body: JSON.stringify({ phrase, scope, feedId }) }),
  removeFilter: (id: string) => request<{ ok: boolean }>(`/api/filters/${encodeURIComponent(id)}`, { method: 'DELETE' }),
  reports: () => request<ArticleReport[]>('/api/reports'),
  reportArticle: (entryId: string, issue: ArticleReport['issue'], note: string, client: Record<string, unknown>) =>
    request<ArticleReport>('/api/reports', { method: 'POST', body: JSON.stringify({ entryId, issue, note, client }) }),
  setReportStatus: (id: string, status: ArticleReport['status']) =>
    request<{ ok: boolean }>(`/api/reports/${encodeURIComponent(id)}`, { method: 'PATCH', body: JSON.stringify({ status }) }),
  status: (signal?: AbortSignal) => request<{
    publicUrl?: string
    backend: 'standalone' | 'freshrss' | 'miniflux'
    backendInstance: string
    discussionConfigured: boolean
    manualWebhooks: Array<{ feedId: string; folderId: string }>
    saveDestinations: SaveDestination[]
    readwiseConfigured: boolean
    kirbyConfigured: boolean
    briefingConfigured: boolean
    unreadBriefings: number
    sync: { lastCompletedAt: string | null; running?: boolean; lastError?: string | null }
  }>('/api/status', { signal: sourceRequestSignal(signal) }),
  reload: () => request<{ ok: boolean }>('/api/reload', { method: 'POST' }),
  setStreamOrder: (stream: StreamRef, order: 'newest' | 'oldest') => request<{ ok: boolean; order: 'newest' | 'oldest' }>('/api/streams/order', { method: 'POST', body: JSON.stringify({ stream, order }) }),
  entries: async (stream: StreamRef, unread: boolean, query = '', continuation = '', signal?: AbortSignal, dates: { after?: string; before?: string } = {}, reverse = false) => {
    const params = new URLSearchParams({ kind: stream.kind, id: stream.id, title: stream.title, unread: unread ? '1' : '0' })
    if (reverse) params.set('reverse', '1')
    if (query) {
      checkSearchSize(query)
      params.set('q', query)
    }
    if (dates.after) params.set('after', dates.after)
    if (dates.before) params.set('before', dates.before)
    if (continuation) params.set('continuation', continuation)
    try {
      return await request<EntryPage>(`/api/entries?${params}`, { signal: sourceRequestSignal(signal) })
    } catch (error) {
      if (query && error instanceof ApiError && error.status === 431) throw new ApiError(SEARCH_SIZE_HINT, 431)
      throw error
    }
  },
  entryByNumber: (number: number) => request<{ entry: Entry }>(`/api/entries/number/${number}`),
  entry: async (id: string) => {
    await playback.waitForArticle(id)
    return request<{ entry: Entry | null }>('/api/entries/item', { method: 'POST', body: JSON.stringify({ id }) })
  },
  editState: async (ids: string[], operation: 'read' | 'unread' | 'star' | 'unstar', origin: 'reader' | 'pulse' | 'automatic' = 'reader', options: { expectedRevisions?: Record<string, number>; undo?: boolean } = {}) => {
    const uniqueIds = [...new Set(ids)]
    const revisions: Record<string, number> = {}
    const undoTokens: string[] = []
    let completed = 0
    let modifiedAtMs: number | undefined
    let canUndo = options.undo === true
    try {
      for (let offset = 0; offset < uniqueIds.length; offset += 1000) {
        const batch = uniqueIds.slice(offset, offset + 1000)
        const expectedRevisions = options.expectedRevisions && Object.fromEntries(batch.filter(id => Object.hasOwn(options.expectedRevisions!, id)).map(id => [id, options.expectedRevisions![id]]))
        const result = await request<{ ok: boolean; revisions?: Record<string, number>; modifiedAtMs?: number; undoToken?: string }>('/api/entries/state', {
          method: 'POST', body: JSON.stringify({ ids: batch, operation, origin, ...options, expectedRevisions }),
        })
        if (uniqueIds.length === 1) modifiedAtMs = result.modifiedAtMs
        canUndo &&= result.revisions !== undefined
        Object.assign(revisions, result.revisions)
        if (result.undoToken) undoTokens.push(result.undoToken)
        completed += batch.length
      }
    } catch (error) {
      if (undoTokens.length) {
        try { await api.undo(undoTokens) }
        catch { throw new Error('Some articles changed, and Paper could not undo every completed batch. Refresh the list before retrying.') }
      } else if (completed && !canUndo) {
        throw new Error(`${completed} articles were updated before the request failed. Refresh the list before retrying.`)
      }
      throw error
    }
    return { ok: true, revisions, modifiedAtMs, undoToken: undoTokens.length === 1 ? undoTokens[0] : undoTokens.length ? undoTokens : undefined }
  },
  markStreamRead: (stream: StreamRef) =>
    request<{ ok: boolean; count: number; undoToken?: string }>('/api/streams/mark-read', { method: 'POST', body: JSON.stringify(stream) }),
  markRelativeRead: (stream: StreamRef, anchorId: string, direction: 'above' | 'below', unreadOnly: boolean, query: string, order?: 'newest' | 'oldest', dates: { after?: string; before?: string; snapshot?: string; displayedIds?: string[] } = {}) =>
    request<{ ok: boolean; count: number; ids: string[]; undoToken?: string }>('/api/streams/mark-relative-read', {
      method: 'POST',
      body: JSON.stringify({ stream, anchorId, direction, unreadOnly, query, order, ...dates }),
    }),
  undo: async (token: string | string[]): Promise<{ ok: boolean; count: number }> => {
    let count = 0
    let failed = false
    for (const item of (Array.isArray(token) ? [...token].reverse() : [token])) {
      try { count += (await request<{ ok: boolean; count: number }>('/api/undo', { method: 'POST', body: JSON.stringify({ token: item }) })).count }
      catch (error) { if (!Array.isArray(token)) throw error; failed = true }
    }
    if (failed) throw new Error('Paper could not undo every batch. Some articles may have changed elsewhere. Refresh the list.')
    return { ok: true, count }
  },
  saveReadwise: (url: string, title: string) =>
    request<{ ok: boolean; savedAt: string }>('/api/readwise', { method: 'POST', body: JSON.stringify({ url, title }) }),
  createKirbyNote: (title: string, sourceUrl: string, quote: string) =>
    request<{ ok: boolean; result: { id: string; panelUrl: string; url: string } }>('/api/notes', {
      method: 'POST',
      body: JSON.stringify({ title, sourceUrl, quote }),
    }),
  fullText: (url: string, refresh = false, entryId?: string, signal?: AbortSignal) =>
    request<FullArticle>('/api/fulltext', { signal: sourceRequestSignal(signal), method: 'POST', body: JSON.stringify({ url, refresh, entryId }) }),
  xThread: (url: string) =>
    request<{ posts: XThreadPost[] }>('/api/x/thread', { method: 'POST', body: JSON.stringify({ url }) }),
  addFeed: (url: string, title = '', folder = '') => request<{ ok: boolean }>('/api/feeds', { method: 'POST', body: JSON.stringify({ url, title, folder }) }),
  updateFeed: (id: string, title: string, folder: string, currentFolder: string) => request<{ ok: boolean }>('/api/feeds', { method: 'PATCH', body: JSON.stringify({ id, title, folder, currentFolder }) }),
  removeFeed: (id: string) => request<{ ok: boolean }>('/api/feeds', { method: 'DELETE', body: JSON.stringify({ id }) }),
}
