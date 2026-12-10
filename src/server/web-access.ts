import express, { type Express, type RequestHandler } from 'express'
import path from 'node:path'
import { authGate, authRoutes, trustedProxyHops } from './auth-routes.js'
import type { AuthConnections } from './auth-connections.js'
import type { AuthStore } from './auth-store.js'
import type { GreaderAuth } from './greader-auth.js'
import { requireAllowedHost, requireSameOrigin } from './request-origin.js'
import { preventFraming } from './response-headers.js'
import { compression } from './compression.js'

export function webAccess(app: Express, publicUrl: string, store: AuthStore, connections: AuthConnections,
  reader?: GreaderAuth, setup?: 'miniflux' | 'freshrss') {
  app.disable('x-powered-by')
  app.set('trust proxy', trustedProxyHops())
  app.use(preventFraming)
  app.use(requireAllowedHost(publicUrl))
  app.use(requireSameOrigin(publicUrl))
  app.use(authGate(store, connections, reader?.standalone))
  app.use(compression)
  app.use('/api/auth', authRoutes(store, publicUrl, reader, setup))
  app.get('/health', (_request, response) => response.json({ status: 'ok' }))
}

const denySourceMaps: RequestHandler = (request, response, next) => {
  let pathname: string
  try { pathname = decodeURIComponent(request.path) } catch { return next() }
  if (/\.map(?:\/|$)/i.test(pathname)) return response.sendStatus(404)
  next()
}

export function serveClient(app: Express) {
  const clientPath = path.resolve('dist')
  app.use(denySourceMaps, express.static(clientPath, {
    index: false, maxAge: '1h',
    setHeaders(response, file) {
      const relative = path.relative(clientPath, file)
      if (relative.startsWith(`assets${path.sep}`)) response.setHeader('Cache-Control', 'public, max-age=31536000, immutable')
      else if (['sw.js', 'offline-assets.json', 'index.html'].includes(relative)) response.setHeader('Cache-Control', 'no-cache')
    },
  }))
  app.use(['/api', '/_offline', '/assets', '/health'], (_request, response) => {
    response.set('Content-Security-Policy', "default-src 'none'").sendStatus(404)
  })
  app.get('*splat', (_request, response) => response.set('Cache-Control', 'no-cache').sendFile('index.html', { root: clientPath }))
}
