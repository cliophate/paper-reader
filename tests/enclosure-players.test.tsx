// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { expect, it, vi } from 'vitest'
import { playback } from '../src/client/api'
import { PlaybackQueue } from '../src/client/playback'
import { PaperDatabase } from '../src/server/db'
import { AudioPlayback, EnclosurePlayers } from '../src/client/components/EnclosurePlayers'
import type { Entry } from '../src/client/types'

const file = { url: 'https://media.example.test/episode.mp3', type: 'audio/mpeg', position: 12.5 }
const entry = { id: 'episode', title: 'Episode', feedTitle: 'Podcast', thumbnailUrl: 'https://media.example.test/cover.jpg', enclosures: [file] } as Entry

function audioFixture() {
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
  const container = document.createElement('div')
  const root = createRoot(container)
  const onPosition = vi.spyOn(playback, 'save').mockResolvedValue(undefined)
  const pending = vi.spyOn(playback, 'pending').mockReturnValue(undefined)
  const playing = new WeakSet<HTMLMediaElement>()
  vi.spyOn(HTMLMediaElement.prototype, 'paused', 'get').mockImplementation(function (this: HTMLMediaElement) { return !playing.has(this) })
  const play = vi.spyOn(HTMLMediaElement.prototype, 'play').mockImplementation(async function (this: HTMLMediaElement) {
    playing.add(this)
    this.dispatchEvent(new Event('play'))
  })
  vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(function (this: HTMLMediaElement) {
    playing.delete(this)
    this.dispatchEvent(new Event('pause'))
  })
  vi.spyOn(HTMLMediaElement.prototype, 'load').mockImplementation(() => {})
  const open = vi.fn()
  const render = (article: Entry | null = entry, online = true) => act(() => root.render(
    <AudioPlayback online={online} onOpenArticle={open}>
      {article && <EnclosurePlayers entry={article} files={article.enclosures!} posters={new Map()} />}
    </AudioPlayback>,
  ))
  const button = (label: string) => container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`)!
  const click = (label: string) => act(() => button(label).click())
  const dispose = async () => {
    await act(() => root.unmount())
    localStorage.removeItem('paper-audio-speed')
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  }
  return { container, onPosition, pending, play, open, render, click, button, dispose }
}

it('sets the newest resume position before play, saves seeks and pauses, and resets at the end', async () => {
  const { container, onPosition, pending, play, render, click, dispose } = audioFixture()
  pending.mockReturnValue({ id: entry.id, url: file.url, position: 15, updatedAt: 123 })
  try {
    await render()
    const audio = container.querySelector('audio')!
    expect(audio.hasAttribute('src')).toBe(false)
    audio.dispatchEvent(new Event('pause'))
    expect(onPosition).not.toHaveBeenCalled()
    await click('Play audio for Episode')
    expect(play).toHaveBeenCalledTimes(1)
    expect(audio.currentTime).toBe(15)
    Object.defineProperty(audio, 'duration', { value: 120 })
    await act(() => audio.dispatchEvent(new Event('loadedmetadata')))
    expect(audio.currentTime).toBe(15)
    audio.currentTime = 9
    await act(() => audio.dispatchEvent(new Event('seeked')))
    expect(onPosition).toHaveBeenLastCalledWith({ id: entry.id, url: file.url, position: 9, updatedAt: expect.any(Number) })
    audio.currentTime = 19
    await act(() => audio.dispatchEvent(new Event('pause')))
    expect(onPosition).toHaveBeenLastCalledWith({ id: entry.id, url: file.url, position: 19, updatedAt: expect.any(Number) })
    Object.defineProperty(audio, 'ended', { value: true })
    await act(() => audio.dispatchEvent(new Event('ended')))
    expect(onPosition).toHaveBeenLastCalledWith({ id: entry.id, url: file.url, position: 0, updatedAt: expect.any(Number) })
  } finally { await dispose() }
})

it('keeps one audio element across article changes and saves the outgoing track before switching or closing', async () => {
  const { container, onPosition, open, render, click, dispose } = audioFixture()
  const other = { ...entry, id: 'other', title: 'Other episode', enclosures: [{ ...file, url: 'https://media.example.test/other.mp3' }] }
  try {
    await render()
    const audio = container.querySelector('audio')!
    await click('Play audio for Episode')
    await act(() => audio.dispatchEvent(new Event('loadedmetadata')))
    await render(null)
    await render(other)
    expect([...container.querySelectorAll('audio')]).toEqual([audio])
    expect(audio.paused).toBe(false)
    expect(audio.src).toBe(file.url)
    await click('Open article Episode')
    expect(open).toHaveBeenCalledExactlyOnceWith(entry)
    audio.currentTime = 50
    await click('Play audio for Other episode')
    expect(onPosition).toHaveBeenLastCalledWith({ id: entry.id, url: file.url, position: 50, updatedAt: expect.any(Number) })
    expect(audio.src).toBe(other.enclosures[0].url)
    await act(() => audio.dispatchEvent(new Event('loadedmetadata')))
    audio.currentTime = 20
    await click('Close mini-player')
    expect(onPosition).toHaveBeenLastCalledWith({ id: other.id, url: other.enclosures[0].url, position: 20, updatedAt: expect.any(Number) })
    expect(audio.paused).toBe(true)
    expect(audio.hasAttribute('src')).toBe(false)
    expect(container.querySelector('.audio-mini-player')).toBeNull()
  } finally { await dispose() }
})

it('shares speed, playback and seek controls with the media session', async () => {
  const { container, render, click, dispose } = audioFixture()
  const handlers = new Map<string, MediaSessionActionHandler>()
  const session = {
    metadata: null, playbackState: 'none', setPositionState: vi.fn(),
    setActionHandler(action: string, handler: MediaSessionActionHandler | null) {
      if (handler) handlers.set(action, handler)
      else handlers.delete(action)
    },
  }
  Object.defineProperty(navigator, 'mediaSession', { configurable: true, value: session })
  vi.stubGlobal('MediaMetadata', class { constructor(value: MediaMetadataInit) { Object.assign(this, value) } })
  localStorage.setItem('paper-audio-speed', '1.25')
  try {
    await render()
    await click('Play audio for Episode')
    const audio = container.querySelector('audio')!
    expect(session.metadata).toMatchObject({ title: entry.title, artist: entry.feedTitle, artwork: [{ src: entry.thumbnailUrl }] })
    expect(session.playbackState).toBe('playing')
    Object.defineProperty(audio, 'duration', { value: 120 })
    await act(() => audio.dispatchEvent(new Event('loadedmetadata')))
    expect(audio.playbackRate).toBe(1.25)
    await click('Playback speed 1.25x. Change speed')
    expect(audio.playbackRate).toBe(1.5)
    expect(localStorage.getItem('paper-audio-speed')).toBe('1.5')
    await click('Skip forward 30 seconds')
    expect(audio.currentTime).toBe(42.5)
    await click('Skip back 15 seconds')
    expect(audio.currentTime).toBe(27.5)
    await act(() => handlers.get('pause')!({ action: 'pause' }))
    expect(session.playbackState).toBe('paused')
    await act(() => handlers.get('play')!({ action: 'play' }))
    expect(session.playbackState).toBe('playing')
    handlers.get('seekforward')!({ action: 'seekforward' })
    expect(audio.currentTime).toBe(57.5)
    handlers.get('seekbackward')!({ action: 'seekbackward', seekOffset: 4 })
    expect(audio.currentTime).toBe(53.5)
    handlers.get('seekto')!({ action: 'seekto', seekTime: 150 })
    await act(() => audio.dispatchEvent(new Event('seeked')))
    expect(audio.currentTime).toBe(120)
    expect(session.setPositionState).toHaveBeenLastCalledWith({ duration: 120, playbackRate: 1.5, position: 120 })
    await click('Close mini-player')
    expect(handlers.size).toBe(0)
    expect(session.metadata).toBeNull()
    expect(session.playbackState).toBe('none')
    expect(session.setPositionState).toHaveBeenLastCalledWith()
  } finally {
    await dispose()
    Reflect.deleteProperty(navigator, 'mediaSession')
  }
})

it('disables new audio playback while offline', async () => {
  const { container, play, render, click, button, dispose } = audioFixture()
  try {
    await render(entry, false)
    expect(button('Play audio for Episode').disabled).toBe(true)
    expect(container.querySelector('[role="status"]')?.textContent).toBe('Connect to the internet to start audio.')
    await click('Play audio for Episode')
    expect(play).not.toHaveBeenCalled()
  } finally { await dispose() }
})

it('recovers a failed save after reload and keeps the newer server position', async () => {
  const item = { id: 'episode', url: 'https://media.example.test/episode.mp3', position: 42, updatedAt: 100 }
  const disconnected = new PlaybackQueue(async () => { throw new TypeError('Connection lost') })
  await expect(disconnected.save(item)).rejects.toThrow('Connection lost')

  const winner = { position: 65, updatedAt: 101 }
  const send = vi.fn().mockResolvedValue(winner)
  const reopened = new PlaybackQueue(send)
  const receive = vi.fn()
  reopened.subscribe(receive)
  expect(reopened.pending(item.id, item.url)).toEqual(item)
  await reopened.retry(item.id)
  expect(send).toHaveBeenCalledExactlyOnceWith(item)
  expect(receive).toHaveBeenCalledExactlyOnceWith({ ...winner, id: item.id, url: item.url })
  expect(reopened.pending(item.id, item.url)).toBeUndefined()
})

it('keeps a later 60 s pause when two tabs replay the same offline 42 s pause', async () => {
  const db = new PaperDatabase(':memory:')
  const item = { id: 'episode', url: 'https://example.test/file.mp3', position: 42, updatedAt: 100 }
  const connection = vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(false)
  try {
    db.upsertEntries([{ id: item.id, feedId: 'feed', feedTitle: 'Feed', feedUrl: 'https://example.test/feed',
      title: 'Episode', author: '', url: 'https://example.test/episode', contentHtml: '<p>Episode</p>', excerpt: '',
      publishedAt: '2026-01-01T00:00:00Z', timestamp: 1, read: false, starred: false, readingMinutes: 1,
      thumbnailUrl: '', kind: 'article', enclosures: [{ url: item.url, type: 'audio/mpeg' }] }])
    const send = async (write: typeof item) => db.savePlaybackPosition(write.id, write.url, write.position, write.updatedAt)!
    const listener = new PlaybackQueue(send)
    const delayed = Promise.withResolvers<void>()
    const otherTab = new PlaybackQueue(async write => { await delayed.promise; return send(write) })
    await listener.save(item)
    connection.mockReturnValue(true)
    const duplicate = otherTab.retry()
    await listener.retry()
    connection.mockReturnValue(false)
    const later = { ...item, position: 60, updatedAt: 101 }
    await listener.save(later)
    delayed.resolve()
    await duplicate
    expect(listener.pending(item.id, item.url)).toEqual(later)
    connection.mockReturnValue(true)
    await listener.retry()
    expect(db.localEntry(item.id)!.enclosures![0]).toMatchObject({ position: 60, updatedAt: 101 })
    expect(otherTab.pending(item.id, item.url)).toBeUndefined()
  } finally { connection.mockRestore(); db.close() }
})

it('keeps a queued timestamp when the server returns an earlier clamped timestamp', async () => {
  const item = { id: 'skew', url: 'https://example.test/file.mp3', position: 42, updatedAt: 1_000_000 }
  const queue = new PlaybackQueue(async () => ({ position: 42, updatedAt: 300_000 }))
  try {
    await queue.save(item)
    expect(queue.pending(item.id, item.url)).toEqual(item)
  } finally { queue.clear() }
})
