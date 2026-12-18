import path from 'node:path'
import type { AiProvider } from '../shared/connections.js'
import type { BriefingSchedule, SmtpFields, SmtpSecurity } from '../shared/briefing-delivery.js'
import { savedSource, sourceConfig, type ReaderSource } from './reader-source.js'
import { minifluxBaseUrl, sourceBaseUrl } from './miniflux-url.js'

function value(name: string, fallback = ''): string {
  return process.env[name]?.trim() || fallback
}

function required(name: string): string {
  const result = value(name)
  if (!result) throw new Error(`Missing required environment variable ${name}`)
  return result
}

function optionalDate(name: string): Date | null {
  const raw = value(name)
  if (!raw) return null
  const result = new Date(raw)
  if (Number.isNaN(result.getTime())) throw new Error(`Invalid date in environment variable ${name}`)
  return result
}

function minuteList(name: string, fallback: number[]): number[] {
  const minutes = value(name)
    .split(',')
    .filter(part => part.trim())
    .map(part => Number(part.trim()))
    .filter(minute => Number.isInteger(minute) && minute >= 0 && minute <= 59)
  return minutes.length ? [...new Set(minutes)].sort((left, right) => left - right) : fallback
}

function trustedOrigins(name: string): string[] {
  return value(name).split(',').filter(part => part.trim()).map(part => {
    const url = new URL(part.trim())
    if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.pathname !== '/' || url.search || url.hash) {
      throw new Error(`${name} must contain HTTP/HTTPS origins without credentials or paths`)
    }
    return url.origin
  })
}

export function configuredTimeZone(): string {
  const result = value('TZ', 'UTC')
  try { new Intl.DateTimeFormat('en', { timeZone: result }) }
  catch { throw new Error('TZ must be a supported IANA time zone') }
  return result
}

function boundedInteger(name: string, fallback: number, min: number, max: number): number {
  const result = Number(value(name, String(fallback)))
  if (!Number.isInteger(result) || result < min || result > max) throw new Error(`${name} must be an integer from ${min} to ${max}`)
  return result
}

export type SmtpConfig = SmtpFields & { password: string }

function smtpConfig(): SmtpConfig {
  const secure = value('PAPER_SMTP_SECURE')
  if (secure && secure !== 'true' && secure !== 'false') throw new Error('PAPER_SMTP_SECURE must be true or false')
  const security = value('PAPER_SMTP_SECURITY', secure === 'true' ? 'tls' : 'starttls') as SmtpSecurity
  if (!['tls', 'starttls', 'none'].includes(security)) throw new Error('PAPER_SMTP_SECURITY must be tls, starttls or none')
  return {
    host: value('PAPER_SMTP_HOST'),
    port: boundedInteger('PAPER_SMTP_PORT', security === 'tls' ? 465 : security === 'starttls' ? 587 : 25, 1, 65535),
    security,
    user: value('PAPER_SMTP_USER'),
    password: process.env.PAPER_SMTP_PASSWORD ?? '',
    from: value('PAPER_BRIEFING_FROM'),
    to: value('PAPER_BRIEFING_TO'),
  }
}

export type Config = ReturnType<typeof loadConfig>

export function stateDirectory() { return value('STATE_DIR', path.resolve('data')) }

export function readerSourceConfiguration() {
  const backend = value('PAPER_BACKEND', 'freshrss')
  if (backend !== 'freshrss' && backend !== 'standalone' && backend !== 'miniflux') throw new Error('PAPER_BACKEND must be freshrss, standalone or miniflux')
  let source: ReaderSource
  if (backend === 'standalone') source = { backend }
  else if (backend === 'miniflux') {
    const baseUrl = value('MINIFLUX_BASE_URL')
    source = { backend, baseUrl: baseUrl && minifluxBaseUrl(baseUrl), apiKey: value('MINIFLUX_API_KEY') }
  } else {
    const baseUrl = value('FRESHRSS_BASE_URL').replace(/\/$/, '')
    if (baseUrl) sourceBaseUrl(baseUrl, 'FRESHRSS_BASE_URL')
    source = { backend, baseUrl, username: value('FRESHRSS_USERNAME'), apiPassword: value('FRESHRSS_API_PASSWORD') }
  }
  if (Object.values(source).every(Boolean)) return { ...sourceConfig(source), sourcePending: false, sourceFromBrowser: false }
  const saved = savedSource(stateDirectory())
  return { ...sourceConfig(saved ?? source), sourcePending: !saved, sourceFromBrowser: Boolean(saved) }
}

let warnedOpenCode = false

export function loadConfig(secrets?: { internalSecret: string; signingSecret: string }) {
  if (!warnedOpenCode && Object.keys(process.env).some(key => key.startsWith('OPENCODE_'))) {
    console.warn('OpenCode support was removed. Its environment variables are ignored. Enable Codex in Settings to use AI.')
    warnedOpenCode = true
  }
  const selection = readerSourceConfiguration()
  const { backend } = selection
  if (backend === 'standalone' && value('PAPER_LOCAL_READS', 'true') !== 'true') throw new Error('Standalone mode requires PAPER_LOCAL_READS=true')
  const provider = value('PAPER_AI_PROVIDER', value('CODEX_ENABLED') === 'true' ? 'codex' : 'none') as AiProvider
  if (!['none', 'codex', 'openai'].includes(provider)) throw new Error('PAPER_AI_PROVIDER must be none, codex or openai')
  const stateDir = stateDirectory()
  const briefingSchedule: BriefingSchedule = {
    enabled: value('PAPER_BRIEFING_DELIVERY') === 'true',
    morning: value('PAPER_BRIEFING_SCHEDULE_MORNING', '07:30'),
    evening: value('PAPER_BRIEFING_SCHEDULE_EVENING', '18:30'),
  }
  return {
    ...selection,
    port: Number(value('PORT', '8080')),
    host: value('HOST', '127.0.0.1'),
    readerFallbackEnabled: value('PAPER_READER_FALLBACK_ENABLED', 'false') === 'true',
    timeZone: configuredTimeZone(),
    trustedSaveOrigins: trustedOrigins('PAPER_TRUSTED_SAVE_ORIGINS'),
    trustedFeedOrigins: trustedOrigins('PAPER_TRUSTED_FEED_ORIGINS'),
    openai: {
      baseUrl: value('PAPER_OPENAI_BASE_URL', 'https://api.openai.com/v1'),
      token: value('PAPER_OPENAI_API_KEY'),
      trustedOrigins: trustedOrigins('PAPER_TRUSTED_AI_ORIGINS'),
      discussionModel: value('PAPER_OPENAI_DISCUSSION_MODEL', 'gpt-6-luna'),
      headlinesModel: value('PAPER_OPENAI_HEADLINES_MODEL', 'gpt-6-luna'),
      groupingModel: value('PAPER_OPENAI_GROUPING_MODEL', 'gpt-6-luna'),
      shortlistModel: value('PAPER_OPENAI_SHORTLIST_MODEL', 'gpt-6-luna'),
      editorModel: value('PAPER_OPENAI_EDITOR_MODEL', 'gpt-6-luna'),
    },
    publicUrl: value('PUBLIC_URL', 'http://localhost:8080').replace(/\/$/, ''),
    stateDir,
    databasePath: path.join(stateDir, 'paper.sqlite'),
    rssHub: {
      baseUrl: value('RSSHUB_BASE_URL').replace(/\/$/, ''),
    },
    readwise: {
      token: value('READWISE_TOKEN'),
      location: value('READWISE_LOCATION', 'later'),
    },
    kirby: {
      publishUrl: value('KIRBY_PUBLISH_URL'),
      token: value('KIRBY_PUBLISH_TOKEN'),
    },
    internalSecret: value('PAPER_INTERNAL_SECRET', secrets?.internalSecret) || required('PAPER_INTERNAL_SECRET'),
    ai: { provider, enabled: provider !== 'none', discussionEnabled: true, briefingsEnabled: true, fallbackToOpenAi: value('PAPER_AI_FALLBACK_OPENAI', 'false') === 'true' },
    collections: {
      enabled: value('PAPER_COLLECTIONS_ENABLED', 'true') === 'true',
      model: value('PAPER_COLLECTION_MODEL', value('CODEX_SHORTLIST_MODEL', 'gpt-6-luna')),
    },
    headlines: {
      enabled: value('PAPER_CLEAR_HEADLINES', 'true') === 'true',
      writerModel: value('PAPER_HEADLINE_WRITER_MODEL', 'gpt-6.1-terra'),
      reviewerModel: value('PAPER_HEADLINE_REVIEWER_MODEL', 'gpt-6.2-sol'),
    },
    signingSecret: value('PAPER_SIGNING_SECRET', secrets?.signingSecret) || required('PAPER_SIGNING_SECRET'),
    briefing: {
      includeReadUntil: optionalDate('PAPER_BRIEFING_INCLUDE_READ_UNTIL'),
      unreadOnly: value('PAPER_BRIEFING_UNREAD_ONLY', 'false') === 'true',
    },
    smtp: smtpConfig(),
    briefingSchedule,
    briefingGraceMs: boundedInteger('PAPER_BRIEFING_GRACE_MINUTES', 180, 1, 1440) * 60_000,
    sync: {
      enabled: value('PAPER_SYNC_ENABLED', 'true') === 'true',
      localReads: value('PAPER_LOCAL_READS', 'true') === 'true',
      minutes: minuteList('PAPER_SYNC_MINUTES', [28, 58]),
    },
    codex: {
      enabled: value('CODEX_ENABLED', 'false') === 'true',
      bin: value('CODEX_BIN', '/usr/local/bin/codex'),
      discussionModel: value('PAPER_DISCUSSION_MODEL', 'gpt-6.2-sol'),
      configDir: value('CODEX_BRIEFING_CONFIG_DIR', path.resolve('recap')),
      shortlistModel: value('CODEX_SHORTLIST_MODEL', 'gpt-6-luna'),
      editorModel: value('CODEX_EDITOR_MODEL', 'gpt-6.2-sol'),
    },

  }
}
