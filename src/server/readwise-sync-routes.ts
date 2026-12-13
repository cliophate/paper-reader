import { Router, json, type NextFunction, type Request, type Response } from 'express'
import { ReadwiseSyncError, type ReadwiseSync } from './readwise-sync.js'
import type { ReadwiseSyncStatus } from '../shared/readwise.js'
import { asyncRoute } from './request-work.js'

export function readwiseSyncRoutes(sync: ReadwiseSync) {
  const router = Router()
  const handle = (action: (request: Request) => ReadwiseSyncStatus | Promise<ReadwiseSyncStatus>) =>
    asyncRoute(async (request: Request, response: Response) => {
      try { response.json(await action(request)) }
      catch (error) {
        // A provider or parser error can carry a submitted token. Only send our own messages.
        if (error instanceof ReadwiseSyncError) {
          if (error.retryAt) response.set('Retry-After', String(Math.max(1, Math.ceil((error.retryAt - Date.now()) / 1000))))
          response.status(error.status === 401 ? 400 : error.status).json({ error: error.message })
        } else response.status(500).json({ error: 'Could not update Readwise settings.' })
      }
    })
  router.use((_request, response, next) => { response.set('Cache-Control', 'no-store'); next() })
  router.use(json({ limit: '16kb' }))
  router.use((error: unknown, _request: Request, response: Response, _next: NextFunction) => {
    const tooLarge = (error as { status?: number })?.status === 413
    response.status(tooLarge ? 413 : 400).json({ error: tooLarge ? 'The request is too large.' : 'Send valid JSON.' })
  })
  router.get('/', handle(() => sync.status()))
  router.patch('/', handle(request => sync.setEnabled(request.body?.enabled)))
  router.delete('/', handle(() => sync.clearToken()))
  router.post('/verify', handle(request => sync.verify(request.body?.token)))
  router.post('/backfill', handle(() => sync.backfill()))
  return router
}
