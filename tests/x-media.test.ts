import express from 'express'
import { once } from 'node:events'
import { get, type Server } from 'node:http'
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { withRequestSignal } from '../src/server/request-signal.js'
import { parseXMediaUrl, streamXMedia } from '../src/server/x-media.js'

describe('X media proxy URL validation', () => {
  it('accepts direct Twitter video media', () => {
    expect(parseXMediaUrl('https://video.twimg.com/amplify_video/123/vid/avc1/1280x720/example.mp4?tag=29').hostname).toBe('video.twimg.com')
  })

  it.each([
    'http://video.twimg.com/video.mp4',
    'https://example.com/video.mp4',
    'https://video.twimg.com.example.com/video.mp4',
    'https://user:pass@video.twimg.com/video.mp4',
  ])('rejects unsafe media URL %s', url => {
    expect(() => parseXMediaUrl(url)).toThrow('Paper only proxies X video media')
  })
})

describe('X media streaming', () => {
  let server: Server, url: string, shutdown: AbortController
  beforeAll(async () => {
    const app = express()
    app.get('/media', (request, response) => {
      response.set('Cache-Control', 'no-store')
      return withRequestSignal(request, response, signal => streamXMedia('https://video.twimg.com/fixture.mp4', request, response,
        request.headers.cookie === 'owner=fixture', AbortSignal.any([signal, shutdown.signal])))
    })
    server = app.listen(0, '127.0.0.1')
    await once(server, 'listening')
    url = `http://127.0.0.1:${(server.address() as { port: number }).port}/media`
  })
  beforeEach(() => { shutdown = new AbortController() })
  afterEach(() => { vi.unstubAllGlobals(); vi.useRealTimers() })
  afterAll(() => new Promise<void>(resolve => { server.closeAllConnections(); server.close(() => resolve()) }))

  it('passes conditional headers and ranges upstream and forwards a cacheable 304', async () => {
    const etag = '"video-fixture"', modified = 'Wed, 09 Dec 2026 13:00:00 GMT'
    const upstream = vi.fn(async (_url: URL, init: RequestInit) => {
      const headers = new Headers(init.headers)
      expect(headers.get('if-none-match')).toBe(etag)
      expect(headers.get('if-modified-since')).toBe(modified)
      expect(headers.get('range')).toBe('bytes=10-')
      return new Response(null, { status: 304, headers: { etag, 'last-modified': modified } })
    })
    const fetchHttp = fetch
    vi.stubGlobal('fetch', upstream)
    for (const owner of [true, false]) {
      const response = await fetchHttp(url, { headers: { 'If-None-Match': etag, 'If-Modified-Since': modified, Range: 'bytes=10-', ...(owner ? { Cookie: 'owner=fixture' } : {}) } })
      expect(response.status).toBe(304)
      expect(response.headers.get('etag')).toBe(etag)
      expect(response.headers.get('last-modified')).toBe(modified)
      expect(response.headers.get('cache-control')).toBe(`${owner ? 'private' : 'public'}, max-age=3600`)
      expect(await response.text()).toBe('')
    }
    expect(upstream).toHaveBeenCalledTimes(2)
  })

  it.each(['disconnect', 'shutdown'])('streams beyond the header timeout and cancels upstream on %s', async reason => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    let upstreamSignal: AbortSignal | undefined
    const cancel = vi.fn()
    vi.stubGlobal('fetch', async (_url: URL, init: RequestInit) => {
      upstreamSignal = init.signal ?? undefined
      return new Response(new ReadableStream({
        start(controller) { controller.enqueue(new TextEncoder().encode('video fixture')) }, cancel,
      }), { headers: { 'content-type': 'video/mp4' } })
    })
    const [response] = await once(get(url), 'response')
    const [chunk] = await once(response, 'data')
    expect(chunk.toString()).toBe('video fixture')
    await vi.advanceTimersByTimeAsync(60_001)
    expect(upstreamSignal?.aborted).toBe(false)
    if (reason === 'disconnect') response.destroy()
    else shutdown.abort()
    vi.useRealTimers()
    await vi.waitFor(() => expect(upstreamSignal?.aborted).toBe(true))
    await vi.waitFor(() => expect(cancel).toHaveBeenCalledTimes(1))
  })
})
