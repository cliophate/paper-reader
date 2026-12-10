import { ownerSignedOut } from './offlineAccess'

export interface PlaybackPosition {
  position: number
  updatedAt: number
}

interface PendingPlayback extends PlaybackPosition {
  id: string
  url: string
}

export function trackPlaybackPosition(player: HTMLMediaElement, position: number, save: (value: PlaybackPosition) => Promise<void>) {
  let ready = false
  let saved = position
  let lastWrite = 0
  const flush = () => {
    if (!ready) return
    const seconds = player.ended ? 0 : player.currentTime
    if (!Number.isFinite(seconds) || saved === seconds) return
    saved = seconds
    lastWrite = Math.max(Date.now(), lastWrite + 1)
    void save({ position: seconds, updatedAt: lastWrite }).catch(() => {})
  }
  const loaded = () => { ready = true }
  const emptied = () => { ready = false }
  const settled = () => { if (!player.seeking) flush() }
  const update = () => { if (Date.now() - lastWrite >= 10_000) settled() }
  const hide = () => { if (document.hidden) flush() }
  const saveEvents = ['pause', 'ended', 'seeked']
  player.addEventListener('loadedmetadata', loaded)
  player.addEventListener('emptied', emptied)
  player.addEventListener('timeupdate', update)
  for (const event of saveEvents) player.addEventListener(event, settled)
  window.addEventListener('pagehide', flush)
  document.addEventListener('visibilitychange', hide)
  return () => {
    flush()
    player.removeEventListener('loadedmetadata', loaded)
    player.removeEventListener('emptied', emptied)
    player.removeEventListener('timeupdate', update)
    for (const event of saveEvents) player.removeEventListener(event, settled)
    window.removeEventListener('pagehide', flush)
    document.removeEventListener('visibilitychange', hide)
  }
}

export const skipBack = 15
export const skipForward = 30

export function seekPlayback(player: HTMLMediaElement, seconds: number) {
  if (!Number.isFinite(seconds) || !Number.isFinite(player.duration) || player.duration <= 0) return
  player.currentTime = Math.min(player.duration, Math.max(0, seconds))
}

export function bindMediaSession(player: HTMLAudioElement, metadata: MediaMetadataInit, play: () => void) {
  const session = navigator.mediaSession
  if (!session) return
  if (typeof MediaMetadata === 'function') {
    try { session.metadata = new MediaMetadata(metadata) }
    catch { session.metadata = new MediaMetadata({ title: metadata.title, artist: metadata.artist }) }
  }
  const handlers: [MediaSessionAction, MediaSessionActionHandler][] = [
    ['play', play],
    ['pause', () => player.pause()],
    ['seekbackward', ({ seekOffset }) => seekPlayback(player, player.currentTime - (seekOffset ?? skipBack))],
    ['seekforward', ({ seekOffset }) => seekPlayback(player, player.currentTime + (seekOffset ?? skipForward))],
    ['seekto', ({ seekTime }) => { if (seekTime !== undefined) seekPlayback(player, seekTime) }],
  ]
  for (const [action, handler] of handlers) {
    try { session.setActionHandler(action, handler) } catch { /* The browser may omit individual actions. */ }
  }
  const update = () => {
    const { currentTime, duration, paused, ended, error, playbackRate } = player
    session.playbackState = paused || ended || error ? 'paused' : 'playing'
    if (Number.isFinite(duration) && duration > 0 && Number.isFinite(currentTime)) {
      session.setPositionState?.({ duration, position: Math.min(duration, Math.max(0, currentTime)), playbackRate })
    } else session.setPositionState?.()
  }
  const events = ['loadedmetadata', 'durationchange', 'timeupdate', 'seeking', 'seeked', 'ratechange', 'play', 'pause', 'ended', 'error']
  for (const event of events) player.addEventListener(event, update)
  update()
  return () => {
    for (const event of events) player.removeEventListener(event, update)
    for (const [action] of handlers) {
      try { session.setActionHandler(action, null) } catch { /* The browser may omit individual actions. */ }
    }
    session.metadata = null
    session.playbackState = 'none'
    session.setPositionState?.()
  }
}

const prefix = 'paper-pending-playback:'
const articleKey = (id: string) => prefix + JSON.stringify(id) + ':'
const enclosureKey = (id: string, url: string) => articleKey(id) + JSON.stringify(url) + ':'
// A tab can acknowledge this timestamp without deleting a concurrent save in another tab.
const keyFor = (item: PendingPlayback) => enclosureKey(item.id, item.url) + item.updatedAt

export class PlaybackQueue {
  private fallback = new Map<string, PendingPlayback>()
  private writes = new Map<string, Promise<void>>()
  private listeners = new Set<(update: PendingPlayback) => void>()
  private locked = false

  constructor(private send: (pending: PendingPlayback) => Promise<PlaybackPosition>) {}

  subscribe(listener: (update: PendingPlayback) => void) {
    this.listeners.add(listener)
    return () => { this.listeners.delete(listener) }
  }

  private keys(scope = prefix) {
    const keys = new Set(this.fallback.keys())
    try {
      for (const key of Object.keys(localStorage)) keys.add(key)
    } catch { /* Storage can be disabled. */ }
    return [...keys].filter(key => key.startsWith(scope))
  }

  private read(key: string): PendingPlayback | undefined {
    const fallback = this.fallback.get(key)
    if (fallback) return fallback
    try {
      const item = JSON.parse(localStorage.getItem(key) || 'null')
      if (item && typeof item.id === 'string' && typeof item.url === 'string'
        && Number.isFinite(item.position) && item.position >= 0 && Number.isSafeInteger(item.updatedAt)
        && item.updatedAt >= 0 && key === keyFor(item)) return item
    } catch { /* Ignore unavailable storage and malformed records. */ }
  }

  private remove(key: string) {
    this.fallback.delete(key)
    try { localStorage.removeItem(key) } catch { /* Storage can be disabled. */ }
  }

  setLocked(locked: boolean) { this.locked = locked }

  clear() { for (const key of this.keys()) this.remove(key) }

  pending(id: string, url: string) {
    let latest: PendingPlayback | undefined
    for (const key of this.keys(enclosureKey(id, url))) {
      const item = this.read(key)
      if (item && (!latest || item.updatedAt > latest.updatedAt)) latest = item
    }
    return latest
  }

  async save(item: PendingPlayback) {
    if (this.locked || ownerSignedOut()) return
    const key = keyFor(item)
    try { localStorage.setItem(key, JSON.stringify(item)) }
    catch { this.fallback.set(key, item) }
    for (const other of this.keys(enclosureKey(item.id, item.url))) {
      const pending = this.read(other)
      if (pending && pending.updatedAt < item.updatedAt) this.remove(other)
      if (pending && pending.updatedAt > item.updatedAt) this.remove(key)
    }
    await this.flush(key)
  }

  retry(id?: string) {
    return Promise.all(this.keys(id ? articleKey(id) : prefix).map(key => this.flush(key)))
  }

  async waitForArticle(id: string) {
    await Promise.allSettled([...this.writes].filter(([key]) => key.startsWith(articleKey(id))).map(([, write]) => write))
  }

  private flush(key: string) {
    const running = this.writes.get(key)
    if (running) return running
    if (this.locked || ownerSignedOut() || !navigator.onLine) return
    const item = this.read(key)
    if (!item) return
    const write = this.send(item).then(stored => {
      if (this.locked || ownerSignedOut()) return
      if (stored.updatedAt >= item.updatedAt) this.remove(key)
      for (const listener of this.listeners) listener({ ...item, ...stored })
    }).finally(() => this.writes.delete(key))
    this.writes.set(key, write)
    return write
  }
}
