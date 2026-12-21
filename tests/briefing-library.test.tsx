// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { IDBFactory } from 'fake-indexeddb'
import { BriefingLibrary } from '../src/client/components/BriefingLibrary'
import { api } from '../src/client/api'
import { signOut } from '../src/client/auth'
import { loadBriefingDetail, loadBriefingList, setOfflineLocked } from '../src/client/offline'
import { cachedAnnotations, saveAnnotation } from '../src/client/offlineQueue'
import type { Entry } from '../src/client/types'
import type { BriefingDetail, BriefingReadResult } from '../src/shared/briefings'

vi.mock('../src/client/api', () => ({
  api: { briefings: vi.fn(), briefing: vi.fn(), briefingFeedback: vi.fn(), markBriefingRead: vi.fn(), markAllBriefingsRead: vi.fn(), generateBriefing: vi.fn(), briefingGenerationStatus: vi.fn() },
  playback: { setLocked: vi.fn(), clear: vi.fn() },
}))
let root: Root, container: HTMLDivElement, detail: BriefingDetail
const changed = vi.fn(), open = vi.fn()
const readResult = (): BriefingReadResult => ({ sourceIds: ['one', 'two'], briefing: { ...detail, status: 'acknowledged', acknowledgedAt: '2026-11-14T09:00:00Z', unreadCount: 0,
  sources: detail.sources.map(source => ({ ...source, read: true })) } })
beforeEach(() => {
  Object.assign(globalThis, { IS_REACT_ACT_ENVIRONMENT: true })
  vi.stubGlobal('matchMedia', vi.fn(() => ({ matches: false })))
  detail = { id: 'briefing', kind: 'morning', subject: 'Paper morning | Synthetic library story', status: 'generated',
    windowStart: '2026-11-14T07:00:00Z', cutoff: '2026-11-14T08:00:00Z', createdAt: '2026-11-14T08:00:00Z',
    deliveredAt: null, acknowledgedAt: null, feedback: null, entryCount: 2, unreadCount: 2, missingCount: 0,
    sourceIds: ['one', 'two'], selection: { news: [{ headline: 'Synthetic library story', summary: 'The library opened a reading room.', entryIds: ['one', 'two'] }], worthNoticing: [], social: [] },
    sources: ['one', 'two'].map(id => ({ id, title: `Synthetic story ${id}`, url: `https://example.test/${id}`, feedTitle: 'Synthetic feed', author: '', read: false, kind: 'article', thumbnailUrl: '', text: '' })),
    html: '<script>throw new Error("Email HTML must not run")</script><iframe src="https://example.test"></iframe>', text: 'Email version' }
  vi.mocked(api.briefings).mockResolvedValue([detail])
  vi.mocked(api.briefing).mockResolvedValue(detail)
  vi.mocked(api.markBriefingRead).mockImplementation(async () => readResult())
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
})
afterEach(async () => { await act(async () => root.unmount()); container.remove(); vi.resetAllMocks(); vi.unstubAllGlobals() })
const button = (name: string, scope: ParentNode = container) => [...scope.querySelectorAll<HTMLButtonElement>('button')].find(item => item.textContent === name)!
const render = async (refreshKey = 0, extra: { unreadCount?: number; onMarkedAllRead?: () => void } = {}) => { await act(async () => root.render(<BriefingLibrary online generationAvailable={false} onGenerated={() => {}} onBack={() => {}} onOpenEntry={open} onMarkedRead={changed} refreshKey={refreshKey} {...extra} />)) }
const click = async (element: HTMLElement) => { await act(async () => element.click()) }

describe('briefing web flow', () => {
  it('pauses generation status checks in a hidden tab and refreshes the list on completion', async () => {
    vi.useFakeTimers()
    const visibility = vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
    const running = { status: 'running', kind: 'evening', startedAt: detail.createdAt, jobId: 'generation' } as const
    const onGenerated = vi.fn()
    const getStatus = vi.mocked(api.briefingGenerationStatus)
    getStatus.mockResolvedValueOnce({ status: 'idle' }).mockResolvedValue(running)
    vi.mocked(api.generateBriefing).mockResolvedValue(running)
    try {
      await act(async () => root.render(<BriefingLibrary online generationAvailable onGenerated={onGenerated} onBack={() => {}} onOpenEntry={open} onMarkedRead={changed} refreshKey={0} />))
      const select = container.querySelector('select')!
      await act(async () => { select.value = 'evening'; select.dispatchEvent(new Event('change', { bubbles: true })) })
      await click(button('Generate briefing'))
      expect(api.generateBriefing).toHaveBeenCalledWith('evening')
      expect(container.textContent).toContain('Generating evening briefing...')
      expect(button('Generate briefing').matches(':disabled')).toBe(true)
      expect(getStatus).toHaveBeenCalledTimes(2)
      visibility.mockReturnValue('hidden')
      await act(async () => {
        document.dispatchEvent(new Event('visibilitychange'))
        await vi.advanceTimersByTimeAsync(4000)
      })
      expect(getStatus).toHaveBeenCalledTimes(2)

      getStatus.mockResolvedValue({ ...running, status: 'completed', finishedAt: detail.createdAt, briefingId: detail.id })
      visibility.mockReturnValue('visible')
      await act(async () => {
        document.dispatchEvent(new Event('visibilitychange'))
        await vi.advanceTimersByTimeAsync(4000)
      })
      expect(getStatus).toHaveBeenCalledTimes(3)
      expect(api.briefings).toHaveBeenCalledTimes(2)
      expect(onGenerated).toHaveBeenCalledOnce()
      expect(container.textContent).toContain('Briefing ready.')
    } finally { visibility.mockRestore(); vi.useRealTimers() }
  })

  it('caches the list and opened editions, then purges them on sign-out even with a request in flight', async () => {
    vi.stubGlobal('indexedDB', new IDBFactory())
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ ok: true })))
    const { signal } = new AbortController()
    await loadBriefingList(true, signal)
    await loadBriefingDetail(detail.id, true, signal)
    const source = detail.sources[0]
    await saveAnnotation({ ...source, publishedAt: detail.createdAt } as Entry, { entryId: source.id, note: 'Offline note' })
    expect(await cachedAnnotations(source.id)).toMatchObject({ pending: 1 })
    expect(await loadBriefingList(false, signal)).toEqual([detail])
    expect(await loadBriefingDetail(detail.id, false, signal)).toEqual(detail)
    expect(await loadBriefingDetail('uncached', false, signal)).toBeUndefined()
    expect(api.briefings).toHaveBeenCalledTimes(1)
    expect(api.briefing).toHaveBeenCalledTimes(1)

    const pending = Promise.withResolvers<BriefingDetail>()
    vi.mocked(api.briefing).mockReturnValueOnce(pending.promise)
    const lateCopy = loadBriefingDetail('late', true, signal)
    try { await signOut() }
    finally {
      localStorage.clear()
      setOfflineLocked(false)
    }
    pending.resolve(detail)
    expect(await lateCopy).toBeUndefined()
    expect(await loadBriefingList(false, signal)).toEqual([])
    expect(await loadBriefingDetail(detail.id, false, signal)).toBeUndefined()
    expect(await loadBriefingDetail('late', false, signal)).toBeUndefined()
    expect(await cachedAnnotations(source.id)).toMatchObject({ items: [], pending: 0 })
  })

  it('confirms in a modal, keeps the page in place, and updates briefing and individual source badges after success', async () => {
    let finish!: (result: BriefingReadResult) => void
    vi.mocked(api.markBriefingRead).mockImplementationOnce(() => new Promise(resolve => { finish = resolve }))
    await render()
    expect(container.querySelector('iframe,script')).toBeNull()
    expect(container.querySelectorAll('[data-read="false"]')).toHaveLength(2)
    await click(button('Mark briefing read'))
    const dialog = container.querySelector<HTMLElement>('[role="dialog"]')!
    expect(dialog.textContent).toContain('2 unread source stories')
    expect(dialog.textContent).toContain('Synthetic story one')
    expect(api.markBriefingRead).not.toHaveBeenCalled()
    await click(button('Mark briefing and stories read', dialog))
    expect(dialog.getAttribute('aria-busy')).toBe('true')
    expect(button('Marking read...', dialog).disabled).toBe(true)
    expect(changed).not.toHaveBeenCalled()
    await act(async () => finish(readResult()))
    expect(container.querySelector('[role="dialog"]')).toBeNull()
    expect(container.querySelector('.briefing-read-bar')?.textContent).toContain('All 2 source stories are read.')
    expect(button('Briefing read').disabled).toBe(true)
    expect(container.querySelectorAll('[data-read="true"]')).toHaveLength(2)
    expect(changed).toHaveBeenCalledWith(['one', 'two'])
    expect(api.markBriefingRead).toHaveBeenCalledWith('briefing')
  })

  it('cancels without writes and leaves an error in the modal when the reader fails', async () => {
    await render()
    await click(button('Mark briefing read'))
    await click(button('Cancel'))
    expect(api.markBriefingRead).not.toHaveBeenCalled()
    vi.mocked(api.markBriefingRead).mockRejectedValueOnce(new Error('Miniflux is unavailable'))
    await click(button('Mark briefing read'))
    await click(button('Mark briefing and stories read'))
    expect(container.querySelector('[role="dialog"] [role="alert"]')?.textContent).toBe('Miniflux is unavailable')
    expect(container.querySelectorAll('[data-read="false"]')).toHaveLength(2)
    expect(changed).not.toHaveBeenCalled()
    await click(button('Mark briefing and stories read'))
    expect(button('Briefing read').disabled).toBe(true)
  })

  it.each([false, true])('retains delivery status independently of read state (delivered: %s)', async delivered => {
    if (delivered) { detail.status = 'delivered'; detail.deliveredAt = '2026-11-14T08:01:00Z' }
    await render()
    const label = delivered ? 'Delivered' : 'Generated'
    expect(container.querySelector('.briefing-delivery')?.textContent).toBe(label)
    await click(button('Mark briefing read'))
    await click(button('Mark briefing and stories read'))
    expect(container.querySelector('.briefing-delivery')?.textContent).toBe(label)
    expect(container.querySelector('.briefing-status')?.textContent).toBe('Read')
  })

  it('allows unavailable sources and displays their count after acknowledging available stories', async () => {
    detail.entryCount = 3; detail.missingCount = 1; detail.sourceIds.push('missing')
    await render()
    await click(button('Mark briefing read'))
    const dialog = container.querySelector<HTMLElement>('[role="dialog"]')!
    expect(dialog.textContent).toContain('1 source story is no longer available')
    expect(button('Mark briefing and stories read', dialog).disabled).toBe(false)
    await click(button('Mark briefing and stories read', dialog))
    expect(button('Briefing read').disabled).toBe(true)
    expect(container.querySelector('.briefing-status')?.textContent).toBe('Read')
    expect(container.querySelector('.briefing-read-bar')?.textContent).toContain('2 read · 0 unread · 1 unavailable')
    expect(changed).toHaveBeenCalledWith(['one', 'two'])
  })

  it('refreshes acknowledgement and article state from the email flow without changing the selected briefing', async () => {
    await render()
    const result = readResult()
    vi.mocked(api.briefings).mockResolvedValue([result.briefing])
    vi.mocked(api.briefing).mockResolvedValue(result.briefing)
    await render(1)
    expect(button('Briefing read').disabled).toBe(true)
    expect(container.querySelectorAll('[data-read="true"]')).toHaveLength(2)
    expect(container.querySelector('.briefing-list .active')?.textContent).toContain('Read')
    expect(api.markBriefingRead).not.toHaveBeenCalled()
  })

  it('opens source stories in the reader and treats model text as text', async () => {
    detail.selection.intro = '<img src=x onerror=alert(1)>'
    await render()
    expect(container.querySelector('.briefing-intro')?.textContent).toBe(detail.selection.intro)
    expect(container.querySelector('.briefing-intro img')).toBeNull()
    await click(button('Synthetic story one'))
    expect(open).toHaveBeenCalledWith('one')
  })

  it('keeps the lead image above the copy and links counts to each source list', async () => {
    const lead = detail.selection.news[0]
    lead.imageEntryId = 'one'
    lead.collectionId = 'collection-library'
    lead.backgroundEntryIds = ['two', 'background']
    detail.sources[0].thumbnailUrl = 'https://example.test/library.png'
    detail.selection.news.push({ role: 'brief', headline: 'Library hours', summary: '', entryIds: ['two'], bullets: ['The library opens at nine.', 'It closes at five.'] })
    await render()
    const image = container.querySelector('.briefing-story.is-lead img')!
    expect(image.nextElementSibling?.textContent).toBe(lead.headline)
    expect(image.nextElementSibling?.nextElementSibling?.textContent).toBe(lead.summary)
    const countLink = container.querySelector<HTMLAnchorElement>('a[href="#briefing-news-1-sources"]')!
    expect(countLink.textContent).toBe('Based on 2 sources')
    expect(container.querySelectorAll(`${countLink.hash} li`)).toHaveLength(2)
    expect(container.querySelector('a[href="#briefing-news-1-sources-background"]')?.textContent).toBe('1 background source')
    expect(container.querySelector('a[href^="/pulse"]')?.getAttribute('href')).toBe('/pulse?collection=collection-library&filter=new')
    expect([...container.querySelectorAll('.briefing-bullets li')].map(line => line.textContent)).toEqual(['The library opens at nine.', 'It closes at five.'])
    image.dispatchEvent(new Event('error'))
    expect(image.hasAttribute('hidden')).toBe(true)
  })

  it('shows the prose in an old briefing with no image or collection', async () => {
    await render()
    const lead = container.querySelector('.briefing-story.is-lead')!
    expect(lead.querySelector('img, .briefing-bullets, .briefing-pulse-link')).toBeNull()
    expect(lead.querySelector('p')?.textContent).toBe(detail.selection.news[0].summary)
  })

  it('does not let an earlier background fetch overwrite a successful read confirmation', async () => {
    await render()
    let finishList!: (items: BriefingDetail[]) => void
    let finishDetail!: (item: BriefingDetail) => void
    vi.mocked(api.briefings).mockImplementationOnce(() => new Promise(resolve => { finishList = resolve }))
    vi.mocked(api.briefing).mockImplementationOnce(() => new Promise(resolve => { finishDetail = resolve }))
    await render(1)
    await click(button('Mark briefing read'))
    await click(button('Mark briefing and stories read'))
    await act(async () => { finishList([detail]); finishDetail(detail) })
    expect(button('Briefing read').disabled).toBe(true)
    expect(container.querySelectorAll('[data-read="true"]')).toHaveLength(2)
    expect(container.querySelector('.briefing-list .active .briefing-status')?.textContent).toBe('Read')
  })
})

describe('mark all briefings read', () => {
  const acknowledgedAt = '2026-11-14T10:00:00Z'
  it('confirms with the full unread count, can be cancelled, and retries after an error', async () => {
    const onMarkedAllRead = vi.fn()
    vi.mocked(api.markAllBriefingsRead).mockRejectedValueOnce(new Error('Network down')).mockResolvedValue({ count: 120, acknowledgedAt })
    await render(0, { unreadCount: 120, onMarkedAllRead })
    await click(button('Mark all read'))
    expect(document.body.textContent).toContain('Mark all briefings read?')
    expect(document.body.textContent).toContain('Mark 120 unread briefings as read?')
    expect(document.body.textContent).toContain('Source articles stay unread.')
    await click(button('Cancel', document.body))
    expect(document.body.textContent).not.toContain('Mark all briefings read?')
    expect(api.markAllBriefingsRead).not.toHaveBeenCalled()
    await click(button('Mark all read'))
    await click(button('Mark all briefings read', document.body))
    expect(document.body.querySelector('[role="alert"]')!.textContent).toContain('Network down')
    expect(onMarkedAllRead).not.toHaveBeenCalled()
    await click(button('Mark all briefings read', document.body))
    expect(onMarkedAllRead).toHaveBeenCalledTimes(1)
    expect(document.body.textContent).not.toContain('Mark all briefings read?')
  })

  it('marks briefings read in place and leaves source articles unread', async () => {
    vi.mocked(api.markAllBriefingsRead).mockImplementation(async () => {
      const acknowledged = { ...detail, status: 'acknowledged', acknowledgedAt }
      vi.mocked(api.briefings).mockResolvedValue([acknowledged]); vi.mocked(api.briefing).mockResolvedValue(acknowledged)
      return { count: 1, acknowledgedAt }
    })
    await render()
    expect(container.querySelector('.briefing-status')!.textContent).toBe('2 unread')
    await click(button('Mark all read'))
    expect(document.body.textContent).toContain('Mark 1 unread briefing as read?')
    await click(button('Mark all briefings read', document.body))
    expect(container.querySelector('.briefing-status')!.textContent).toBe('Read · 2 unread')
    expect(container.querySelector('.briefing-status')!.classList.contains('is-read')).toBe(true)
    expect(container.textContent).toContain('Briefing marked read. 2 of 2 source stories unread')
    expect(button('Mark briefing read').disabled).toBe(false)
    expect(changed).not.toHaveBeenCalled()
    expect([...container.querySelectorAll('button')].some(item => item.textContent === 'Mark all read')).toBe(false)
  })
})
