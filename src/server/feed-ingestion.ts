import type { PaperDatabase } from './db.js'
import { parseFeed, feedUrl, type ParsedFeed } from './feed-parser.js'
import { detectKind } from './entry-kind.js'
import { decodeHtmlText, firstImage, plainText } from './text.js'
import { normalizeFeedContent, normalizeFeedThumbnail } from './feed-content.js'
import { displayFeedTitle } from './feed-url-display.js'

export interface FeedEndpoint {
  backendId: string
  subscriptionId: string
  // Persist a new opaque generation whenever the configured endpoint changes,
  // even when repairing a subscription back to a previously used URL.
  endpointGeneration: string
}
export interface SuccessfulFeedFetch {
  fetchedAt: string
  requestUrl: string
  responseUrl: string
}
export interface VerifiedFeedAliasChange {
  externalId: string
  previousExternalIds: string[]
  // Trusted caller evidence, such as an operator-confirmed publisher ID change.
  // Never construct this from a shared URL or from untrusted feed extensions.
  evidence: string
}
function checkpointKey(endpoint: FeedEndpoint): string {
  if (!endpoint.subscriptionId || !endpoint.endpointGeneration) throw new Error('Feed ingestion requires a subscription and endpoint generation')
  return `feed-ingestion:v1:${JSON.stringify([endpoint.subscriptionId, endpoint.endpointGeneration])}`
}
export function successfulFeedFetch(db: PaperDatabase, endpoint: FeedEndpoint): SuccessfulFeedFetch | null {
  const saved = db.identities.checkpoint(endpoint.backendId, checkpointKey(endpoint))
  return saved ? JSON.parse(saved) as SuccessfulFeedFetch : null
}

// The caller supplies an already fetched, decoded response from the current
// endpoint generation. Fetch policy, scheduling and stale-response fencing are
// owned by the HTTP collector, not by XML parsing or identity matching.
export function ingestFeed(db: PaperDatabase, input: FeedEndpoint & ({ xml: string } | { parsed: ParsedFeed }) & {
  requestUrl: string
  responseUrl: string
  fetchedAt: string
  verifiedAliasChanges?: readonly VerifiedFeedAliasChange[]
}) {
  const key = checkpointKey(input)
  const requestUrl = feedUrl(input.requestUrl)
  const responseUrl = feedUrl(input.responseUrl)
  const fetchedTime = Date.parse(input.fetchedAt)
  if (!requestUrl || !responseUrl || !Number.isFinite(fetchedTime)) throw new Error('Invalid feed fetch metadata')
  const parsed = 'parsed' in input ? input.parsed : parseFeed(input.xml, responseUrl)
  // Conflicts belong to the subscription and survive endpoint repairs.
  const conflictsKey = `feed-conflicting-ids:v1:${JSON.stringify(input.subscriptionId)}`
  const savedConflicts = db.identities.checkpoint(input.backendId, conflictsKey)
  const conflicts = new Set<string>(savedConflicts ? JSON.parse(savedConflicts) as string[] : [])
  const previousConflictCount = conflicts.size
  for (const id of parsed.conflictingExternalIds) conflicts.add(id)
  for (const entry of parsed.entries) {
    if (entry.externalId && conflicts.has(entry.externalId)) delete entry.externalId
  }
  const changes = new Map<string, string[]>()
  for (const change of input.verifiedAliasChanges || []) {
    const id = change.externalId.trim()
    const previous = [...new Set(change.previousExternalIds.map(value => value.trim()).filter(Boolean))]
    if (!id || !previous.length || !change.evidence.trim() || changes.has(id) || !parsed.entries.some(entry => entry.externalId === id)) {
      throw new Error('Invalid verified feed alias change')
    }
    changes.set(id, previous)
  }
  const feedTitle = displayFeedTitle(decodeHtmlText(parsed.title))
  const items = parsed.entries.map(item => {
    const title = item.title || 'Untitled'
    const contentHtml = normalizeFeedContent({ contentHtml: item.contentHtml, feedTitle, title: decodeHtmlText(title), url: item.url })
    const normalizedContentText = plainText(contentHtml)
    const excerpt = normalizedContentText.length <= 220 ? normalizedContentText : `${normalizedContentText.slice(0, 220).replace(/\s+\S*$/, '')}...`
    return {
      identity: {
        externalId: item.externalId, previousExternalIds: item.externalId ? changes.get(item.externalId) : undefined,
        url: item.url, publishedAt: item.publishedAt, title: item.title, author: item.author,
      },
      entry: {
        feedTitle: parsed.title, feedUrl: parsed.siteUrl, title, author: item.author,
        url: item.url, contentHtml, normalizedContentText, excerpt,
        publishedAt: item.publishedAt, timestamp: item.publishedAt ? Date.parse(item.publishedAt) : fetchedTime,
        crawledAt: fetchedTime, readingMinutes: Math.max(1, Math.ceil(normalizedContentText.split(' ').length / 230)),
        enclosures: item.enclosures,
        thumbnailUrl: normalizeFeedThumbnail({ url: item.url, thumbnailUrl: firstImage(item.contentHtml) || item.thumbnailUrl,
          contentHtml, originalContentHtml: item.contentHtml }),
        kind: detectKind(parsed.title, item.url, parsed.siteUrl),
      },
    }
  })
  // Counts are returned from persisted identity outcomes. The checkpoint records
  // successful batch delivery, including explicitly recorded ambiguities.
  const checkpoint = { fetchedAt: new Date(fetchedTime).toISOString(), requestUrl, responseUrl }
  const results = db.importSourceEntries(input.backendId, input.subscriptionId, items, {
    checkpoint: [
      { key, value: JSON.stringify(checkpoint) },
      ...(conflicts.size > previousConflictCount ? [{ key: conflictsKey, value: JSON.stringify([...conflicts]) }] : []),
    ], feedTitle: parsed.title, successfulFetchAt: fetchedTime,
  })
  return { feed: parsed, results, resolved: results.filter(result => result.status === 'resolved').length, ambiguous: results.filter(result => result.status === 'ambiguous').length }
}
