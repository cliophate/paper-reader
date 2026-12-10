import type { Request, Response as ExpressResponse } from 'express'
import { Readable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import type { ReadableStream as NodeReadableStream } from 'node:stream/web'

const MAX_REDIRECTS = 3
const ALLOWED_HOSTS = new Set(['video.twimg.com'])

export function parseXMediaUrl(input: string): URL {
  let url: URL
  try { url = new URL(input) } catch { throw new Error('The X media URL is invalid') }
  if (url.protocol !== 'https:' || url.username || url.password || url.port || !ALLOWED_HOSTS.has(url.hostname.toLowerCase())) {
    throw new Error('Paper only proxies X video media')
  }
  return url
}

export async function streamXMedia(input: string, request: Request, response: ExpressResponse, authEnabled: boolean, signal: AbortSignal): Promise<void> {
  let url = parseXMediaUrl(input)
  let upstream: globalThis.Response | null = null
  const headers = new Headers({
    Accept: 'video/*,*/*;q=0.8',
    'Accept-Encoding': 'identity',
    Referer: 'https://x.com/',
    'User-Agent': 'Mozilla/5.0 (Linux; Android 16) AppleWebKit/537.36 Chrome/140.0 Mobile Safari/537.36',
  })
  const range = request.header('range') || ''
  if (/^bytes=\d*-\d*$/.test(range)) headers.set('Range', range)
  for (const header of ['If-None-Match', 'If-Modified-Since']) {
    const value = request.header(header)
    if (value) headers.set(header, value)
  }

  const connect = new AbortController()
  const fetchSignal = AbortSignal.any([signal, connect.signal])
  const deadline = setTimeout(() => connect.abort(new Error('X media response timed out')), 30_000).unref()
  try {
    for (let redirect = 0; redirect <= MAX_REDIRECTS; redirect += 1) {
      upstream = await fetch(url, { headers, redirect: 'manual', signal: fetchSignal })
      if (upstream.ok || upstream.status === 304) break
      await upstream.body?.cancel()
      const location = upstream.headers.get('location')
      if (upstream.status < 300 || upstream.status >= 400 || !location) break
      url = parseXMediaUrl(new URL(location, url).href)
    }
    signal.throwIfAborted()
  } catch (error) {
    if (!signal.aborted) throw error
    response.destroy()
    return
  } finally {
    clearTimeout(deadline)
  }

  if (!upstream || (upstream.status !== 304 && (!upstream.ok || !upstream.body))) throw new Error(`X media returned status ${upstream?.status || 502}`)
  response.status(upstream.status)
  for (const header of ['accept-ranges', 'content-length', 'content-range', 'content-type', 'etag', 'last-modified']) {
    const value = upstream.headers.get(header)
    if (value) response.setHeader(header, value)
  }
  response.setHeader('Cache-Control', `${authEnabled ? 'private' : 'public'}, max-age=3600`)
  if (upstream.status === 304) { response.end(); return }

  try {
    const body = Readable.fromWeb(upstream.body as unknown as NodeReadableStream<Uint8Array>)
    await pipeline(body, response, { signal })
  } catch (error) {
    if (!response.destroyed) response.destroy(error instanceof Error ? error : new Error(String(error)))
  }
}
