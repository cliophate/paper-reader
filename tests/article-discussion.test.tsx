// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { ArticleDiscussion } from '../src/client/components/ArticleDiscussion'
import type { Discussion } from '../src/shared/discussion'
import type { Entry } from '../src/client/types'

let root: Root | undefined
afterEach(async () => { if (root) await act(async () => root!.unmount()); root = undefined; vi.unstubAllGlobals(); document.body.innerHTML = ''; delete document.documentElement.dataset.theme })

describe('article discussion interface', () => {
  it.each(['codex', 'openai'] as const)('shows the configured %s provider, opens without generating a reply, attaches selections, renders references safely and ignores stale HTTP responses', async provider => {
    Object.assign(globalThis, { IS_REACT_ACT_ENVIRONMENT: true })
    const saved: Discussion = { entryId: 'one', revision: 1, source: { title: 'Article', author: 'Writer', url: 'https://example.com', kind: 'feed', warning: 'Feed text may be incomplete.', paragraphs: [{ id: 'P1', text: 'The chair has a low seat and no armrests.' }] }, messages: [] }
    let events: any
    vi.stubGlobal('EventSource', class extends EventTarget { onmessage: any; onerror: any; onopen: any; constructor() { super(); events = this } close() {} })
    const fetcher = vi.fn(async (url: string, init?: RequestInit) => {
      if (url.includes('/message')) {
        const message = JSON.parse(String(init?.body))
        expect(message.quote).toBe('The chair has a low seat and no armrests.')
        const current: Discussion = { ...saved, revision: 3, messages: [{ id: 'answer', role: 'assistant', text: 'Evidence [P1]. <script>alert(1)</script>', status: 'complete' }] }
        events.onmessage({ data: JSON.stringify(current) })
        return new Response(JSON.stringify({ ...saved, revision: 2, messages: [{ ...current.messages[0], text: '', status: 'running' }] }))
      }
      return new Response(JSON.stringify({ discussion: saved, enabled: true, provider: { provider, model: 'configured-model' } }))
    })
    vi.stubGlobal('fetch', fetcher)
    const container = document.createElement('div'); document.body.append(container); root = createRoot(container)
    await act(async () => root!.render(<ArticleDiscussion entry={{ id: 'one', title: 'Article' } as Entry} initialQuote="The chair has a low seat and no armrests." onClose={() => {}} />))
    expect(fetcher).toHaveBeenCalledTimes(1)
    expect(container.querySelector('.discussion-header')?.textContent).toContain(`${provider === 'codex' ? 'Codex worker' : 'OpenAI-compatible API'} · configured-model`)
    expect(container.querySelector('.discussion-empty')?.textContent).toContain(provider === 'codex' ? 'your Codex worker' : 'your configured OpenAI-compatible API')
    const textarea = container.querySelector('textarea')!
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(textarea, 'Explain?')
      textarea.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => container.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
    expect(container.textContent).toContain('Evidence [P1]')
    expect(container.textContent).not.toContain('Thinking...')
    expect(container.querySelector('script')).toBeNull()
    await act(async () => (container.querySelector('.discussion-citation') as HTMLButtonElement).click())
    expect(container.querySelector('.discussion-passage')?.textContent).toContain('The chair has a low seat')
  })
  it.each(['default', 'e-ink'])('handles discussion deltas and reconnects in %s mode', async theme => {
    Object.assign(globalThis, { IS_REACT_ACT_ENVIRONMENT: true })
    document.documentElement.dataset.theme = theme
    const saved: Discussion = { entryId: 'one', revision: 3, source: { title: 'Article', author: '', url: '', kind: 'feed', warning: '', paragraphs: [] }, messages: [
      { id: 'answer', role: 'assistant', text: 'Partial', status: 'running' },
    ] }
    let events: EventSource
    vi.stubGlobal('EventSource', class extends EventTarget { constructor() { super(); events = this as unknown as EventSource } close() {} })
    vi.stubGlobal('fetch', async () => new Response(JSON.stringify({ discussion: saved, enabled: true, provider: { provider: 'openai', model: '' } })))
    const container = document.createElement('div'); document.body.append(container); root = createRoot(container)
    await act(async () => root!.render(<ArticleDiscussion entry={{ id: 'one', title: 'Article' } as Entry} initialQuote="" onClose={() => {}} />))
    const snapshot = (value: Discussion) => events.onmessage?.(new MessageEvent('message', { data: JSON.stringify(value) }))
    const delta = () => events.dispatchEvent(new MessageEvent('delta', { data: JSON.stringify({ entryId: 'one', revision: 4, messageId: 'answer', delta: ' reply' }) }))

    await act(async () => { snapshot(saved); delta(); delta() })
    const reply = () => container.querySelector('.discussion-message > div')?.textContent
    expect(reply()).toBe(theme === 'e-ink' ? '' : 'Partial reply')

    const complete: Discussion = { ...saved, revision: 5, messages: [{ ...saved.messages[0], text: 'Completed reply.', status: 'complete' }] }
    await act(async () => snapshot(complete))
    expect(reply()).toBe('Completed reply.')
    // A restart can roll the revision back to the last SQLite checkpoint.
    await act(async () => {
      events.onopen?.(new Event('open'))
      snapshot({ ...complete, revision: 3, messages: [{ ...complete.messages[0], text: 'Interrupted reply.', status: 'error' }] })
    })
    expect(reply()).toBe('Interrupted reply.')
  })
})
