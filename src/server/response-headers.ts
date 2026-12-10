import { createHash } from 'node:crypto'
import type { NextFunction, Request, Response } from 'express'

const FRAME_POLICY = "frame-ancestors 'none'"

export function preventFraming(_request: Request, response: Response, next: NextFunction) {
  const setHeader = response.setHeader
  // Express can replace the CSP when it generates redirects or errors. Keep any existing
  // policy intact and add framing as its own policy, since browsers enforce every policy.
  response.setHeader = function (name, value) {
    if (name.toLowerCase() === 'content-security-policy') {
      const policies: string[] = Array.isArray(value) ? value : [String(value)]
      const present = policies.some(header => header.split(',').some(policy => policy.trim() === FRAME_POLICY))
      value = present ? value : policies.map(String).join(', ') + `, ${FRAME_POLICY}`
    }
    return setHeader.call(this, name, value)
  }
  response.set('Content-Security-Policy', FRAME_POLICY)
  response.set('X-Frame-Options', 'DENY')
  next()
}

export function sendConditionalJson(request: Request, response: Response, revision: string | undefined, buildPayload: () => unknown) {
  const json = revision === undefined ? JSON.stringify(buildPayload()) : undefined
  const etag = `W/"${revision ?? createHash('sha256').update(json!).digest('hex')}"`
  const matches = request.get('If-None-Match')?.split(',').some(tag => {
    const value = tag.trim()
    return value === '*' || value.replace(/^W\//, '') === etag.slice(2)
  })
  const payload = !matches && json === undefined ? buildPayload() : undefined
  response.set({ 'Cache-Control': 'private, no-cache', ETag: etag })
  if (matches) return response.status(304).end()
  return json === undefined ? response.json(payload) : response.type('json').send(json)
}
