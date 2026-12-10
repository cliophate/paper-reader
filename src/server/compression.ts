import type { RequestHandler, Response } from 'express'
import { constants, createBrotliCompress, createGzip } from 'node:zlib'

const compressible = /^(?:application\/(?:json|javascript)|text\/[^/]+|image\/svg\+xml)$/i
const threshold = 1024

export const compression: RequestHandler = (request, res, next) => {
  const response: Response & { flush?: () => void } = res
  const write = response.write.bind(response), end = response.end.bind(response)
  const flushHeaders = response.flushHeaders.bind(response)
  let stream: ReturnType<typeof createBrotliCompress> | ReturnType<typeof createGzip> | undefined
  let decided = false, buffered = 0
  const pending: Buffer[] = []

  function start(length: number, writing = false) {
    if (decided || response.headersSent) return
    const type = String(response.getHeader('Content-Type') || '').split(';', 1)[0].trim().toLowerCase()
    const varies = type !== 'text/event-stream' && compressible.test(type)
    const status = response.statusCode, fixedLength = response.getHeader('Content-Length')
    // Express strips the content type from conditional responses.
    if (varies || status === 304) response.vary('Accept-Encoding')
    const eligible = varies && request.method !== 'HEAD' && status >= 200 && ![204, 205, 206, 304].includes(status)
      && !response.hasHeader('Content-Range') && !response.hasHeader('Content-Encoding')
      && !/\bno-transform\b/i.test(String(response.getHeader('Cache-Control')))
    const selected = eligible && request.acceptsEncodings('br', 'gzip', 'identity')
    if (selected === 'br' || selected === 'gzip') {
      if (Number(fixedLength ?? length) >= threshold) compress(selected)
      else if (writing && fixedLength === undefined) return false
    }
    decided = true
    for (const chunk of pending.splice(0)) stream ? stream.write(chunk) : write(chunk)
  }

  function compress(selected: 'br' | 'gzip') {
    const compressor = stream = selected === 'br'
      ? createBrotliCompress({ params: { [constants.BROTLI_PARAM_QUALITY]: 4 } }) : createGzip()
    response.setHeader('Content-Encoding', selected)
    response.removeHeader('Content-Length')
    const etag = response.getHeader('ETag')
    if (typeof etag === 'string' && etag.startsWith('"')) response.setHeader('ETag', `W/${etag}`)
    compressor.on('data', chunk => { if (!write(chunk)) compressor.pause() })
    compressor.on('end', () => end())
    compressor.on('error', error => response.destroy(error))
    compressor.on('drain', () => response.emit('drain'))
    const resume = () => { if (!response.writableNeedDrain) compressor.resume() }
    response.on('drain', resume)
    response.once('close', () => { response.off('drain', resume); compressor.destroy() })
    flushHeaders()
  }

  const bytes = (chunk: unknown, charset?: BufferEncoding) => typeof chunk === 'string' ? Buffer.byteLength(chunk, charset)
    : ArrayBuffer.isView(chunk) ? chunk.byteLength : 0
  response.write = ((...args: Parameters<typeof write>) => {
    const [chunk, charset, callback] = args
    const length = bytes(chunk, charset)
    if (start(buffered + length, true) === false) {
      if (length) pending.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk, typeof charset === 'string' ? charset : 'utf8'))
      buffered += length
      const done = typeof charset === 'function' ? charset : callback
      if (done) process.nextTick(done)
      return true
    }
    return stream ? stream.write(...args) : write(...args)
  }) as typeof response.write
  response.end = ((...args: Parameters<typeof end>) => {
    const [chunk, charset] = args
    start(buffered + bytes(chunk, charset))
    if (!stream) return end(...args)
    const callback = args.find(arg => typeof arg === 'function')
    if (callback) response.once('finish', callback)
    if (typeof chunk === 'function' || chunk == null) stream.end()
    else stream.end(chunk, typeof charset === 'string' ? charset : 'utf8')
    return response
  }) as typeof response.end
  response.flushHeaders = () => { start(buffered); if (!response.headersSent) flushHeaders() }
  response.flush = () => { if (pending.length) start(buffered); stream?.flush() }
  next()
}
