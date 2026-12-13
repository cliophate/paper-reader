import express, { type ErrorRequestHandler, type RequestHandler } from 'express'
import type { DiagnosticsRange } from '../shared/diagnostics.js'
import { DiagnosticInputError, readReports, readUsage } from './diagnostics-input.js'
import { DIAGNOSTICS_BODY_LIMIT, type DiagnosticsStore } from './diagnostics-store.js'
import { isSqliteBusy } from './transaction.js'

const privateResponse: RequestHandler = (_request, response, next) => {
  response.set('Cache-Control', 'no-store')
  next()
}

const diagnosticError: ErrorRequestHandler = (error, _request, response, _next) => {
  // Parser errors can contain the submitted body.
  if (error instanceof DiagnosticInputError) return response.status(400).json({ error: error.message })
  if (error.status === 413) return response.status(413).json({ error: 'Request body is too large.' })
  if (error.status === 415) return response.status(415).json({ error: 'Send a supported JSON body.' })
  if (error.status === 400) return response.status(400).json({ error: 'Invalid JSON body.' })
  if (isSqliteBusy(error)) return response.status(503).set('Retry-After', '1').json({ error: 'Paper is busy. Try again.' })
  console.error('Paper could not process a diagnostics request.')
  response.status(500).json({ error: 'Paper could not process diagnostics.' })
}

export function diagnosticsRouter(store: DiagnosticsStore) {
  const router = express.Router()
  const json = express.json({ limit: DIAGNOSTICS_BODY_LIMIT })
  const accepting: RequestHandler = (request, response, next) => {
    if (!store.accepting()) return response.status(204).end()
    if (!request.is('application/json')) return response.status(415).json({ error: 'Send a JSON body.' })
    next()
  }
  router.use(privateResponse)
  router.post('/reports', accepting, json, (request, response) => {
    const { client, reports } = readReports(request.body)
    const accepted = store.saveReports(client, reports)
    if (accepted === null) return response.status(204).end()
    response.status(202).json({ accepted })
  })
  router.post('/usage', accepting, json, (request, response) => {
    const { client, days } = readUsage(request.body)
    response.status(store.saveUsage(client, days) ? 202 : 204).end()
  })
  router.get('/summary', (request, response) => {
    const days = request.query.days ?? '30'
    if (days !== '7' && days !== '30' && days !== '90') throw new DiagnosticInputError('Choose 7, 30 or 90 days.')
    response.json(store.summary(Number(days) as DiagnosticsRange))
  })
  router.get('/reports', (request, response) => {
    const { kind = 'diagnostic', limit = '50', includeStacks = 'true', id } = request.query
    if (kind !== 'diagnostic') throw new DiagnosticInputError('Choose diagnostic reports.')
    if (typeof limit !== 'string' || !/^([1-9]|[1-4][0-9]|50)$/.test(limit)) {
      throw new DiagnosticInputError('Choose a report limit between 1 and 50.')
    }
    if ((includeStacks !== 'true' && includeStacks !== 'false')
      || (id !== undefined && (typeof id !== 'string' || !/^[1-9]\d*$/.test(id) || !Number.isSafeInteger(Number(id))))) {
      throw new DiagnosticInputError('Invalid report query.')
    }
    response.json(store.reports(Number(limit), includeStacks === 'true', id === undefined ? undefined : Number(id)))
  })
  router.use(diagnosticError)
  return router
}

export function diagnosticsSettingsRouter(store: DiagnosticsStore) {
  const settingsRouter = express.Router()
  const settings = () => ({ acceptAppDiagnostics: store.accepting() })
  settingsRouter.use(privateResponse)
  settingsRouter.get('/', (_request, response) => response.json(settings()))
  settingsRouter.put('/', express.json({ limit: DIAGNOSTICS_BODY_LIMIT }), (request, response) => {
    const accept = request.body?.acceptAppDiagnostics
    if (typeof accept !== 'boolean') throw new DiagnosticInputError('Choose whether to accept app diagnostics.')
    store.setAccepting(accept)
    response.json(settings())
  })
  settingsRouter.use(diagnosticError)
  return settingsRouter
}
