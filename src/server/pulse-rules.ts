const DAY = 86_400_000
export const ACTIVE_WINDOW = 3 * DAY
export const ACTIVE_MIN_ARTICLES = 2
export const ACTIVE_MIN_PUBLICATIONS = 2
export const ARCHIVE_AFTER = 7 * DAY
export const ACTIVE_VISIBLE = 25
export const NEW_MIN_ARTICLES = 3
export const NEW_MIN_PUBLICATIONS = 2
export const NEW_MAX_SPAN = 7 * DAY

export function sourceDomain(value: string): string {
  try { return new URL(value).hostname.toLowerCase().replace(/^(?:www|m|amp)\./, '') } catch { return '' }
}

export function publicationDomain(url: string, feedUrl: string) {
  return sourceDomain(url) || sourceDomain(feedUrl)
}

// Undated feed items get their crawl time as a timestamp, so they say nothing about when a story ran.
export function publishedTime(item: { publishedAt: string; timestamp: number }) {
  return item.publishedAt ? item.timestamp : undefined
}

export function qualifiesForNewCollection(members: { url: string; feedUrl: string; timestamp: number; publishedAt: string }[]) {
  if (members.length < NEW_MIN_ARTICLES) return false
  const domains = new Set(members.map(member => publicationDomain(member.url, member.feedUrl)).filter(Boolean))
  const dated = members.map(publishedTime).filter((time): time is number => time !== undefined)
  return domains.size >= NEW_MIN_PUBLICATIONS && (dated.length < 2 || Math.max(...dated) - Math.min(...dated) <= NEW_MAX_SPAN)
}

export const CLOSE_MAX_ARTICLES = 40
export const CLOSE_MIN_AGE = 14 * DAY
export const CLOSE_QUIET_AFTER = 3 * DAY

// A collection ends when it grows past the cap, or when an old one goes quiet.
// The reader keeps a story open by following it.
export function shouldClosePulseCollection(
  collection: { articleCount: number; createdAt: string; latestPublishedAt: string },
  now: number,
  followed: boolean,
): boolean {
  if (followed) return false
  if (collection.articleCount >= CLOSE_MAX_ARTICLES) return true
  const created = Date.parse(collection.createdAt)
  const latest = Date.parse(collection.latestPublishedAt)
  return Number.isFinite(created) && Number.isFinite(latest) && now - created >= CLOSE_MIN_AGE && latest < now - CLOSE_QUIET_AFTER
}

// Keeps dotted versions such as 27.3 or 18.2.1 whole. Splitting them on "." makes
// iOS 27.3 look the same as iOS 27.2 and iOS 27.
const WORD_OR_VERSION = /\p{N}+(?:\.\p{N}+)+|[\p{L}\p{N}]+/gu

export function tokenizeWithVersions(text: string): string[] {
  return text.match(WORD_OR_VERSION) || []
}

export function isVersionToken(token: string): boolean {
  return /^\p{N}+(?:\.\p{N}+)+$/u.test(token)
}

const SOFTWARE = String.raw`(?:ios|ipados|macos|watchos|tvos|visionos|os\s?x|os|android|wear\s?os|chromeos|hyperos|harmonyos|oxygenos|coloros|one\s?ui|windows|linux|ubuntu|debian|fedora|chrome|firefox|safari|edge|python|node(?:\.js)?|xcode|swift|kotlin|java|rust|php|ruby|kernel|firmware|version|ver\.?|build|release)`
const RELEASE_WORD = String.raw`(?:beta|rc|release candidate|developer beta|public beta|dev preview|developer preview|update|patch|hotfix|release|build|point release)`
// A bare dotted number is a price, time or measurement. It counts as a version
// only after a software name, a "v" prefix or before a release word.
const VERSION = new RegExp(
  String.raw`(?:(?<![\p{L}\p{N}])${SOFTWARE}\s*|(?<![\p{L}\p{N}.])v\s?)(\d{1,3}(?:\.\d{1,3}){1,3})(?![\d%])(?!\.\d)` +
  String.raw`|(?<![\p{L}\p{N}.$€£¥])(\d{1,3}(?:\.\d{1,3}){1,3})(?=\s+${RELEASE_WORD}\b)(?![\d%])`,
  'giu')
const MAJOR = new RegExp(String.raw`(?<![\p{L}\p{N}])${SOFTWARE}\s*(\d{1,3})(?![\d.]*\d|\.\d|%)`, 'giu')
const UNIT = /^\s*(?:%|mm|cm|km|kg|mg|gb|tb|mb|hz|ghz|mhz|mah|fps|inch|inches|in\b|"|am\b|pm\b|x\b|×)/i

// 27.3.0 is 27.3 and 27.0 is plain 27. Only a canonical dotted form is a point release.
function canonicalVersion(version: string): string {
  const parts = version.split('.').map(Number)
  while (parts.length > 1 && parts.at(-1) === 0) parts.pop()
  return parts.join('.')
}

export function dottedVersions(text: string): Set<string> {
  const found = new Set<string>()
  for (const match of text.matchAll(VERSION)) {
    const raw = match[1] || match[2]
    if (!raw || UNIT.test(text.slice(match.index + match[0].length))) continue
    const version = canonicalVersion(raw)
    if (version.includes('.')) found.add(version)
  }
  return found
}

function majorVersions(text: string): Set<string> {
  const found = new Set<string>()
  for (const match of text.matchAll(MAJOR)) found.add(String(Number(match[1])))
  for (const match of text.matchAll(VERSION)) {
    const raw = match[1] || match[2]
    if (!raw || UNIT.test(text.slice(match.index + match[0].length))) continue
    const version = canonicalVersion(raw)
    if (!version.includes('.')) found.add(version)
  }
  return found
}

// True when the article names a point release or beta train that the collection
// does not: a different dotted version with the same major, or only the parent major.
export function hasConflictingVersion(articleTitle: string, collectionTitle: string, collectionScope: string): boolean {
  const article = dottedVersions(articleTitle)
  if (!article.size) return false
  const collectionText = `${collectionTitle}\n${collectionScope}`
  const named = dottedVersions(collectionText)
  const parents = majorVersions(collectionText)
  const major = (version: string) => version.split('.')[0]
  for (const version of article) {
    if (named.has(version)) continue
    if ([...named].some(other => major(other) === major(version))) return true
    if (parents.has(major(version))) return true
  }
  return false
}
