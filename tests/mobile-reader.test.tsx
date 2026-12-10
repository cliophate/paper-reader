import { FRESHRSS_ORGANIZATION_CAPABILITIES, LOCAL_ORGANIZATION_CAPABILITIES } from '../src/server/organization'
// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import App from '../src/client/App'
import { api, ApiError } from '../src/client/api'
import { offlineArticles } from '../src/client/offline'
import type { Entry, EntryPage, Feed } from '../src/client/types'

vi.mock('../src/client/api', async () => ({ ...await vi.importActual('../src/client/api'), api: {
  annotations: vi.fn().mockResolvedValue([]),
  readingPreferences: vi.fn(async () => ({ revision: 0, generation: 0, values: {} })), reload: vi.fn(), organization: vi.fn(), organize: vi.fn(), recentReading: vi.fn(), navigation: vi.fn(), status: vi.fn(), entries: vi.fn(), entry: vi.fn(), entryByNumber: vi.fn(), editState: vi.fn(), markStreamRead: vi.fn(),
  saveArticle: vi.fn(), saveReadwise: vi.fn(), markRelativeRead: vi.fn(), undo: vi.fn(),
  setStreamOrder: vi.fn(), removeFeed: vi.fn(), fullText: vi.fn(), previewRead: vi.fn(), confirmRead: vi.fn(), filters: vi.fn(),
} }))

vi.mock('../src/client/offline', async () => ({ ...await vi.importActual('../src/client/offline'), offlineArticles: vi.fn(), saveOffline: vi.fn(), removeOffline: vi.fn() }))

const post = (id: string): Entry => ({
  id, linkNumber: [...id].reduce((n, char) => n * 31 + char.charCodeAt(0), 1), feedId: id, feedTitle: `Instagram ${id}`, feedUrl: 'https://example.com/feed',
  title: `Post ${id}`, author: 'Photographer', url: `https://example.com/${id}`,
  contentHtml: '<p>A photo and a video.</p><img src="/photo.jpg"><video controls src="/video.mp4"></video><a href="https://example.com">Last link</a>',
  excerpt: '', publishedAt: '2026-09-07T12:00:00Z', timestamp: 1, read: true, starred: false,
  readingMinutes: 1, thumbnailUrl: '', kind: 'instagram',
})
let root: Root
let container: HTMLDivElement
let initialPage: EntryPage

beforeEach(() => {
  vi.useFakeTimers()
  vi.clearAllMocks()
  Object.assign(globalThis, { IS_REACT_ACT_ENVIRONMENT: true })
  vi.stubGlobal('matchMedia', vi.fn((query: string) => ({ matches: query.includes('max-width'), addEventListener() {}, removeEventListener() {} })))
  vi.stubGlobal('EventSource', class { addEventListener() {} removeEventListener() {} close() {} })
  vi.stubGlobal('IntersectionObserver', class { observe() {} disconnect() {} })
  // Simulate a browser that is not delivering animation frames. Navigation
  // must not wait for these to arrive, including when View Transitions exists.
  vi.stubGlobal('requestAnimationFrame', vi.fn(() => 1))
  vi.stubGlobal('cancelAnimationFrame', vi.fn())
  Object.defineProperty(document, 'startViewTransition', { configurable: true, value: vi.fn(() => { throw new Error('Must not freeze the document') }) })
  HTMLElement.prototype.scrollTo = vi.fn(function (this: HTMLElement, options: ScrollToOptions) { this.scrollTop = options.top || 0 })
  HTMLElement.prototype.scrollIntoView = vi.fn()
  history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&entry=a&pane=article&unread=0')
  initialPage = { items: [post('a'), post('b')], continuation: '' }
  vi.mocked(api.entries).mockImplementation(async target => target.id === 'instagram' ? initialPage : { items: [post('c')], continuation: '' })
  vi.mocked(api.navigation).mockResolvedValue({ unread: 0, starred: 0, uncategorized: [], folders: [
    { id: 'instagram', title: 'Instagram', unread: 0, feeds: [] },
    { id: 'tech', title: 'Tech', unread: 0, feeds: [] },
  ] })
  vi.mocked(api.organization).mockImplementation(async () => ({ backend: 'freshrss', capabilities: FRESHRSS_ORGANIZATION_CAPABILITIES, revision: null, navigation: await api.navigation() }))
  vi.mocked(api.editState).mockResolvedValue({ ok: true })
  vi.mocked(api.status).mockResolvedValue({ backend: 'freshrss', backendInstance: 'freshrss:fixture', discussionConfigured: false, readwiseConfigured: false, saveDestinations: [], kirbyConfigured: false, briefingConfigured: false, sync: { lastCompletedAt: null } })
  vi.mocked(offlineArticles).mockResolvedValue([])
  vi.mocked(api.entry).mockResolvedValue({ entry: post('a') })
  container = document.createElement('div')
  document.body.append(container)
  root = createRoot(container)
})

afterEach(async () => {
  await act(async () => root.unmount())
  container.remove()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

async function mount() {
  await act(async () => { root.render(<App />) })
  await act(async () => { await vi.advanceTimersByTimeAsync(0) })
}

async function edge(target = 'video', cancel = false, release = true) {
  const scroll = container.querySelector<HTMLElement>('.article-scroll')!
  Object.defineProperties(scroll, { scrollHeight: { configurable: true, value: 892 }, clientHeight: { configurable: true, value: 700 } })
  await act(async () => { scroll.scrollTop = 180; scroll.dispatchEvent(new Event('scroll', { bubbles: true })) })
  expect(container.querySelector('.article-edge-zone.next')?.textContent).toContain('Release to open')
  if (release) await act(async () => {
    scroll.querySelector(target)!.dispatchEvent(new Event(cancel ? 'touchcancel' : 'touchend', { bubbles: true }))
  })
}

describe('mobile reader switching', () => {
  it('records a longer visit and skips a quick visit with no scrolling', async () => {
    const key = 'paper-reading-positions'
    localStorage.removeItem(key)
    try {
      await mount()
      await act(async () => { await vi.advanceTimersByTimeAsync(1100) })
      await click([...container.querySelectorAll<HTMLButtonElement>('.article-options button')].find(button => button.textContent === 'Next')!)
      await act(async () => { await vi.advanceTimersByTimeAsync(1500) })
      const positions = JSON.parse(localStorage.getItem(key) || '{}')
      expect(positions.a).toBeUndefined()
      expect(positions.b).toMatchObject({ position: 0 })
    } finally { localStorage.removeItem(key) }
  })

  it('opens the destination chooser with q and sends the selected article and its folder tags', async () => {
    vi.mocked(api.status).mockResolvedValue({ ...(await api.status()), readwiseConfigured: true, saveDestinations: [{ id: 'linkding', name: 'Linkding' }] })
    const feed = { id: 'a', categories: ['Tech'] } as Feed
    vi.mocked(api.navigation).mockResolvedValue({ unread: 0, starred: 0, uncategorized: [], folders: [{ id: 'tech', title: 'Tech', unread: 0, feeds: [feed] }] })
    await mount()
    await act(async () => { window.dispatchEvent(new KeyboardEvent('keydown', { key: 'q', bubbles: true })) })
    const chooser = container.querySelector('[role="dialog"][aria-label="Save article to"]')!
    expect(chooser.textContent).toContain('Readwise Reader')
    vi.mocked(api.saveArticle).mockRejectedValue(new Error('Linkding denied access.'))
    await act(async () => { [...chooser.querySelectorAll('button')].find(button => button.textContent === 'Linkding')!.click() })
    expect(api.saveArticle).toHaveBeenCalledWith('linkding', post('a').url, post('a').title, ['Tech'])
    expect(api.saveReadwise).not.toHaveBeenCalled()
    expect(container.textContent).toContain('Linkding denied access.')
  })

  it('shows the destination note when a save shortens a tag', async () => {
    vi.mocked(api.status).mockResolvedValue({ ...(await api.status()), readwiseConfigured: false, saveDestinations: [{ id: 'linkwarden', name: 'Linkwarden' }] })
    vi.mocked(api.saveArticle).mockResolvedValue({ ok: true, note: 'Paper shortened tags to fit the 50-character limit.' })
    await mount()
    await act(async () => { window.dispatchEvent(new KeyboardEvent('keydown', { key: 'q', bubbles: true })) })
    expect(container.textContent).toContain('Saved to Linkwarden. Paper shortened tags to fit the 50-character limit.')
  })

  it('opens a numbered FreshRSS article once after an enclosure timeout and retries on a later open', async () => {
    const article = { ...post('a'), kind: 'article' as const, enclosuresUnchecked: true }
    initialPage.items[0] = article
    history.replaceState(null, '', '/folder/1/instagram/a/' + article.linkNumber)
    const navigation = await api.navigation()
    navigation.folders[0].linkNumber = 1
    vi.mocked(api.entryByNumber).mockResolvedValue({ entry: article })
    vi.mocked(api.entry).mockResolvedValue({ entry: article })
    await mount()
    expect(container.querySelector('.article-header h1')?.textContent).toBe(article.title)
    expect(api.entryByNumber).toHaveBeenCalledOnce()
    expect(api.entry).not.toHaveBeenCalled()
    for (const index of [1, 0]) await act(() => container.querySelectorAll<HTMLElement>('.story-row')[index].click())
    expect(api.entry).toHaveBeenCalledExactlyOnceWith(article.id)
  })

  it('plays an Instagram story in place from its bridge poster', async () => {
    const page = 'https://bridge.example/items/1.html'
    const poster = 'https://bridge.example/media/1_poster.jpg'
    const video = 'https://bridge.example/media/1.mp4'
    const story = { ...post('a'), url: page, thumbnailUrl: 'https://bridge.example/thumbnail.jpg',
      enclosures: [{ url: video, type: 'video/mp4' }],
      contentHtml: `<p><a href="${page}"><img src="${poster}" alt="Video story by @someone" /></a></p>
        <p><a href="${page}">Watch cached video</a> · <a href="${video}">Open video file</a></p>` }
    initialPage.items[0] = story
    vi.mocked(api.entry).mockResolvedValue({ entry: story })
    const play = vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    try {
      await mount()
      const card = container.querySelector('.social-card')!
      expect(card.querySelectorAll(`img[src="${poster}"]`)).toHaveLength(1)
      expect(card.querySelector('.enclosure-preview img')?.getAttribute('src')).toBe(poster)
      expect(card.querySelectorAll('button')).toHaveLength(1)
      expect(card.querySelectorAll('video')).toHaveLength(1)
      const player = card.querySelector('video')!
      expect(player.poster).toBe(poster)
      expect(player.preload).toBe('none')
      expect(player.hasAttribute('src')).toBe(false)
      expect(player.hidden).toBe(true)
      const button = card.querySelector('button')!
      expect(button.getAttribute('aria-label')).toBe('Play video for Post a')
      await act(() => button.click())
      expect(play).toHaveBeenCalledOnce()
      expect(player.src).toBe(video)
      expect(player.hidden).toBe(false)
      expect(card.querySelector('button')).toBeNull()
    } finally { play.mockRestore() }
  })

  it('uses the thumbnail for a poster-less social video and keeps the caption', async () => {
    const thumbnailUrl = 'https://bridge.example/media/cover.jpg'
    const story = { ...post('a'), thumbnailUrl, enclosures: [{ url: 'https://bridge.example/media/2.mp4', type: 'video/mp4' }],
      contentHtml: `<p><a href="/story"><img src="${thumbnailUrl}">Story details</a></p>` }
    initialPage.items[0] = story
    vi.mocked(api.entry).mockResolvedValue({ entry: story })
    await mount()
    const card = container.querySelector('.social-card')!
    expect(card.querySelector('.enclosure-preview img')?.getAttribute('src')).toBe(thumbnailUrl)
    expect(card.querySelector('.social-content img')).toBeNull()
    expect(card.querySelector('.social-content a')?.textContent).toBe('Story details')
  })

  it('keeps the poster and caption of an Instagram reel', async () => {
    const poster = 'https://bridge.example/media/3_poster.jpg'
    const video = 'https://bridge.example/media/3.mp4'
    const reel = { ...post('a'), thumbnailUrl: '', enclosures: [{ url: video, type: 'video/mp4' }],
      contentHtml: `<p><video controls preload="metadata" poster="${poster}" src="${video}"><a href="${video}">Open cached video</a></video></p>
        <p>on film*</p><p><a href="https://www.instagram.com/reel/abc/">Open reel on Instagram</a></p>` }
    initialPage.items[0] = reel
    vi.mocked(api.entry).mockResolvedValue({ entry: reel })
    await mount()
    const card = container.querySelector('.social-card')!
    expect(card.querySelector('.enclosure-preview img')?.getAttribute('src')).toBe(poster)
    expect(card.querySelectorAll('video')).toHaveLength(1)
    expect(card.querySelector('.social-content')?.textContent).toContain('on film*')
    expect(card.querySelector('.social-content a')?.textContent).toBe('Open reel on Instagram')
  })

  async function openEpisode() {
    vi.spyOn(HTMLMediaElement.prototype, 'load').mockImplementation(() => {})
    vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(() => {})
    const file = { url: 'https://example.test/episode.mp3', type: 'audio/mpeg', position: 10, updatedAt: 1 }
    const episode = { ...post('a'), kind: 'article' as const, enclosures: [file] }
    initialPage.items[0] = episode
    vi.mocked(api.entry).mockResolvedValue({ entry: episode })
    await mount()
    return async () => {
      await act(() => container.querySelector<HTMLButtonElement>('.enclosure-player button')!.click())
      const audio = container.querySelector('audio')!
      Object.defineProperty(audio, 'duration', { value: 150, configurable: true })
      await act(() => audio.dispatchEvent(new Event('loadedmetadata')))
      return audio
    }
  }

  it.each(['reconnect', 'reopen'])('retries the last buffered pause on %s', async trigger => {
    const play = vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const connection = vi.spyOn(navigator, 'onLine', 'get')
    const fetch = vi.fn(async (_url, init) => Response.json(JSON.parse(init.body)))
    vi.stubGlobal('fetch', fetch)
    try {
      const start = await openEpisode()
      const audio = await start()
      connection.mockReturnValue(false)
      await act(() => { window.dispatchEvent(new Event('offline')) })
      for (const seconds of [20, 42]) {
        vi.advanceTimersByTime(1)
        audio.currentTime = seconds
        await act(() => { audio.dispatchEvent(new Event('pause')) })
      }
      expect(fetch).not.toHaveBeenCalledWith('/api/playback', expect.anything())
      if (trigger === 'reopen') {
        await act(() => container.querySelectorAll<HTMLElement>('.story-row')[1].click())
        connection.mockReturnValue(true)
        await act(() => container.querySelectorAll<HTMLElement>('.story-row')[0].click())
      } else {
        connection.mockReturnValue(true)
        await act(() => { window.dispatchEvent(new Event('online')) })
      }
      const writes = fetch.mock.calls.filter(([url]) => url === '/api/playback')
      expect(writes).toHaveLength(1)
      expect(JSON.parse(writes[0][1].body)).toMatchObject({ id: 'a', position: 42, updatedAt: Date.now() })
    } finally { play.mockRestore(); connection.mockRestore() }
  })

  it.each([true, false])('leaves the listener in place after a delayed response, playing=%s', async playing => {
    const play = vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    try {
      const start = await openEpisode()
      const audio = await start()
      let respond!: (response: Response) => void
      const fetch = vi.fn().mockReturnValueOnce(new Promise<Response>(resolve => { respond = resolve }))
        .mockImplementation(async (_url, init) => Response.json(JSON.parse(init.body)))
      vi.stubGlobal('fetch', fetch)
      audio.currentTime = 20
      await act(() => { audio.dispatchEvent(new Event('pause')) })
      expect(fetch).toHaveBeenCalledTimes(1)
      if (playing) {
        Object.defineProperty(audio, 'paused', { value: false })
        await act(() => audio.dispatchEvent(new Event('play')))
        audio.currentTime = 33
      }
      await act(() => { respond(Response.json({ position: 65, updatedAt: Date.now() + 1 })) })
      await act(() => audio.dispatchEvent(new Event('loadedmetadata')))
      expect(audio.currentTime).toBe(playing ? 33 : 20)
    } finally { play.mockRestore() }
  })

  it('navigates with j and k while Caps Lock is enabled', async () => {
    await mount()
    for (const [key, selectedId] of [['J', 'b'], ['K', 'a']]) {
      const event = new KeyboardEvent('keydown', { key, modifierCapsLock: true, bubbles: true, cancelable: true })
      expect(event.getModifierState('CapsLock')).toBe(true)
      expect(event.shiftKey).toBe(false)
      await act(async () => { document.body.dispatchEvent(event) })
      expect(event.defaultPrevented).toBe(true)
      expect(history.state.selectedId).toBe(selectedId)
    }
  })

  it('leaves browser modifiers untouched while preserving Shift+A, help and command shortcuts', async () => {
    initialPage.items[0] = { ...post('a'), kind: 'article' }
    await mount()
    for (const modifier of ['ctrlKey', 'metaKey', 'altKey']) {
      for (const key of ['f', 'A', 'j', '/', '?']) {
        const event = new KeyboardEvent('keydown', { key, [modifier]: true, shiftKey: key === 'A', bubbles: true, cancelable: true })
        await act(async () => { window.dispatchEvent(event) })
        expect(event.defaultPrevented).toBe(false)
      }
    }
    expect(api.fullText).not.toHaveBeenCalled()
    expect(api.markStreamRead).not.toHaveBeenCalled()
    expect(container.querySelector('[role="dialog"]')).toBeNull()
    vi.mocked(api.markStreamRead).mockResolvedValue({ ok: true, count: 0 })
    const shiftA = new KeyboardEvent('keydown', { key: 'A', shiftKey: true, cancelable: true })
    await act(async () => { window.dispatchEvent(shiftA) })
    expect(shiftA.defaultPrevented).toBe(true)
    expect(api.markStreamRead).toHaveBeenCalledOnce()
    await act(async () => { window.dispatchEvent(new KeyboardEvent('keydown', { key: '?', shiftKey: true })) })
    expect(container.textContent).toContain('Keyboard shortcuts')
    await act(async () => { window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' })) })
    const command = new KeyboardEvent('keydown', { key: 'k', ctrlKey: true, cancelable: true })
    await act(async () => { window.dispatchEvent(command) })
    expect(command.defaultPrevented).toBe(true)
  })

  it.each([false, true])('enters the preceding folder at its last article and continues paging backward, sync=%s', async sync => {
    const events = new Map<string, EventListener>()
    vi.stubGlobal('EventSource', class {
      addEventListener(name: string, listener: EventListener) { events.set(name, listener) }
      removeEventListener() {}
      close() {}
    })
    history.replaceState(null, '', '/?kind=category&id=tech&title=Tech&entry=c&pane=article&unread=0')
    vi.mocked(api.entry).mockResolvedValue({ entry: post('c') })
    vi.mocked(api.entries).mockImplementation(async (target, unread, query, cursor, signal, dates, reverse) => {
      if (target.id === 'tech') return { items: [post('c')], continuation: '' }
      if (!reverse) return { items: [post('first'), post('80')], continuation: 'forward' }
      return cursor ? { items: [post('80')], continuation: '' } : { items: [post('99'), post('100')], continuation: '', previousContinuation: 'backward' }
    })
    await mount()
    const previous = async () => { await act(async () => { window.dispatchEvent(new KeyboardEvent('keydown', { key: 'k' })) }) }
    await previous()
    expect(container.querySelector('.article-title')?.textContent || container.textContent).toContain('Post 100')
    if (sync) {
      await act(async () => { events.get('sync')!(new Event('sync')) })
      expect(container.textContent).not.toContain('Post first')
    }
    await previous()
    await previous()
    expect(api.entries).toHaveBeenLastCalledWith(expect.objectContaining({ id: 'instagram' }), false, '', 'backward', expect.any(AbortSignal), {}, true)
    expect(container.textContent).toContain('Post 80')
  })

  // About 85 key presses each re-render the reader. This checks behavior, so give
  // it headroom on busy runners instead of the five-second default.
  it('keeps the reverse window on foreground Refresh, then Next enters the following feed', async () => {
    const feeds = ['instagram', 'tech'].map(id => feed(id, 0))
    vi.mocked(api.navigation).mockResolvedValue({ unread: 0, starred: 0, uncategorized: feeds, folders: [] })
    history.replaceState(null, '', '/?kind=feed&id=tech&title=tech&entry=c&pane=article&unread=0')
    vi.mocked(api.entry).mockResolvedValue({ entry: { ...post('c'), feedId: 'tech', kind: 'article' } })
    const posts = Array.from({ length: 100 }, (_, i) => ({ ...post(String(i + 1)), kind: 'article' as const, feedId: 'instagram', timestamp: 100 - i }))
    vi.mocked(api.entries).mockImplementation(async (target, unread, query, cursor, signal, dates, reverse) => {
      if (target.id === 'tech') return { items: [{ ...post('c'), feedId: 'tech', kind: 'article' }], continuation: '' }
      if (!reverse) return { items: posts.slice(0, 80), continuation: 'forward' }
      return cursor ? { items: posts.slice(0, 20), continuation: '' }
        : { items: posts.slice(20), continuation: '', previousContinuation: 'backward' }
    })
    await mount()
    const key = async (key: string) => { await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true })) }) }
    await key('k')
    expect(container.querySelector('.article-scroll h1')?.textContent).toContain('Post 100')
    await act(async () => { container.querySelector<HTMLButtonElement>('[aria-label="Refresh"]')!.click() })
    expect(api.reload).toHaveBeenCalledOnce()
    expect(api.entries).toHaveBeenLastCalledWith(expect.objectContaining({ id: 'instagram' }), false, '', '', expect.any(AbortSignal), {}, true)
    expect(container.querySelector('.article-scroll h1')?.textContent).toContain('Post 100')
    await key('j')
    expect(container.querySelector('.article-scroll h1')?.textContent).toContain('Post c')
    await key('k')
    // Expand the reverse window, then refresh without discarding its first page.
    for (let i = 0; i < 80; i++) await key('k')
    expect(container.querySelector('.article-scroll h1')?.textContent).toContain('Post 20')
    await key('r')
    expect(container.querySelector('.article-scroll h1')?.textContent).toContain('Post 20')
    await key('k')
    expect(container.querySelector('.article-scroll h1')?.textContent).toContain('Post 19')
    await key('j')
    expect(container.querySelector('.article-scroll h1')?.textContent).toContain('Post 20')
  }, 20_000)

  it('starts a reordered stream from its first forward page after entering it backward', async () => {
    const feeds = ['instagram', 'tech'].map(id => feed(id, 0))
    vi.mocked(api.navigation).mockResolvedValue({ unread: 0, starred: 0, uncategorized: feeds, folders: [] })
    history.replaceState(null, '', '/?kind=feed&id=tech&title=tech&entry=c&pane=article&unread=0')
    vi.mocked(api.entry).mockResolvedValue({ entry: { ...post('c'), feedId: 'tech', kind: 'article' } })
    const posts = Array.from({ length: 100 }, (_, i) => ({ ...post(String(i + 1)), kind: 'article' as const, feedId: 'instagram', timestamp: 100 - i }))
    vi.mocked(api.entries).mockImplementation(async (target, _unread, _query, cursor, _signal, _dates, reverse) => {
      if (target.id === 'tech') return { items: [{ ...post('c'), feedId: 'tech', kind: 'article' }], continuation: '' }
      if (!reverse) return { items: posts.slice(0, 80), continuation: 'forward' }
      return cursor ? { items: posts.slice(0, 20), continuation: '' }
        : { items: posts.slice(20), continuation: '', previousContinuation: 'backward' }
    })
    vi.mocked(api.setStreamOrder).mockImplementation(async (_stream, order) => ({ ok: true, order }))
    await mount()
    await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', bubbles: true })) })
    expect(container.querySelector('.article-scroll h1')?.textContent).toContain('Post 100')
    const select = container.querySelector<HTMLSelectElement>('[aria-label="Article order"]')!
    await act(async () => { select.value = 'oldest'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    expect(api.setStreamOrder).toHaveBeenCalledWith(expect.objectContaining({ id: 'instagram' }), 'oldest')
    expect(api.entries).toHaveBeenLastCalledWith(expect.objectContaining({ id: 'instagram' }), false, '', '', expect.any(AbortSignal), {}, false)
  })

  it('refreshes the reader when a pending filter finishes after Settings closes', async () => {
    const pending = { id: 'filter', phrase: 'kelvin', scope: 'title' as const, feedId: '', feedTitle: '', matchCount: 0, matching: true, createdAt: '2026-01-01', actions: ['hide' as const], undoTokens: [], targetId: '', targetName: '' }
    vi.mocked(api.filters).mockResolvedValue([pending])
    await mount()
    await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { key: ',', bubbles: true })) })
    const filtersTab = [...container.querySelectorAll<HTMLButtonElement>('.settings-nav button')].find(button => button.textContent === 'Article rules')!
    await act(async () => { filtersTab.click() })
    await act(async () => { await vi.dynamicImportSettled() })
    expect(container.textContent).toContain('Matching...')
    await act(async () => { container.querySelector<HTMLButtonElement>('[role="dialog"][aria-label="Settings"] [aria-label="Close"]')!.click() })
    const loads = vi.mocked(api.entries).mock.calls.length
    const navigations = vi.mocked(api.navigation).mock.calls.length
    await act(async () => { await vi.advanceTimersByTimeAsync(2000) })
    expect(api.entries).toHaveBeenCalledTimes(loads)
    vi.mocked(api.filters).mockResolvedValue([{ ...pending, matching: false, matchCount: 3 }])
    await act(async () => { await vi.advanceTimersByTimeAsync(2000) })
    expect(api.navigation.mock.calls.length).toBeGreaterThan(navigations)
    expect(vi.mocked(api.entries).mock.calls.length).toBeGreaterThan(loads)
    const polls = vi.mocked(api.filters).mock.calls.length
    await act(async () => { await vi.advanceTimersByTimeAsync(10_000) })
    expect(api.filters).toHaveBeenCalledTimes(polls)
  })

  it.each([true, false])('counts loaded rows using the active unread filter, unread=%s', async unreadOnly => {
    history.replaceState(null, '', `/?kind=category&id=instagram&title=Instagram&pane=stories&unread=${unreadOnly ? '1' : '0'}`)
    initialPage.items = Array.from({ length: 9 }, (_, index) => ({ ...post(String(index)), read: index === 0 }))
    vi.mocked(api.navigation).mockResolvedValue({ unread: 8, starred: 0, uncategorized: [], folders: [
      { id: 'instagram', title: 'Instagram', unread: 8, feeds: [] },
    ] })
    await mount()
    expect(container.querySelectorAll('.story-row')).toHaveLength(9)
    expect(container.querySelector('.filter-row')?.textContent).toContain(unreadOnly ? '8 of 8 loaded' : '9 loaded')
  })

  it('hides the discussion action when discussion is not configured', async () => {
    await mount()
    expect(container.querySelector('button[aria-label="Discuss article"]')).toBeNull()
  })

  it('shows a distinct discussion icon when configured and disables the action offline', async () => {
    vi.mocked(api.status).mockResolvedValue({ ...(await api.status()), discussionConfigured: true })
    initialPage.items[0] = { ...post('a'), kind: 'article' }
    await mount()
    const discuss = container.querySelector<HTMLButtonElement>('button[aria-label="Discuss article"]')!
    expect(discuss.disabled).toBe(false)
    expect(discuss.title).toBe('Discuss article')
    expect(discuss.querySelector('svg')?.innerHTML).not.toBe(container.querySelector('button[aria-label="Fetch full article"] svg')?.innerHTML)
    const connection = vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(false)
    await act(async () => { window.dispatchEvent(new Event('offline')) })
    expect(discuss.disabled).toBe(true)
    connection.mockReturnValue(true)
    await act(async () => { window.dispatchEvent(new Event('online')) })
    expect(discuss.disabled).toBe(false)
    connection.mockRestore()
  })

  it('exposes separate story open and options buttons without nested interactive controls', async () => {
    await mount()
    const interactive = 'button, a[href], input, select, textarea, [role="button"], [tabindex]'
    for (const row of container.querySelectorAll('.story-row')) {
      expect(row.matches(interactive)).toBe(false)
      for (const control of row.querySelectorAll(interactive)) expect(control.querySelector(interactive)).toBeNull()
      expect(row.querySelector('.story-open')?.getAttribute('aria-label')).toBe(row.querySelector('h2')?.textContent)
    }
    const row = container.querySelectorAll('.story-row')[1]
    const open = row.querySelector<HTMLButtonElement>('.story-open')!
    open.focus()
    expect(document.activeElement).toBe(open)
    await act(async () => { open.click() })
    expect(history.state.selectedId).toBe('b')
    const options = row.querySelector<HTMLButtonElement>('.row-options')!
    options.focus()
    await act(async () => { options.click() })
    expect(container.querySelector('[role="menu"]')).not.toBeNull()
    expect(history.state.selectedId).toBe('b')
  })

  it.each(['.story-open', '.row-options'])('leaves native Enter and Space activation on %s to the button', async selector => {
    await mount()
    const control = container.querySelectorAll('.story-row')[1].querySelector(selector)!
    for (const key of ['Enter', ' ']) {
      const event = new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true })
      await act(async () => { control.dispatchEvent(event) })
      expect(event.defaultPrevented).toBe(false)
      expect(history.state.selectedId).toBe('a')
    }
  })

  it('opens the touch context menu and suppresses the following story click', async () => {
    await mount()
    const open = container.querySelectorAll('.story-row')[1].querySelector<HTMLButtonElement>('.story-open')!
    const press = new PointerEvent('pointerdown', { bubbles: true, clientX: 30, clientY: 40, pointerType: 'touch', isPrimary: true })
    await act(async () => { open.dispatchEvent(press); await vi.advanceTimersByTimeAsync(450) })
    expect(container.querySelector('[role="menu"]')).not.toBeNull()
    await act(async () => { open.dispatchEvent(new Event('pointerup', { bubbles: true })); open.click() })
    expect(history.state.selectedId).toBe('a')
    await act(async () => { open.click() })
    expect(history.state.selectedId).toBe('b')
  })

  it.each(['pointermove', 'pointercancel'])('cancels a touch context menu on %s', async type => {
    await mount()
    const open = container.querySelector<HTMLButtonElement>('.story-open')!
    const press = new PointerEvent('pointerdown', { bubbles: true, clientX: 30, clientY: 40, pointerType: 'touch', isPrimary: true })
    await act(async () => {
      open.dispatchEvent(press)
      open.dispatchEvent(new PointerEvent(type, { bubbles: true, clientX: 30, clientY: 60 }))
      await vi.advanceTimersByTimeAsync(450)
    })
    expect(container.querySelector('[role="menu"]')).toBeNull()
  })

  it.each(['', 'not-a-date', '0', '1970-01-01T00:00:00.000Z', undefined])('opens an article with unavailable publication date %s without crashing', async publishedAt => {
    initialPage.items[0] = { ...post('a'), kind: 'article', publishedAt: publishedAt as string, timestamp: 0 }
    await mount()
    expect(container.querySelector('.article-kicker')?.textContent).toContain('Date unavailable')
    expect(container.querySelector('.story-list')?.textContent).toContain('Date unavailable')
    expect(container.textContent).not.toContain('NaNd')
  })

  it.each(['j', 'k'])('keeps %s navigation working after marking an unread folder read', async key => {
    history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&entry=a&pane=article&unread=1')
    initialPage.continuation = 'old-page'
    const folders = [
      { id: 'before', title: 'Before', unread: 1, feeds: [] },
      { id: 'instagram', title: 'Instagram', unread: 2, feeds: [] },
      { id: 'empty', title: 'Empty', unread: 0, feeds: [] },
      { id: 'tech', title: 'Tech', unread: 1, feeds: [] },
    ]
    vi.mocked(api.navigation).mockResolvedValue({ unread: 4, starred: 0, uncategorized: [], folders })
    vi.mocked(api.markStreamRead).mockImplementation(async () => {
      folders[1].unread = 0
      return { ok: true, count: 2 }
    })
    await mount()
    await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'A', shiftKey: true })) })
    expect(container.querySelectorAll('.story-row')).toHaveLength(0)
    expect(container.querySelector('.load-more-marker')?.textContent).toBe('End')
    vi.mocked(api.entries).mockClear()
    await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key })) })
    expect(history.state.stream.id).toBe(key === 'j' ? 'tech' : 'before')
    expect(history.state.selectedId).toBe('c')
    expect(api.entries).toHaveBeenCalledTimes(1)
    expect(vi.mocked(api.entries).mock.calls[0][3]).toBe('')
  })

  it.each([false, true])('keeps a newer list and selection when bulk read finishes, including return=%s', async returnToFolder => {
    history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&entry=a&pane=article&unread=1')
    initialPage.items = initialPage.items.map(entry => ({ ...entry, read: false, stateRevision: 1 }))
    let finish!: (result: { ok: boolean; count: number; undoToken: string }) => void
    vi.mocked(api.markStreamRead).mockReturnValue(new Promise(resolve => { finish = resolve }))
    vi.mocked(api.undo).mockResolvedValue({ ok: true, count: 2 })
    await mount()
    await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'A', shiftKey: true })) })
    const navigate = async (id: string, entry: string) => {
      await act(async () => {
        history.pushState(null, '', `/?kind=category&id=${id}&title=${id === 'tech' ? 'Tech' : 'Instagram'}&entry=${entry}&pane=article&unread=1`)
        window.dispatchEvent(new PopStateEvent('popstate'))
      })
      await act(async () => { await vi.advanceTimersByTimeAsync(0) })
    }
    await navigate('tech', 'c')
    if (returnToFolder) {
      initialPage.items.push({ ...post('new'), read: false, stateRevision: 1 })
      await navigate('instagram', 'new')
    }
    const rows = container.querySelectorAll('.story-row').length
    const selection = location.search
    await act(async () => { finish({ ok: true, count: 2, undoToken: 'synthetic-undo' }) })
    expect(container.querySelectorAll('.story-row')).toHaveLength(rows)
    expect(location.search).toBe(selection)
    expect(container.querySelector('.article-view')).not.toBeNull()
    vi.mocked(api.entries).mockClear()
    await act(async () => { container.querySelector<HTMLButtonElement>('.toast button')!.click() })
    expect(api.undo).toHaveBeenCalledWith('synthetic-undo')
    expect(api.entries).not.toHaveBeenCalled()
    expect(container.querySelectorAll('.story-row')).toHaveLength(rows)
    expect(location.search).toBe(selection)
  })

  it('traverses feeds in sidebar order, skips empty feeds, and deduplicates memberships', async () => {
    history.replaceState(null, '', '/?kind=feed&id=first&entry=a&pane=article&unread=1')
    const feed = (id: string, unread = 1) => ({ id, title: id, unread, url: `https://example.com/${id}` })
    vi.mocked(api.navigation).mockResolvedValue({ unread: 3, starred: 0, uncategorized: [feed('last')], folders: [
      { id: 'one', title: 'One', unread: 2, feeds: [feed('first'), feed('empty', 0), feed('stale'), feed('next')] },
      { id: 'two', title: 'Two', unread: 1, feeds: [feed('first')] },
    ] })
    vi.mocked(api.entry).mockResolvedValue({ entry: { ...post('a'), feedId: 'first' } })
    vi.mocked(api.entries).mockImplementation(async target => ({ items: target.id === 'stale' ? [] : [post(target.id === 'first' ? 'a' : target.id)], continuation: '' }))
    await mount()
    vi.mocked(api.entries).mockClear()
    const key = async (key: string) => { await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key })) }) }
    await key('j')
    expect(history.state.stream.id).toBe('next')
    expect(vi.mocked(api.entries).mock.calls.map(call => call[0].id)).toEqual(['stale', 'next'])
    await key('j')
    expect(history.state.stream.id).toBe('last')
    await key('k')
    expect(history.state.stream.id).toBe('next')
  })

  it('does not navigate articles from a select or editable descendant', async () => {
    await mount()
    const select = container.querySelector<HTMLSelectElement>('[aria-label="Article order"]')!
    const editable = document.createElement('div')
    editable.contentEditable = 'true'
    editable.setAttribute('contenteditable', 'true')
    editable.innerHTML = '<span>Editing</span>'
    container.append(editable)
    await act(async () => {
      select.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'j' }))
      editable.firstElementChild!.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'j' }))
    })
    expect(history.state.selectedId).toBe('a')
    editable.remove()
  })

  it('ignores an obsolete source failure after a successful reload, but keeps a current failure visible', async () => {
    const sources: EventTarget[] = []
    vi.stubGlobal('EventSource', class extends EventTarget { constructor() { super(); sources.push(this) } close() {} })
    let failOld!: (error: Error) => void
    vi.mocked(api.organization).mockImplementationOnce(() => new Promise((_resolve, reject) => { failOld = reject }))
    await mount()
    const oldSignal = vi.mocked(api.organization).mock.calls[0][1]!
    await act(async () => { sources.at(-1)!.dispatchEvent(new Event('sync')) })
    expect(oldSignal.aborted).toBe(true)
    expect(container.textContent).toContain('Instagram')
    await act(async () => { failOld(new TypeError('NetworkError while attempting to fetch sources')) })
    expect(container.querySelector('.reader-status')?.textContent).not.toContain('NetworkError')
    vi.mocked(api.organization).mockRejectedValueOnce(new TypeError('Current source failure'))
    await act(async () => { sources.at(-1)!.dispatchEvent(new Event('sync')) })
    expect(container.querySelector('.reader-status')?.textContent).toContain('Current source failure')
    await act(async () => { sources.at(-1)!.dispatchEvent(new Event('sync')) })
    expect(container.querySelector('.reader-status')?.textContent).not.toContain('Current source failure')
  })

  it('aborts source requests when a reload leaves the page', async () => {
    let fail!: (error: Error) => void
    vi.mocked(api.organization).mockImplementationOnce(() => new Promise((_resolve, reject) => { fail = reject }))
    await mount()
    const signal = vi.mocked(api.organization).mock.calls[0][1]!
    await act(async () => {
      window.dispatchEvent(new PageTransitionEvent('pagehide'))
      fail(new TypeError('NetworkError while attempting to fetch sources'))
    })
    expect(signal.aborted).toBe(true)
    expect(container.querySelector('.reader-status')?.textContent).not.toContain('NetworkError')
    await act(async () => { window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true })) })
    expect(api.organization).toHaveBeenCalledTimes(2)
    expect(container.textContent).toContain('Instagram')
  })

  it('keeps the programmatic reader focus target out of Tab order and leaves article controls tabbable', async () => {
    await mount()
    const article = container.querySelector<HTMLElement>('.article-view')!
    expect(article.tabIndex).toBe(-1)
    article.focus()
    expect(document.activeElement).toBe(article)
    expect(article.querySelector<HTMLAnchorElement>('a[href]')!.tabIndex).toBe(0)
    expect(article.querySelector<HTMLButtonElement>('button:not(:disabled)')!.tabIndex).toBe(0)
  })

  it('opens the existing discovery flow from the Feeds add menu and returns focus on close', async () => {
    await mount()
    const plus = container.querySelector<HTMLButtonElement>('[aria-label="Add feed or folder"]')!
    await act(async () => { plus.focus(); plus.click() })
    const add = [...document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')].find(button => button.textContent === 'Add feed')!
    await act(async () => add.click())
    await act(async () => { await vi.dynamicImportSettled() })
    expect(container.querySelector('[role="dialog"]')?.getAttribute('aria-label')).toBe('Settings')
    expect(container.querySelector('[aria-label="Discover feeds"]')).not.toBeNull()
    expect(container.querySelectorAll('.subscription-tools')).toHaveLength(1)
    expect(container.querySelector('.feed-add-form')).toBeNull()
    await act(async () => { window.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'Escape' })) })
    expect(container.querySelector('[role="dialog"]')).toBeNull()
    expect(document.activeElement).toBe(plus)
  })

  it('reveals the end marker before J crosses into the next folder', async () => {
    await mount()
    vi.mocked(HTMLElement.prototype.scrollIntoView).mockClear()
    await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'j' })) })
    const marker = container.querySelector('.load-more-marker')!
    expect(history.state.selectedId).toBe('b')
    expect(marker.textContent).toBe('End')
    expect(vi.mocked(HTMLElement.prototype.scrollIntoView).mock.contexts.at(-1)).toBe(marker)
    await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'j' })) })
    expect(history.state.stream.id).toBe('tech')
    expect(container.querySelector('.stream-title h1')?.textContent).toBe('Tech')
    expect(container.querySelector('.stream-boundary')?.textContent).toBe('Beginning')
  })

  it('reveals the beginning marker when K reaches the first article', async () => {
    history.replaceState(null, '', '/?kind=category&id=tech&title=Tech&entry=b&pane=article&unread=0')
    vi.mocked(api.entries).mockResolvedValue(initialPage)
    vi.mocked(api.entry).mockResolvedValue({ entry: post('b') })
    await mount()
    vi.mocked(HTMLElement.prototype.scrollIntoView).mockClear()
    await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'k' })) })
    expect(history.state.selectedId).toBe('a')
    const marker = container.querySelector('.stream-boundary')!
    expect(marker.textContent).toBe('Beginning')
    expect(vi.mocked(HTMLElement.prototype.scrollIntoView).mock.contexts.at(-1)).toBe(marker)
  })

  it('does not call a page boundary the end of the stream', async () => {
    initialPage.continuation = 'next-page'
    await mount()
    vi.mocked(HTMLElement.prototype.scrollIntoView).mockClear()
    await act(async () => { document.body.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'j' })) })
    expect(container.querySelector('.load-more-marker')?.textContent).not.toContain('End')
    expect(vi.mocked(HTMLElement.prototype.scrollIntoView).mock.contexts.at(-1)).toBe(container.querySelectorAll('.story-row')[1])
  })

  it('saves the folder order and uses the reordered list for article navigation', async () => {
    initialPage.order = 'newest'
    await mount()
    vi.mocked(api.setStreamOrder).mockImplementation(async (_stream, order) => {
      initialPage = { items: [post('b'), post('a')], continuation: '', order }
      return { ok: true, order }
    })
    const select = container.querySelector<HTMLSelectElement>('[aria-label="Article order"]')!
    expect(select.value).toBe('newest')
    await act(async () => { select.value = 'oldest'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    expect(api.setStreamOrder).toHaveBeenCalledWith(expect.objectContaining({ kind: 'category', id: 'instagram' }), 'oldest')
    expect(select.value).toBe('oldest')
    expect([...container.querySelectorAll('.story-row h2')].map(n => n.textContent)).toEqual(['Post b', 'Post a'])
    await act(async () => { container.querySelectorAll<HTMLElement>('.story-row')[1].click() })
    // Previous now means the older article immediately before the open one.
    const scroll = container.querySelector<HTMLElement>('.article-scroll')!
    Object.defineProperties(scroll, { scrollHeight: { configurable: true, value: 892 }, clientHeight: { configurable: true, value: 700 } })
    await act(async () => { scroll.scrollTop = 0; scroll.dispatchEvent(new Event('scroll', { bubbles: true })) })
    await act(async () => { scroll.querySelector('video')!.dispatchEvent(new Event('touchend', { bubbles: true })) })
    expect(history.state.selectedId).toBe('b')
    expect(api.editState).not.toHaveBeenCalled()
  })

  it('sends the displayed standalone revision and restores server state after a conflict', async () => {
    initialPage.items[0] = { ...post('a'), stateRevision: 4 }
    vi.mocked(api.entry).mockResolvedValue({ entry: initialPage.items[0] })
    vi.mocked(api.status).mockResolvedValue({ backend: 'standalone', backendInstance: 'standalone:fixture', discussionConfigured: false, readwiseConfigured: false, saveDestinations: [], kirbyConfigured: false, briefingConfigured: false, sync: { lastCompletedAt: null } })
    vi.mocked(api.editState).mockRejectedValue(new ApiError('Article state changed', 409, 'state-conflict', undefined, { a: { read: true, starred: true, revision: 5 } }))
    await mount()
    const star = container.querySelector<HTMLButtonElement>('[aria-label="Star article"]')!
    await act(async () => { star.click() })
    expect(api.editState).toHaveBeenCalledWith(['a'], 'star', 'reader', { expectedRevisions: { a: 4 }, undo: true })
    expect(container.querySelector('[aria-label="Remove star"]')).not.toBeNull()
    expect(container.textContent).toContain('Article state changed')
    vi.mocked(api.editState).mockResolvedValue({ ok: true, revisions: { a: 6 }, undoToken: 'synthetic-undo' })
    await act(async () => { container.querySelector<HTMLButtonElement>('[aria-label="Remove star"]')!.click() })
    expect(api.editState).toHaveBeenLastCalledWith(['a'], 'unstar', 'reader', { expectedRevisions: { a: 5 }, undo: true })
  })

  it('allows opaque standalone subscription IDs and disables historical unsubscribed sources', async () => {
    history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&pane=list&unread=0')
    initialPage = { items: [{ ...post('one'), feedId: 'paper:subscription:opaque' }, { ...post('two'), feedId: 'feed/historical' }], continuation: '' }
    vi.mocked(api.entries).mockImplementation(async () => initialPage)
    const navigation = { unread: 0, starred: 0, folders: [], uncategorized: [{ id: 'paper:subscription:opaque', title: 'Standalone feed', url: 'https://example.test/feed', siteUrl: '', iconUrl: '', categories: [], unread: 0, broken: false, lastCheckedAt: null, lastErrorAt: null, lastPublishedAt: null }] }
    vi.mocked(api.navigation).mockResolvedValue(navigation)
    vi.mocked(api.organization).mockResolvedValue({ backend: 'standalone', capabilities: LOCAL_ORGANIZATION_CAPABILITIES, revision: 0, navigation })
    await mount()
    const rows = [...container.querySelectorAll('.story-row')]
    await act(async () => { rows[0].dispatchEvent(new MouseEvent('contextmenu', { bubbles: true })) })
    expect(container.querySelector<HTMLButtonElement>('.entry-unsubscribe')!.disabled).toBe(false)
    await act(async () => { rows[1].dispatchEvent(new MouseEvent('contextmenu', { bubbles: true })) })
    expect(container.querySelector<HTMLButtonElement>('.entry-unsubscribe')!.disabled).toBe(true)
  })

  it('unsubscribes from an article source in a mixed folder after confirming, keeping the other feed and folder', async () => {
    vi.stubGlobal('matchMedia', vi.fn(() => ({ matches: false, addEventListener() {}, removeEventListener() {} })))
    history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&entry=3&pane=list&unread=0')
    initialPage = { items: ['1', '2', '3'].map(id => ({ ...post(id), feedId: id === '3' ? 'feed/keep' : 'feed/remove', feedTitle: id === '3' ? 'Keep this feed' : 'Unwanted feed' })), continuation: '' }
    vi.mocked(api.entry).mockResolvedValue({ entry: initialPage.items[2] })
    vi.mocked(api.removeFeed).mockResolvedValue({ ok: true })
    vi.mocked(api.navigation).mockResolvedValue({ unread: 0, starred: 0, uncategorized: [], folders: [{ id: 'instagram', title: 'Instagram', unread: 0, feeds: initialPage.items.map(entry => ({ id: entry.feedId, title: entry.feedTitle, url: entry.feedUrl, siteUrl: '', iconUrl: '', categories: ['Instagram'], unread: 0, broken: false, lastCheckedAt: null, lastErrorAt: null, lastPublishedAt: null })) }] })
    await mount()
    const rows = [...container.querySelectorAll('.story-row')]
    await act(async () => { rows[0].dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, clientX: 300, clientY: 200 })) })
    const remove = container.querySelector<HTMLButtonElement>('.entry-unsubscribe')!
    expect(remove.textContent).toContain('Unsubscribe from feed')
    expect(remove.textContent).toContain('Unwanted feed')
    await act(async () => { remove.click() })
    expect(api.removeFeed).not.toHaveBeenCalled()
    expect(remove.textContent).toContain('Confirm unsubscribe')
    await act(async () => { remove.click() })
    expect(api.removeFeed).toHaveBeenCalledWith('feed/remove')
    expect([...container.querySelectorAll('.story-row h2')].map(node => node.textContent)).toEqual(['Post 3'])
    expect(history.state.stream.id).toBe('instagram')
    expect(history.state.selectedId).toBe('3')
    expect(container.textContent).toContain('Unwanted feed unsubscribed')
    expect(api.editState).not.toHaveBeenCalled()
  })

  it('resets article unsubscribe confirmation when the context target changes and preserves items on failure', async () => {
    history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&entry=1&pane=list&unread=0')
    initialPage = { items: ['1', '2'].map(id => ({ ...post(id), feedId: `feed/${id}`, feedTitle: `Feed ${id}` })), continuation: '' }
    vi.mocked(api.entry).mockResolvedValue({ entry: initialPage.items[0] })
    vi.mocked(api.removeFeed).mockRejectedValue(new Error('Could not unsubscribe'))
    vi.mocked(api.navigation).mockResolvedValue({ unread: 0, starred: 0, uncategorized: [], folders: [{ id: 'instagram', title: 'Instagram', unread: 0, feeds: initialPage.items.map(entry => ({ id: entry.feedId, title: entry.feedTitle, url: entry.feedUrl, siteUrl: '', iconUrl: '', categories: ['Instagram'], unread: 0, broken: false, lastCheckedAt: null, lastErrorAt: null, lastPublishedAt: null })) }] })
    await mount()
    const rows = [...container.querySelectorAll('.story-row')]
    await act(async () => { rows[0].dispatchEvent(new MouseEvent('contextmenu', { bubbles: true })) })
    await act(async () => { container.querySelector<HTMLButtonElement>('.entry-unsubscribe')!.click() })
    await act(async () => { rows[1].dispatchEvent(new MouseEvent('contextmenu', { bubbles: true })) })
    expect(container.querySelector('.entry-unsubscribe')!.textContent).toContain('Unsubscribe from feed')
    expect(container.querySelector('.entry-unsubscribe')!.textContent).toContain('Feed 2')
    await act(async () => { container.querySelector<HTMLButtonElement>('.entry-unsubscribe')!.click() })
    expect(api.removeFeed).not.toHaveBeenCalled()
    await act(async () => { container.querySelector<HTMLButtonElement>('.entry-unsubscribe')!.click() })
    expect(api.removeFeed).toHaveBeenCalledWith('feed/2')
    expect(container.querySelectorAll('.story-row')).toHaveLength(2)
    expect(container.textContent).toContain('Could not unsubscribe')
  })

  it('loads the saved server order and leaves it unchanged when saving fails', async () => {
    initialPage.order = 'oldest'
    await mount()
    const select = container.querySelector<HTMLSelectElement>('[aria-label="Article order"]')!
    expect(select.value).toBe('oldest')
    vi.mocked(api.setStreamOrder).mockRejectedValue(new Error('Could not save order'))
    await act(async () => { select.value = 'newest'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    expect(select.value).toBe('oldest')
    expect(container.textContent).toContain('Could not save order')
  })

  it.each(['above', 'below'] as const)('marks %s without unmounting the list, and preserves it on undo', async direction => {
    history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&entry=3&pane=list&unread=1')
    initialPage = { items: ['1', '2', '3', '4', '5'].map(id => ({ ...post(id), read: id === '3' })), continuation: '' }
    const original = initialPage
    vi.mocked(api.entry).mockResolvedValue({ entry: initialPage.items[2] })
    await mount()
    vi.mocked(api.entry).mockClear()
    const list = container.querySelector<HTMLElement>('.story-list')!
    list.scrollTop = 200
    const rows = [...list.querySelectorAll('.story-row')]
    // Model a surviving visible row at a stable viewport position.
    rows.forEach(node => vi.spyOn(node, 'getBoundingClientRect').mockReturnValue({ top: 10, bottom: 110 } as DOMRect))
    let resolve!: (value: { ok: boolean; count: number; ids: string[]; undoToken: string }) => void
    vi.mocked(api.markRelativeRead).mockImplementation(() => new Promise(r => { resolve = r }))
    await act(async () => { rows[2].dispatchEvent(new MouseEvent('contextmenu', { bubbles: true })) })
    const button = [...container.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')].find(b => b.textContent?.includes(`Mark all ${direction}`))!
    await act(async () => { button.click() })
    expect(list.querySelectorAll('.story-row')).toHaveLength(5)
    expect(vi.mocked(api.entries)).toHaveBeenCalledTimes(1)
    initialPage = { items: original.items.filter(e => direction === 'above' ? ['4', '5'].includes(e.id) : ['1', '2'].includes(e.id)), continuation: '' }
    const survivor = direction === 'above' ? rows[3] : rows[0]
    await act(async () => { resolve({ ok: true, count: 2, ids: direction === 'above' ? ['1', '2'] : ['4', '5'], undoToken: 'undo-test' }) })
    expect(list.contains(survivor)).toBe(true)
    expect(list.querySelectorAll('.story-row')).toHaveLength(3)
    expect([...list.querySelectorAll('.story-row h2')].map(node => node.textContent)).toEqual(direction === 'above' ? ['Post 3', 'Post 4', 'Post 5'] : ['Post 1', 'Post 2', 'Post 3'])
    expect(api.entry).not.toHaveBeenCalled()
    expect(list.scrollTop).toBe(200)
    expect(api.markRelativeRead).toHaveBeenCalledWith(expect.objectContaining({ id: 'instagram' }), '3', direction, true, '', 'newest', { after: '', before: '' })
    initialPage = original
    vi.mocked(api.undo).mockResolvedValue({ ok: true, count: 2 })
    await act(async () => { [...container.querySelectorAll<HTMLButtonElement>('button')].find(b => b.textContent === 'Undo')!.click() })
    expect(list.contains(survivor)).toBe(true)
    expect(list.querySelectorAll('.story-row')).toHaveLength(5)
    expect(list.scrollTop).toBe(200)
  })

  it('does not reload or move the list when nothing above needs marking', async () => {
    await mount()
    const list = container.querySelector<HTMLElement>('.story-list')!
    list.scrollTop = 140
    const row = list.querySelector('.story-row')!
    vi.mocked(api.markRelativeRead).mockResolvedValue({ ok: true, count: 0, ids: [] })
    await act(async () => { row.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true })) })
    await act(async () => { [...container.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')].find(b => b.textContent?.includes('Mark all above'))!.click() })
    expect(api.entries).toHaveBeenCalledTimes(1)
    expect(list.contains(row)).toBe(true)
    expect(list.scrollTop).toBe(140)
  })

  it('switches from a video or final link without using document transitions or waiting for frames', async () => {
    await mount()
    const video = container.querySelector('video')
    await edge('video', false, false)
    expect(container.querySelector('video')).toBe(video)
    await act(async () => { video!.dispatchEvent(new Event('touchend', { bubbles: true })) })
    expect(history.state.selectedId).toBe('b')
    expect(container.querySelector('.article-document')?.className).toBe('article-document')
    expect(HTMLElement.prototype.scrollTo).toHaveBeenLastCalledWith({ top: 96, behavior: 'instant' })
    expect(document.startViewTransition).not.toHaveBeenCalled()
    await edge('a')
    expect(history.state.selectedId).toBe('c')
    expect(vi.mocked(api.entries).mock.calls.filter(([target]) => target.id === 'tech')).toHaveLength(1)
  })

  it('does not switch after touch cancellation', async () => {
    await mount()
    await edge('video', true)
    expect(history.state.selectedId).toBe('a')
  })

  it('updates edge progress without rerendering the main app or replacing media', async () => {
    await mount()
    await edge('video', false, false)
    const video = container.querySelector('video')
    const scroll = container.querySelector<HTMLElement>('.article-scroll')!
    // The scroll handler checks the mobile breakpoint once. App rendering
    // would make extra matchMedia calls for theme and layout state.
    vi.mocked(window.matchMedia).mockClear()
    for (let top = 120; top < 160; top += 5) {
      await act(async () => { scroll.scrollTop = top; scroll.dispatchEvent(new Event('scroll', { bubbles: true })) })
    }
    expect(window.matchMedia).toHaveBeenCalledTimes(8)
    expect(container.querySelector('video')).toBe(video)
  })

  it('times out a paginated load, ignores its late response, and can retry', async () => {
    initialPage = { items: [post('a')], continuation: 'page2' }
    await mount()
    let resolve!: (page: EntryPage) => void
    vi.mocked(api.entries).mockImplementationOnce(() => new Promise(done => { resolve = done }))
    await edge()
    await act(async () => { await vi.advanceTimersByTimeAsync(10_000) })
    expect(container.textContent).toContain('too long')
    expect(container.querySelector('.article-navigation-status')).toBeNull()
    await act(async () => { resolve({ items: [post('late')], continuation: '' }) })
    expect(history.state.selectedId).toBe('a')
    expect(container.textContent).not.toContain('Post late')
    vi.mocked(api.entries).mockResolvedValueOnce({ items: [post('b')], continuation: '' })
    await edge()
    expect(history.state.selectedId).toBe('b')
  })

  it('also switches backwards without blocking on frames', async () => {
    await mount()
    await edge()
    const scroll = container.querySelector<HTMLElement>('.article-scroll')!
    await act(async () => { scroll.scrollTop = 20; scroll.dispatchEvent(new Event('scroll', { bubbles: true })) })
    expect(container.querySelector('.article-edge-zone.previous')?.textContent).toContain('Release to open')
    await act(async () => { scroll.querySelector('img')!.dispatchEvent(new Event('touchend', { bubbles: true })) })
    expect(history.state.selectedId).toBe('a')
    expect(container.querySelector('.article-document')?.className).toBe('article-document')
  })

  it('keeps the old post usable while loading and ignores a result after Back', async () => {
    initialPage = { items: [post('a')], continuation: '' }
    await mount()
    let resolve!: (page: EntryPage) => void
    vi.mocked(api.entries).mockImplementation(() => new Promise(done => { resolve = done }))
    await edge()
    expect(container.querySelector('.article-navigation-status')?.textContent).toContain('Loading')
    expect(container.querySelector('video')).not.toBeNull()
    expect(container.querySelector('.article-transition-next-in')).toBeNull()
    await act(async () => { (container.querySelector('[aria-label="Back to stories"]') as HTMLButtonElement).click() })
    await act(async () => { resolve({ items: [post('c')], continuation: '' }) })
    expect(history.state.selectedId).not.toBe('c')
    expect(container.querySelector('.article-navigation-status')).toBeNull()
  })

  it('keeps a newer selection when a slow feed response arrives after cancellation', async () => {
    await mount()
    await click(container.querySelector('.article-options button:nth-child(2)'))
    expect(history.state.selectedId).toBe('b')
    let resolve!: (page: EntryPage) => void
    vi.mocked(api.entries).mockImplementationOnce(() => new Promise(done => { resolve = done }))
    await edge()
    const video = container.querySelector('video')
    await edge()
    expect(container.querySelector('video')).toBe(video)
    expect(vi.mocked(api.entries).mock.calls.filter(([target]) => target.id === 'tech')).toHaveLength(1)
    await click(container.querySelector('.mobile-tabs button:nth-child(2)'))
    await click(container.querySelector('.story-row'))
    expect(history.state.selectedId).toBe('a')
    await act(async () => { resolve({ items: [post('late')], continuation: '' }) })
    expect(history.state.selectedId).toBe('a')
    expect(container.textContent).not.toContain('Post late')
  })

  it('settles cancelled gestures without smooth scrolling when reduced motion is requested', async () => {
    vi.stubGlobal('matchMedia', vi.fn((query: string) => ({ matches: query.includes('max-width') || query.includes('prefers-reduced-motion'), addEventListener() {}, removeEventListener() {} })))
    await mount()
    await edge('video', true)
    expect(HTMLElement.prototype.scrollTo).toHaveBeenLastCalledWith({ top: 96, behavior: 'instant' })
    expect(history.state.selectedId).toBe('a')
  })

  it('recovers from a failed folder load and allows the next swipe', async () => {
    initialPage = { items: [post('a')], continuation: '' }
    await mount()
    vi.mocked(api.entries).mockRejectedValueOnce(new Error('Offline'))
    await edge()
    expect(container.textContent).toContain('Offline')
    expect(history.state.selectedId).toBe('a')
    expect(container.querySelector('.article-navigation-status')).toBeNull()
    await edge()
    expect(history.state.selectedId).toBe('c')
  })
})

const feed = (id: string, unread: number): Feed => ({
  id, title: id, unread, url: 'https://example.com/feed', siteUrl: 'https://example.com',
  iconUrl: '', categories: [], lastPublishedAt: null, lastCheckedAt: null, lastErrorAt: null, broken: false,
})

async function click(element: Element | null) {
  expect(element).not.toBeNull()
  await act(async () => { (element as HTMLElement).click() })
  await act(async () => { await vi.advanceTimersByTimeAsync(0) })
}

describe('Starred read filter', () => {
  it.each([true, false])('replaces unread articles when opening Starred, mobile=%s', async mobile => {
    vi.stubGlobal('matchMedia', vi.fn((query: string) => ({ matches: mobile && query.includes('max-width'), addEventListener() {}, removeEventListener() {} })))
    history.replaceState(null, '', '/')
    const stars = [
      { ...post('read-star'), starred: true, read: true },
      { ...post('unread-star'), starred: true, read: false },
    ]
    vi.mocked(api.entries).mockImplementation(async target => ({
      items: target.kind === 'starred' ? stars : [{ ...post('unread-item'), read: false }], continuation: '',
    }))
    await mount()
    expect(container.querySelector('.story-row h2')?.textContent).toBe('Post unread-item')
    const star = [...container.querySelectorAll('.source-row')].find(row => row.querySelector('.source-label')?.textContent === 'Starred')!
    await click(star)
    expect(container.querySelector('.stream-title h1')?.textContent).toBe('Starred')
    expect(vi.mocked(api.entries).mock.lastCall?.[0].kind).toBe('starred')
    expect(vi.mocked(api.entries).mock.lastCall?.[1]).toBe(false)
    expect([...container.querySelectorAll('.story-row h2')].map(row => row.textContent)).toEqual(['Post read-star', 'Post unread-star'])
  })

  it('replaces the previous list when sync finishes during Starred loading', async () => {
    const events = new Map<string, EventListener>()
    vi.stubGlobal('EventSource', class {
      addEventListener(name: string, listener: EventListener) { events.set(name, listener) }
      removeEventListener() {}
      close() {}
    })
    history.replaceState(null, '', '/')
    const stars: EntryPage = { items: [
      { ...post('read-star'), starred: true, read: true },
      { ...post('unread-star'), starred: true, read: false },
    ], continuation: '' }
    let resolveStarred!: (page: EntryPage) => void
    let starredRequests = 0
    vi.mocked(api.entries).mockImplementation(async target => {
      if (target.kind !== 'starred') return { items: [{ ...post('unread-item'), read: false }], continuation: '' }
      if (++starredRequests === 1) return new Promise<EntryPage>(resolve => { resolveStarred = resolve })
      return stars
    })
    await mount()
    const star = [...container.querySelectorAll('.source-row')].find(row => row.querySelector('.source-label')?.textContent === 'Starred')!
    await click(star)
    await act(async () => { events.get('sync')!(new Event('sync')) })
    expect(container.querySelector('.stream-title h1')?.textContent).toBe('Starred')
    expect([...container.querySelectorAll('.story-row h2')].map(row => row.textContent)).toEqual(['Post read-star', 'Post unread-star'])
    await act(async () => { resolveStarred({ items: [{ ...post('stale-star'), starred: true }], continuation: '' }) })
    expect([...container.querySelectorAll('.story-row h2')].map(row => row.textContent)).toEqual(['Post read-star', 'Post unread-star'])
  })

  it.each([true, false])('shows read and unread stars and preserves the library filter, mobile=%s', async mobile => {
    vi.stubGlobal('matchMedia', vi.fn((query: string) => ({ matches: mobile && query.includes('max-width'), addEventListener() {}, removeEventListener() {} })))
    history.replaceState(null, '', '/?kind=starred&id=starred&title=Starred&pane=list&unread=1')
    vi.mocked(api.entries).mockResolvedValue({ items: [
      { ...post('read-star'), starred: true, read: true },
      { ...post('unread-star'), starred: true, read: false },
    ], continuation: '' })
    vi.mocked(api.markStreamRead).mockResolvedValue({ ok: true, count: 1 })
    await mount()
    expect(vi.mocked(api.entries).mock.lastCall?.[1]).toBe(false)
    expect(container.querySelectorAll('.story-row')).toHaveLength(2)
    expect(container.querySelector('.story-filter-label')?.textContent).toBe('All')
    expect(container.querySelector('.story-pane [aria-label="Article filter"]')).toBeNull()
    await click(container.querySelector('[aria-label="Mark stream read"]'))
    expect(container.querySelectorAll('.story-row')).toHaveLength(2)
    const all = [...container.querySelectorAll('.source-row')].find(row => row.querySelector('.source-label')?.textContent === 'All articles')!
    await click(all)
    expect(vi.mocked(api.entries).mock.lastCall?.[0].kind).toBe('all')
    expect(vi.mocked(api.entries).mock.lastCall?.[1]).toBe(true)
  })
})

describe('AI-edited headlines', () => {
  it('shows the display title while retaining the original in an accessible disclosure', async () => {
    initialPage = { items: [{ ...post('a'), kind: 'article', title: 'This mystery app changed everything', displayTitle: 'AntennaPod improved my podcast playback' }], continuation: '' }
    await mount()
    expect(container.querySelector('.story-row h2')?.textContent).toBe('AntennaPod improved my podcast playback')
    expect(container.querySelector('.story-row h2')?.getAttribute('title')).toContain('This mystery app changed everything')
    expect(container.querySelector('.article-header h1')?.textContent).toBe('AntennaPod improved my podcast playback')
    expect(container.querySelector('.original-headline summary')?.textContent).toContain('Original headline')
    expect(container.querySelector('.original-headline p')?.textContent).toBe('This mystery app changed everything')
  })
})

describe('Sources read filter', () => {
  it('puts the mobile toggle in the fixed Library header and filters folders, feeds, and Uncategorized together', async () => {
    history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&pane=sources&unread=1')
    vi.mocked(api.navigation).mockResolvedValue({ unread: 1, starred: 0, uncategorized: [feed('Unfiled read', 0)], folders: [
      { id: 'instagram', title: 'Instagram', unread: 1, feeds: [feed('Unread feed', 1), feed('Read feed', 0)] },
      { id: 'tech', title: 'Tech', unread: 0, feeds: [feed('Quiet feed', 0)] },
    ] })
    await mount()
    expect(container.querySelectorAll('[aria-label="Article filter"]')).toHaveLength(1)
    const heading = container.querySelector('.sidebar-heading')!
    expect(heading.children[0].textContent).toBe('Library')
    expect(heading.children[1].className).toBe('source-filter')
    expect(heading.children[2].getAttribute('aria-label')).toBe('Settings')
    expect(container.querySelector('.organization-header [aria-label="Add feed or folder"]')).not.toBeNull()
    expect(container.querySelector('.source-nav .source-filter')).toBeNull()
    expect(container.querySelector('.source-filter [aria-pressed="true"]')?.textContent).toBe('Unread')
    expect(container.querySelector('.story-pane [aria-label="Article filter"]')).toBeNull()
    expect(container.querySelector('.story-filter-label')?.textContent).toBe('Unread')
    expect(container.querySelector('.source-nav')?.textContent).not.toContain('Tech')
    expect(container.querySelector('.source-nav')?.textContent).not.toContain('Uncategorized')
    await click(container.querySelector('.folder-expand'))
    expect(container.querySelector('.feed-list')?.textContent).toContain('Unread feed')
    expect(container.querySelector('.feed-list')?.textContent).not.toContain('Read feed')
    await click(container.querySelector('.source-filter button:last-child'))
    expect(container.querySelector('.source-nav')?.textContent).toContain('Tech')
    expect(container.querySelector('.source-nav')?.textContent).toContain('Uncategorized')
    expect(container.querySelector('.feed-list')?.textContent).toContain('Read feed')
    expect(container.querySelector('.story-filter-label')?.textContent).toBe('All')
    expect(vi.mocked(api.entries).mock.lastCall?.[1]).toBe(false)
    expect(container.querySelector('[data-mobile-pane]')?.getAttribute('data-mobile-pane')).toBe('sources')
    await click(container.querySelector('.source-filter button:first-child'))
    expect(vi.mocked(api.entries).mock.lastCall?.[1]).toBe(true)
    expect(container.querySelector('.source-nav')?.textContent).not.toContain('Tech')
  })

  it('offers Show all feeds when caught up without closing the last article', async () => {
    history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&entry=a&pane=article&unread=1')
    initialPage = { items: [{ ...post('a'), read: false }], continuation: '' }
    vi.mocked(api.entry).mockResolvedValue({ entry: initialPage.items[0] })
    vi.mocked(api.navigation).mockResolvedValueOnce({ unread: 1, starred: 0, uncategorized: [], folders: [
      { id: 'instagram', title: 'Instagram', unread: 1, feeds: [feed('Last feed', 1)] },
    ] })
    vi.mocked(api.editState).mockResolvedValue({ ok: true })
    await mount()
    await click(container.querySelector('[aria-label="Mark read"]'))
    expect(history.state.selectedId).toBe('a')
    expect(location.pathname).toMatch(/\/a\/\d+$/)
    expect(location.search).not.toContain('pane=article')
    expect(container.querySelector('.article-document')).not.toBeNull()
    expect(container.querySelector('.source-nav .folder')).toBeNull()
    expect(container.querySelector('.sources-empty')?.textContent).toContain('All caught up')
    await click(container.querySelector('.mobile-tabs button:first-child'))
    await click(container.querySelector('.sources-empty button'))
    expect(container.querySelectorAll('.source-nav .folder')).toHaveLength(2)
    expect(container.querySelector('.sources-empty')).toBeNull()
    expect(container.querySelector('[data-mobile-pane]')?.getAttribute('data-mobile-pane')).toBe('sources')
  })

  it('leaves the desktop toggle in Stories', async () => {
    vi.stubGlobal('matchMedia', vi.fn(() => ({ matches: false, addEventListener() {}, removeEventListener() {} })))
    await mount()
    expect(container.querySelector('.source-filter')).toBeNull()
    expect(container.querySelector('.story-filter-label')).toBeNull()
    expect(container.querySelector('.story-pane [aria-label="Article filter"]')).not.toBeNull()
    expect(container.querySelectorAll('.source-nav .folder')).toHaveLength(2)
    await click(container.querySelector('.story-pane [aria-label="Article filter"] button:first-child'))
    expect(container.querySelector('.source-nav .folder')).toBeNull()
    expect(container.querySelector('.sources-empty')).toBeNull()
  })
})


describe('reader workflow improvements', () => {
  it('debounces typing and aborts a search when a newer query is committed', async () => {
    await mount()
    const pending = Promise.withResolvers<EntryPage>()
    vi.mocked(api.entries).mockImplementationOnce(() => pending.promise)
      .mockResolvedValueOnce({ items: [post('new-result')], continuation: '' })
    const input = container.querySelector<HTMLInputElement>('[aria-label="Search articles"]')!
    const type = (value: string) => act(async () => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
      input.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await type('first')
    await act(async () => { await vi.advanceTimersByTimeAsync(250) })
    expect(api.entries).toHaveBeenCalledTimes(1)
    await act(async () => { await vi.advanceTimersByTimeAsync(20) })
    await act(async () => { await vi.advanceTimersByTimeAsync(0) })
    const first = vi.mocked(api.entries).mock.lastCall!
    expect(first[2]).toBe('first')
    expect(first[4]?.aborted).toBe(false)
    await type('second')
    await act(async () => { await vi.advanceTimersByTimeAsync(270) })
    await act(async () => { await vi.advanceTimersByTimeAsync(0) })
    expect(first[4]?.aborted).toBe(true)
    await act(async () => pending.resolve({ items: [post('stale-result')], continuation: '' }))
    expect(container.querySelector('.story-list-content')?.textContent).toContain('Post new-result')
    expect(container.querySelector('.story-list-content')?.textContent).not.toContain('Post stale-result')
  })

  it('searches the archive and previews the search scope without marking the old folder read', async () => {
    history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&pane=stories&unread=1&q=design')
    vi.mocked(api.entries).mockResolvedValue(initialPage)
    vi.mocked(api.previewRead).mockResolvedValue({ token: 'reviewed', count: 2 })
    await mount()
    await act(async () => { await vi.advanceTimersByTimeAsync(300) })
    expect(api.entries).toHaveBeenCalledWith(expect.objectContaining({ kind: 'all' }), false, 'design', '', expect.any(AbortSignal), { after: '', before: '' }, false)
    await click(container.querySelector('[aria-label="Mark search results read"]'))
    expect(api.previewRead).toHaveBeenCalledWith(expect.objectContaining({ kind: 'all' }), 'design', '', '')
    expect(api.markStreamRead).not.toHaveBeenCalled()
    expect(container.querySelector('[role="dialog"]')?.textContent).toContain('2 unread articles')
  })

  it('sends the selected search result snapshot when marking below', async () => {
    history.replaceState(null, '', '/?q=is%3Aunread&pane=stories')
    const item = { ...post('anchor'), searchSnapshot: 'original-page' }
    vi.mocked(api.entries).mockResolvedValue({ items: [item], continuation: '' })
    vi.mocked(api.markRelativeRead).mockResolvedValue({ ok: true, count: 0, ids: [] })
    await mount()
    await act(async () => { await vi.advanceTimersByTimeAsync(300) })
    const row = container.querySelector('.story-row')!
    await act(async () => { row.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true })) })
    await click([...container.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')].find(button => button.textContent?.includes('Mark all below'))!)
    expect(api.markRelativeRead).toHaveBeenCalledWith(expect.objectContaining({ kind: 'all' }), item.id, 'below', false, 'is:unread',
      'newest', { after: '', before: '', snapshot: item.searchSnapshot, displayedIds: [item.id] })
  })

  it('sends the refreshed row order when an unseen result moves above a second-page anchor', async () => {
    history.replaceState(null, '', '/?q=is%3Aunread&pane=stories')
    const events = new Map<string, EventListener>()
    vi.stubGlobal('EventSource', class {
      addEventListener(name: string, listener: EventListener) { events.set(name, listener) }
      removeEventListener() {}
      close() {}
    })
    let intersect: () => void
    vi.stubGlobal('IntersectionObserver', class {
      constructor(callback: (records: { isIntersecting: boolean }[]) => void) {
        intersect = () => callback([{ isIntersecting: true }])
      }
      observe() {}
      disconnect() {}
    })
    const item = (id: string, searchSnapshot = 'old') => ({ ...post(id), read: false, searchSnapshot })
    vi.mocked(api.entries)
      .mockResolvedValueOnce({ items: [item('first')], continuation: 'second-page' })
      .mockResolvedValueOnce({ items: [item('anchor')], continuation: 'third-page' })
      .mockResolvedValueOnce({ items: [item('moved', 'new')], continuation: 'refreshed-page' })
    vi.mocked(api.markRelativeRead).mockResolvedValue({ ok: true, count: 0, ids: [] })
    await mount()
    await act(async () => { await vi.advanceTimersByTimeAsync(300) })
    await act(async () => intersect())
    await act(async () => { container.querySelectorAll('.story-row')[1].dispatchEvent(new MouseEvent('contextmenu', { bubbles: true })) })
    await act(async () => { events.get('sync')!(new Event('sync')) })
    expect([...container.querySelectorAll('.story-row h2')].map(node => node.textContent)).toEqual(['Post moved', 'Post first', 'Post anchor'])
    await click([...container.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')].find(button => button.textContent?.includes('Mark all below'))!)
    expect(api.markRelativeRead).toHaveBeenCalledWith(expect.anything(), 'anchor', 'below', false, 'is:unread', 'newest',
      { after: '', before: '', snapshot: 'old', displayedIds: ['moved', 'first', 'anchor'] })
  })

  it('shows the full-text capacity error with a retry button and keeps the feed content', async () => {
    initialPage = { items: [{ ...post('a'), kind: 'article', contentHtml: '<p>Original feed version.</p>' }], continuation: '' }
    const message = 'Paper is fetching too many full articles. Try again shortly.'
    vi.mocked(api.fullText).mockRejectedValue(new Error(message))
    await mount()
    await click(container.querySelector('[aria-label="Fetch full article"]'))
    expect(container.querySelector('.article-error')?.textContent).toContain(message)
    expect(container.querySelector('.article-document')?.textContent).toContain('Original feed version')
    const retry = [...container.querySelectorAll<HTMLButtonElement>('button')].find(button => button.textContent === 'Retry full article')!
    expect(retry.disabled).toBe(false)
    vi.mocked(api.fullText).mockResolvedValue({ url: initialPage.items[0].url, title: 'Expanded', byline: '', contentHtml: '<p>Full article version.</p>', excerpt: 'Full', readingMinutes: 3, fetchedAt: '', cached: false })
    await click(retry)
    expect(container.querySelector('.article-error')).toBeNull()
    expect(container.querySelector('.article-document')?.textContent).toContain('Full article version')
  })

  it('switches full and feed content without reverting a star made while reading', async () => {
    initialPage = { items: [{ ...post('a'), kind: 'article', contentHtml: '<p>Original feed version.</p>' }], continuation: '' }
    vi.mocked(api.fullText).mockResolvedValue({ url: initialPage.items[0].url, title: 'Expanded', byline: '', contentHtml: '<p>Full article version.</p>', excerpt: 'Full', readingMinutes: 3, fetchedAt: '', cached: false })
    vi.mocked(api.editState).mockResolvedValue({ ok: true })
    await mount()
    await click(container.querySelector('[aria-label="Fetch full article"]'))
    expect(container.querySelector('.article-document')?.textContent).toContain('Full article version')
    await click(container.querySelector('[aria-label="Star article"]'))
    await click([...container.querySelectorAll('button')].find(button => button.textContent === 'Show feed version')!)
    expect(container.querySelector('.article-document')?.textContent).toContain('Original feed version')
    expect(container.querySelector('[aria-label="Fetch full article"]')).not.toBeNull()
    expect(container.querySelector('[aria-label="Remove star"]')).not.toBeNull()
    await click(container.querySelector('[aria-label="Fetch full article"]'))
    expect(container.querySelector('.article-document')?.textContent).toContain('Full article version')
    expect(container.querySelector('[aria-label="Remove star"]')).not.toBeNull()
    expect(api.fullText).toHaveBeenCalledTimes(1)
  })

  it('keeps a failed automatic read action visible without retrying it every second', async () => {
    const focus = vi.spyOn(document, 'hasFocus').mockReturnValue(true)
    const visibility = vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
    initialPage = { items: [{ ...post('a'), read: false }], continuation: '' }
    vi.mocked(api.editState).mockRejectedValue(new Error('FreshRSS is unavailable'))
    try {
      await mount()
      await act(async () => { await vi.advanceTimersByTimeAsync(1200) })
      await act(async () => { await vi.advanceTimersByTimeAsync(6000) })
      expect(api.editState).toHaveBeenCalledTimes(1)
      expect(container.querySelector('.article-error')?.textContent).toContain('FreshRSS is unavailable')
      expect(container.querySelector('.article-error')?.textContent).toContain('Retry change')
    } finally { focus.mockRestore(); visibility.mockRestore() }
  })
})


describe('saved reading navigation', () => {
  it.each([['Continue reading', 'recent'], ['Offline articles', 'offline']])('opens %s from Sources and returns to the stream', async (label, mode) => {
    vi.mocked(api.recentReading).mockResolvedValue([post('saved')])
    vi.mocked(offlineArticles).mockResolvedValue([post('saved')])
    await mount()
    const button = [...container.querySelectorAll<HTMLButtonElement>('.source-nav button')].find(item => item.textContent === label)!
    await click(button)
    expect(container.querySelector('.stream-title h1')?.textContent).toBe(label)
    expect(container.querySelector('[data-mobile-pane]')?.getAttribute('data-mobile-pane')).toBe('stories')
    expect(container.querySelector('.article-document')).toBeNull()
    expect(container.querySelector('.story-row')?.textContent).toContain('Post saved')
    expect(history.state.library).toBe(mode)
    expect(mode === 'recent' ? api.recentReading : offlineArticles).toHaveBeenCalled()
    await click([...container.querySelectorAll<HTMLButtonElement>('.source-nav button')].find(item => item.textContent?.startsWith('All articles'))!)
    expect(container.querySelector('.stream-title h1')?.textContent).toBe('All articles')
    expect(history.state.library).not.toBe(mode)
  })
})

describe('organization keeps the reading session', () => {
  it.each(['all', 'unread', 'later-page'])('retains the %s reading session while renaming its folder', async mode => {
    const { LOCAL_ORGANIZATION_CAPABILITIES } = await import('../src/server/organization')
    const navigation = { unread: 1, starred: 0, uncategorized: [], folders: [{ id: 'instagram', title: 'Instagram', unread: 1, feeds: [feed('a', 1)] }] }
    vi.mocked(api.organization).mockResolvedValue({ backend: 'standalone', revision: 1, capabilities: LOCAL_ORGANIZATION_CAPABILITIES, navigation })
    if (mode === 'unread') {
      history.replaceState(null, '', '/?kind=category&id=instagram&title=Instagram&entry=a&pane=article&unread=1')
      initialPage = { items: [{ ...post('b'), read: false }], continuation: '' }
    } else if (mode === 'later-page') {
      initialPage = { items: [post('a')], continuation: 'page2' }
    }
    await mount()
    if (mode === 'later-page') {
      vi.mocked(api.entries).mockResolvedValueOnce({ items: [post('b')], continuation: '' })
      await edge()
      vi.mocked(api.entry).mockResolvedValue({ entry: post('b') })
    }
    const video = container.querySelector('video')!
    expect(video).not.toBeNull()
    video.currentTime = 12
    const entryRequests = vi.mocked(api.entries).mock.calls.length
    const missingEntryRequests = vi.mocked(api.entry).mock.calls.length
    const rows = [...container.querySelectorAll('.story-row')]
    const historyLength = history.length
    const originalEntry = history.state.selectedId
    await act(async () => container.querySelector<HTMLButtonElement>('button[aria-label="Edit feeds"]')!.click())
    const options = container.querySelector<HTMLButtonElement>('button[aria-label="Options for Instagram"]')!
    await act(async () => { options.focus(); options.click() })
    await act(async () => { [...document.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')].find(item => item.textContent === 'Rename folder')!.click() })
    const form = document.querySelector<HTMLFormElement>('[role="dialog"] form')!
    await act(async () => {
      const input = form.querySelector('input')!
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, 'Photos')
      input.dispatchEvent(new Event('input', { bubbles: true }))
    })
    vi.mocked(api.organize).mockResolvedValue({ results: [{ index: 0, status: 'applied', changed: true }], snapshot: { backend: 'standalone', revision: 2, capabilities: LOCAL_ORGANIZATION_CAPABILITIES, navigation: { ...navigation, folders: [{ ...navigation.folders[0], title: 'Photos' }] } } })
    await act(async () => { form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })) })
    await act(async () => { await vi.advanceTimersByTimeAsync(0) })
    expect(history.state.selectedId).toBe(originalEntry)
    expect(history.state.stream.title).toBe('Photos')
    expect(history.length).toBe(historyLength)
    expect(container.querySelector('.social-author')?.textContent).toContain(`Instagram ${mode === 'later-page' ? 'b' : 'a'}`)
    expect(api.entries).toHaveBeenCalledTimes(entryRequests)
    expect(api.entry).toHaveBeenCalledTimes(missingEntryRequests)
    expect(container.querySelector('video')).toBe(video)
    expect(video.currentTime).toBe(12)
    expect([...container.querySelectorAll('.story-row')]).toEqual(rows)
    expect(document.activeElement?.getAttribute('aria-label')).toBe('Options for Photos')
  })
})


it('shows a retention removal notice and finishes resolving the reader link', async () => {
  history.replaceState(null, '', '/a/999999')
  const notice = 'This article was removed by your retention settings on 2026-11-14.'
  vi.mocked(api.entryByNumber).mockRejectedValue(new ApiError(notice, 410, 'removed_by_retention'))
  await mount()
  expect(container.textContent).toContain(notice)
  expect(container.textContent).not.toContain('Article not found')
  expect(location.pathname).toBe('/')
})
