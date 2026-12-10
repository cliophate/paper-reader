import type { ArticleLabel, LabelSummary } from '../shared/article-labels.js'
import type { SavedView } from '../shared/saved-views.js'
import type { Enclosure } from '../shared/enclosures'
export type { BriefingDetail, BriefingSummary } from '../shared/briefings'

export type StreamKind = 'all' | 'starred' | 'category' | 'feed' | 'view' | 'label'

export interface StreamRef {
  viewQuery?: string
  linkNumber?: number
  kind: StreamKind
  id: string
  title: string
}

export interface Feed {
  urlRef?: string
  linkNumber?: number
  id: string
  title: string
  url: string
  siteUrl: string
  iconUrl: string
  categories: string[]
  unread: number
  lastPublishedAt: string | null
  lastCheckedAt: string | null
  parsingErrorCount?: number
  parsingErrorMessage?: string
  lastErrorAt: string | null
  broken: boolean
}

export interface Folder {
  linkNumber?: number
  id: string
  title: string
  unread: number
  feeds: Feed[]
}

export interface NavigationPayload {
  savedViews?: SavedView[]
  labels?: LabelSummary[]
  unread: number
  starred: number
  folders: Folder[]
  uncategorized: Feed[]
}

export interface Entry {
  labels?: ArticleLabel[]
  linkNumber?: number
  modifiedAtMs?: number
  stateRevision?: number
  searchSnapshot?: string
  searchExcerpt?: string
  enclosures?: Enclosure[]
  enclosuresUnchecked?: boolean
  readingPosition?: number
  lastReadAt?: string
  readwiseSavedAt?: string
  displayTitle?: string
  id: string
  feedId: string
  feedTitle: string
  feedUrl: string
  title: string
  author: string
  url: string
  contentHtml: string
  excerpt: string
  publishedAt: string
  timestamp: number
  crawledAt?: number
  read: boolean
  starred: boolean
  readingMinutes: number
  thumbnailUrl: string
  kind: 'article' | 'x' | 'instagram' | 'threads' | 'bluesky' | 'mastodon' | 'youtube'
  offline?: { folders: Pick<Folder, 'id' | 'title' | 'linkNumber'>[]; feedNumber?: number; images: number; cached: number; unverified?: number; skippedForStorage?: number; verified?: string[] }
  fullText?: boolean
}

export interface EntryPage {
  previousContinuation?: string
  order?: 'newest' | 'oldest'
  items: Entry[]
  continuation: string
}

export interface TopicSource {
  id: string
  feedId: string
  read: boolean
  publication: string
  domain: string
  title: string
  url: string
  author: string
  publishedAt: string
  timestamp: number
  thumbnailUrl: string
}

export interface Topic {
  id: string
  kind: 'event' | 'coverage'
  headline: string
  summary: string
  publicationCount: number
  articleCount: number
  firstPublishedAt: string
  lastPublishedAt: string
  imageUrl: string
  sources: TopicSource[]
}

export interface TopicsPayload {
  generatedAt: string
  windowHours: number
  minimumPublications: number
  topics: Topic[]
}

export interface ActivityRecord {
  id: number
  occurredAt: string
  kind: 'sync' | 'state' | 'feed' | 'report' | 'filter' | 'pulse' | 'retention'
  origin: string
  summary: string
  count: number
  details: Record<string, unknown>
}

export type { ArticleRule as MuteFilter } from '../shared/article-rules'

export interface ArticleReport {
  id: string
  entryId: string
  entryTitle: string
  feedTitle: string
  issue: 'content' | 'media' | 'metadata' | 'social' | 'other'
  note: string
  snapshot: Record<string, unknown>
  status: 'open' | 'resolved'
  createdAt: string
  resolvedAt: string | null
}

export interface CoverageFeedback {
  id: string
  action: 'not_same' | 'not_useful' | 'merge'
  clusterId: string
  entryId: string
  targetClusterId: string
  createdAt: string
}

export interface FullArticle {
  overrideWarning?: string
  url: string
  title: string
  byline: string
  excerpt: string
  contentHtml: string
  readingMinutes: number
  fetchedAt: string
  cached: boolean
}

export interface XThreadPost {
  id: string
  url: string
  author: string
  contentHtml: string
  publishedAt: string
}
