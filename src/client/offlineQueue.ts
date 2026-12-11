import { ownerSignedOut } from './offlineAccess'
import { api, ApiError } from './api'
import { indexedDatabase } from './indexedDatabase'
import type { Annotation, NewAnnotation } from '../shared/annotations'
import type { OfflineEdit, OfflineReceipt } from '../shared/offline'
import type { Entry } from './types'

interface Confirmed { version: string; edit: OfflineEdit; receipt: OfflineReceipt }
interface Pending { key: string; version: string; edit: OfflineEdit; writing?: boolean; confirmed?: Confirmed }
const storeName = 'edits'
const openDatabase = indexedDatabase('paper-offline-edits', db => db.createObjectStore(storeName, { keyPath: 'key' }))
const annotationStore = 'articles'
const openAnnotationDatabase = indexedDatabase('paper-offline-annotations', db => {
  db.createObjectStore(annotationStore, { keyPath: 'id' }).createIndex('queued', 'queued')
})
let locked = false
let generation = 0
export const articleEditsLocked = () => locked || ownerSignedOut()

function transactions(open: () => Promise<IDBDatabase>, name: string) {
  return async function transaction<T>(mode: IDBTransactionMode, run: (store: IDBObjectStore, done: (result: T) => void) => void): Promise<T> {
    if (typeof indexedDB === 'undefined') throw new Error('This browser cannot store offline changes.')
    const db = await open()
    return new Promise((resolve, reject) => {
      const tx = db.transaction(name, mode)
      let result: T
      tx.oncomplete = () => resolve(result)
      tx.onabort = () => reject(tx.error || new Error('Could not store offline changes.'))
      run(tx.objectStore(name), value => { result = value })
    })
  }
}
const transaction = transactions(openDatabase, storeName)
const annotationTransaction = transactions(openAnnotationDatabase, annotationStore)

export function lockArticleEdits(value: boolean) {
  if (locked !== value) generation++
  locked = value
}

export async function clearArticleEdits() {
  if (typeof indexedDB === 'undefined') return
  await Promise.all([
    transaction('readwrite', store => { store.clear() }),
    annotationTransaction('readwrite', store => { store.clear() }),
  ])
}

async function pending() {
  if (typeof indexedDB === 'undefined' || articleEditsLocked()) return []
  return transaction<Pending[]>('readonly', (store, done) => {
    const read = store.getAll()
    read.onsuccess = () => done(read.result)
  })
}

function editPatch(edit: OfflineEdit): Partial<Entry> {
  return edit.kind === 'progress' ? { readingPosition: edit.position } : { [edit.field]: edit.to }
}

export async function overlayQueuedEdits(entries: Entry[]) {
  const byId = new Map(entries.map(entry => [entry.id, entry]))
  for (const { edit, version, confirmed } of await pending()) {
    const entry = byId.get(edit.id)
    if (entry) Object.assign(entry, confirmed && confirmed.version === version ? confirmed.receipt.current : editPatch(edit))
  }
  return entries
}

function changeRecord<T>(key: string, change: (current: Pending | undefined, store: IDBObjectStore) => T) {
  const started = generation
  return transaction<T>('readwrite', (store, done) => {
    const read = store.get(key)
    read.onsuccess = () => {
      if (articleEditsLocked() || started !== generation) { store.transaction.abort(); return }
      done(change(read.result, store))
    }
  })
}

export async function queueArticleEdit(edit: OfflineEdit) {
  if (articleEditsLocked()) throw new Error('Sign in before changing articles.')
  const key = JSON.stringify([edit.id, edit.kind === 'state' ? edit.field : edit.kind])
  const accepted = await changeRecord(key, (previous, store) => {
    const old = previous?.edit
    if (edit.kind === 'progress' && old?.kind === 'progress' && (edit.base || '') < (old.base || '')) return false
    if (edit.kind === 'state' && old?.kind === 'state') {
      // A write with no receipt may already be visible upstream. An undo of
      // that write starts at its target, even if the writing tab has closed.
      const confirmed = previous?.confirmed
      const from = confirmed && confirmed.version === previous.version ? confirmed.receipt.current[edit.field] : undefined
      edit = { ...edit, from: from ?? (previous?.writing && old.to !== edit.to ? old.to : old.from) }
    }
    store.put({ key, version: crypto.randomUUID(), edit, writing: previous?.writing, confirmed: previous?.confirmed })
    return true
  })
  if (!accepted) throw new Error('Another tab already has a newer change to this article.')
  window.dispatchEvent(new Event('paper-offline-edits'))
}

export interface ArticleSyncEvent { id: string; patch: Partial<Entry>; queued?: Partial<Entry>; notice?: string }

let localLock = Promise.resolve()
export async function withReplayLock<T>(work: () => Promise<T>): Promise<T> {
  if (navigator.locks) return navigator.locks.request('paper-offline-replay', work)
  const result = localLock.then(work)
  localLock = result.then(() => {}, () => {})
  return result
}

async function replayState(item: Pending, edit: Extract<OfflineEdit, { kind: 'state' }>): Promise<OfflineReceipt | undefined> {
  const { id, field, from, to } = edit
  for (let attempt = 0; ; attempt++) {
    const live = await api.offlineState(id)
    if (!live) return { outcome: 'removed', current: {} }
    const current = { [field]: live[field], stateRevision: live.stateRevision, modifiedAtMs: live.modifiedAtMs }
    if (live[field] === to) return { outcome: 'done', current }
    if (live[field] !== from) return { outcome: 'superseded', current }

    const claimed = await changeRecord(item.key, (record, store) => {
      if (record?.version !== item.version) return false
      store.put({ ...record, writing: true })
      return true
    })
    if (!claimed) return
    const operation = field === 'read' ? (to ? 'read' : 'unread') : (to ? 'star' : 'unstar')
    try {
      const expectedRevisions = live.stateRevision === undefined ? undefined : { [id]: live.stateRevision }
      const saved = await api.editState([id], operation, 'reader', { expectedRevisions })
      return { outcome: 'saved', current: { [field]: to, stateRevision: saved.revisions[id], modifiedAtMs: saved.modifiedAtMs } }
    } catch (error) {
      if (attempt || !(error instanceof ApiError && error.code === 'state-conflict')) throw error
    }
  }
}

let running: Promise<void> | undefined
export function replayArticleEdits(patchCopy: (id: string, patch: Partial<Entry>) => Promise<void>, apply: (event: ArticleSyncEvent) => void) {
  if (running || articleEditsLocked() || !navigator.onLine) return running
  const started = generation
  const stopped = () => !navigator.onLine || articleEditsLocked() || started !== generation
  running = withReplayLock(async () => {
    for (const item of await pending()) {
      if (stopped()) return
      let confirmed = item.confirmed
      if (!confirmed) {
        const { edit, version } = item
        const receipt = edit.kind === 'state' ? await replayState(item, edit) : await api.reconcileOffline(edit)
        if (stopped()) return
        if (!receipt) continue
        // A newer edit can share this key while the server write is in flight.
        confirmed = await changeRecord(item.key, (current, store) => {
          if (!current || current.confirmed) return current?.confirmed
          const result = { edit, version, receipt }
          store.put({ ...current, confirmed: result })
          return result
        })
        if (!confirmed) continue
      }
      const { edit, version, receipt } = confirmed
      try { await patchCopy(edit.id, receipt.current) }
      catch {
        apply({ id: edit.id, patch: {}, notice: 'The server synced. Paper will retry updating the offline copy.' })
        continue
      }
      if (stopped()) return
      let notice: string | undefined
      if (receipt.outcome === 'removed') notice = 'The server no longer has this article.'
      if (receipt.outcome === 'superseded' && (edit.kind === 'state' || edit.position !== receipt.current.readingPosition)) {
        notice = 'A newer server change replaced your offline ' + (edit.kind === 'progress' ? 'reading position.' : 'article state.')
      }
      const queued = await changeRecord(item.key, (current, store) => {
        if (!current || current.confirmed?.version !== version) return
        if (current.version === version) { store.delete(item.key); return }
        if (edit.kind === 'progress' && current.edit.kind === 'progress' && receipt.outcome === 'saved' && current.edit.base === edit.base) {
          current.edit.base = receipt.current.lastReadAt ?? null
        } else if (edit.kind === 'state' && current.edit.kind === 'state' && current.writing) {
          current.edit.from = receipt.current[edit.field] ?? current.edit.from
          current.writing = false
        }
        delete current.confirmed
        store.put(current)
        return editPatch(current.edit)
      })
      apply({ id: edit.id, patch: receipt.current, queued, notice })
    }
  }).finally(() => { running = undefined })
  return running
}

type AnnotationEdit = { kind: 'edit'; id: number; revision: number; note: string }
  | { kind: 'delete'; id: number; revision: number }
type AnnotationChange = AnnotationEdit | { kind: 'create'; item: Annotation; clientId?: string }
interface ArticleAnnotations {
  id: string
  items: Annotation[]
  changes: AnnotationChange[]
  version: number
  nextId: number
  aliases: Record<number, number>
  queued?: 1
  creating?: boolean // Older versions set this before sending an unkeyed create.
  issue?: string
}

export const annotationChangeEvent = 'paper-annotations-changed'
export const annotationQueueEvent = 'paper-annotations-queued'
const emptyAnnotations = (id: string): ArticleAnnotations => ({ id, items: [], changes: [], version: 0, nextId: -1, aliases: {} })

function annotationRecord<T>(id: string, mode: IDBTransactionMode, update: (record: ArticleAnnotations, store: IDBObjectStore) => T) {
  const started = generation
  let failure: unknown
  return annotationTransaction<T>(mode, (store, done) => {
    const read = store.get(id)
    read.onsuccess = () => {
      try {
        if (articleEditsLocked() || generation !== started) throw new Error('Sign in before accessing notes.')
        done(update(read.result ?? emptyAnnotations(id), store))
      } catch (error) {
        failure = error
        store.transaction.abort()
      }
    }
  }).catch(error => { throw failure ?? error })
}

function annotationIds(change: AnnotationChange, aliases: Record<number, number>): AnnotationChange {
  const resolve = (id: number) => aliases[id] ?? id
  if (change.kind !== 'create') return { ...change, id: resolve(change.id) }
  const { item } = change
  return { ...change, item: { ...item, parentId: item.parentId === null ? null : resolve(item.parentId) } }
}

function applyAnnotationChange(items: Annotation[], change: AnnotationChange): Annotation[] {
  const item = change.kind === 'create' ? change.item : items.find(item => item.id === change.id)
  if (!item) return items
  if (change.kind === 'delete') items = items.filter(row => row.id !== item.id && row.parentId !== item.id)
  if (item.parentId !== null || change.kind === 'edit') items = items.map(row => {
    if (row.id === item.parentId) return { ...row, revision: row.revision + 1 }
    if (change.kind === 'edit' && row.id === item.id) return { ...row, note: change.note, revision: row.revision + 1 }
    return row
  })
  return change.kind === 'create' ? [item, ...items] : items
}

function annotationView(record: ArticleAnnotations) {
  const items = record.changes.reduce((items, change) => applyAnnotationChange(items, annotationIds(change, record.aliases)), record.items)
  return { items, pending: record.changes.length, issue: record.issue }
}

export function cachedAnnotations(id: string) {
  return annotationRecord(id, 'readonly', annotationView)
}

export async function refreshAnnotations(id: string, signal?: AbortSignal) {
  const started = generation
  const cached = await annotationRecord(id, 'readonly', record => record).catch(() => undefined)
  if (articleEditsLocked() || started !== generation) throw new Error('Sign in before accessing notes.')
  if (cached?.changes.length) return annotationView(cached)
  const items = await api.annotations(id, signal)
  signal?.throwIfAborted()
  if (articleEditsLocked() || started !== generation) throw new Error('Sign in before accessing notes.')
  if (!cached) return { items, pending: 0, issue: undefined }
  return annotationRecord(id, 'readwrite', (record, store) => {
    if (!signal?.aborted && record.version === cached.version && !record.changes.length) {
      record.items = items
      record.version++
      store.put(record)
    }
    return annotationView(record)
  })
}

async function sendAnnotation(change: AnnotationChange) {
  if (change.kind === 'edit') { await api.editNote(change.id, change.revision, change.note); return change }
  if (change.kind === 'delete') { await api.removeAnnotation(change.id, change.revision); return change }
  const { anchor, note, parentId, entryId } = change.item
  const { clientId } = change
  const { id } = await api.addAnnotation(anchor ? { entryId, anchor, clientId } : { entryId, note, parentId: parentId ?? undefined, clientId })
  if (!Number.isSafeInteger(id) || id < 1) throw new Error('Invalid annotation receipt.')
  return { kind: 'create', item: { ...change.item, id } } as const
}

function annotationClientId() {
  // getRandomValues also works on plain HTTP installations.
  const bytes = crypto.getRandomValues(new Uint8Array(16))
  bytes[6] = (bytes[6] & 0x0f) | 0x40
  bytes[8] = (bytes[8] & 0x3f) | 0x80
  const hex = Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('')
  return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join('-')
}

export async function saveAnnotation(entry: Entry, input: NewAnnotation | AnnotationEdit) {
  if (articleEditsLocked()) throw new Error('Sign in before changing notes.')
  const anchor = 'anchor' in input ? input.anchor : null
  const note = 'note' in input ? input.note.trim() : ''
  if (anchor && (!anchor.quote.exact.trim() || anchor.quote.exact.length > 32000)) throw new Error('Select a passage of up to 32,000 characters.')
  if ('note' in input && (!note || note.length > 32000)) throw new Error('Enter a note of up to 32,000 characters.')
  const change = (localId: number): AnnotationChange => 'kind' in input
    ? input.kind === 'edit' ? { ...input, note } : input
    : { kind: 'create', clientId: input.clientId ?? annotationClientId(), item: { id: localId, entryId: entry.id, parentId: 'parentId' in input ? input.parentId ?? null : null, anchor, note,
      revision: 1, createdAt: new Date().toISOString(), title: entry.title, author: entry.author, url: entry.url,
      publishedAt: entry.publishedAt, linkNumber: entry.linkNumber ?? 0 } }
  if (typeof indexedDB === 'undefined' && navigator.onLine) { await sendAnnotation(change(-1)); return }
  await annotationRecord(entry.id, 'readwrite', (record, store) => {
    if (record.issue) throw new Error('Review the pending changes in Article notes before making another change.')
    const next = annotationIds(change(record.nextId), record.aliases)
    if (next.kind === 'create') record.nextId--
    else if (!annotationView(record).items.some(item => item.id === next.id && item.revision === next.revision)) {
      throw new Error('This annotation changed. Reopen it before trying again.')
    }
    record.changes.push(next)
    record.queued = 1
    store.put(record)
  })
  window.dispatchEvent(new Event(annotationChangeEvent))
  window.dispatchEvent(new Event(annotationQueueEvent))
}

export async function discardAnnotationChanges(id: string) {
  await annotationRecord(id, 'readwrite', (record, store) => {
    if (!record.issue) return
    store.put({ ...record, changes: [], issue: undefined, queued: undefined, creating: undefined })
  })
  window.dispatchEvent(new Event(annotationChangeEvent))
}

const unknownCreate = 'Paper could not confirm whether your highlight or note was saved. Your pending changes are still on this device.'

export function replayAnnotationEdits(notify: (notice: string) => void) {
  if (typeof indexedDB === 'undefined' || articleEditsLocked() || !navigator.onLine) return
  const started = generation
  const stopped = () => !navigator.onLine || articleEditsLocked() || generation !== started
  return withReplayLock(async () => {
    if (stopped()) return
    const ids = await annotationTransaction<string[]>('readonly', (store, done) => {
      const read = store.index('queued').getAllKeys(1)
      read.onsuccess = () => done(read.result as string[])
    })
    for (const id of ids) {
      while (!stopped()) {
        const { changes: [first], creating, issue, aliases } = await annotationRecord(id, 'readwrite', (record, store) => {
          const first = record.changes[0]
          if (!stopped() && !record.issue && !record.creating && first?.kind === 'create' && !first.clientId) {
            first.clientId = annotationClientId()
            store.put(record)
          }
          return record
        })
        if (!first || issue || stopped()) break
        const change = annotationIds(first, aliases)
        let saved: AnnotationChange | undefined
        let problem = creating ? unknownCreate : undefined
        if (!problem) {
          try { saved = await sendAnnotation(change) }
          catch (error) {
            if (error instanceof ApiError && [400, 404, 409].includes(error.status)) {
              const reason = error.status === 409 && change.kind !== 'create' ? 'This annotation changed elsewhere.' : error.message
              problem = reason + ' Your pending changes are still on this device.'
            } else return
          }
        }
        if (articleEditsLocked() || generation !== started) return
        const committed = await annotationRecord(id, 'readwrite', (record, store) => {
          const current = record.changes[0]
          if (first.kind === 'create' && (current?.kind !== 'create' || current.clientId !== first.clientId || current.item.id !== first.item.id)) return false
          record.creating = undefined
          if (saved) {
            record.items = applyAnnotationChange(record.items, saved)
            if (first.kind === 'create' && saved.kind === 'create') record.aliases[first.item.id] = saved.item.id
            record.changes.shift()
            record.version++
          }
          record.issue = problem
          record.queued = problem || !record.changes.length ? undefined : 1
          store.put(record)
          return true
        })
        if (!committed) break
        window.dispatchEvent(new Event(annotationChangeEvent))
        if (problem) { notify(problem); break }
      }
    }
  })
}
