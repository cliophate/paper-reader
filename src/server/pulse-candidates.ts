import { DatabaseSync, type SQLInputValue } from 'node:sqlite'
import { Worker, parentPort, workerData } from 'node:worker_threads'

export function readPulseCandidates(file: string, sql: string, parameters: SQLInputValue[]): Promise<Record<string, string | number>[]> {
  const worker = new Worker(new URL(import.meta.url), { execArgv: [], env: {}, workerData: { pulseCandidates: { file, sql, parameters } } })
  return new Promise((resolve, reject) => {
    worker.once('message', resolve)
    worker.once('error', reject)
    worker.once('exit', () => reject(new Error('Pulse candidate selection stopped before returning a result.')))
  })
}

if (parentPort && workerData?.pulseCandidates) {
  const { file, sql, parameters } = workerData.pulseCandidates
  const db = new DatabaseSync(file, { readOnly: true, timeout: 50 })
  try { parentPort.postMessage(db.prepare(sql).all(...parameters)) }
  finally { db.close() }
}
