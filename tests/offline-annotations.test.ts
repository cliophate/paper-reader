// @vitest-environment jsdom
import 'fake-indexeddb/auto'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { Annotation } from '../src/shared/annotations'
import { api, ApiError } from '../src/client/api'
import { clearOffline, setOfflineLocked } from '../src/client/offline'
import { cachedAnnotations, clearArticleEdits, refreshAnnotations, replayAnnotationEdits, saveAnnotation } from '../src/client/offlineQueue'
import type { Entry } from '../src/client/types'

const entry = { id: 'one', title: 'Journal', author: '', url: 'https://example.test/article', publishedAt: '', linkNumber: 1 } as Entry
const anchor = { body: 'feed' as const, quote: { exact: 'Bird', prefix: '', suffix: '' }, position: { start: 0, end: 4 } }
const note: Annotation = { ...entry, entryId: entry.id, linkNumber: 1, id: 8, parentId: null, anchor: null, note: 'Cached note', createdAt: '', revision: 1 }
const read = () => cachedAnnotations(entry.id)
const notify = vi.fn()

beforeEach(async () => { setOfflineLocked(false); await clearArticleEdits(); notify.mockClear() })
afterEach(() => vi.restoreAllMocks())

it('caches server notes and replays offline highlights, attached notes, edits and deletes in order', async () => {
  const online = vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(true)
  vi.spyOn(api, 'annotations').mockResolvedValue([note])
  await refreshAnnotations(entry.id)
  online.mockReturnValue(false)
  const create = vi.spyOn(api, 'addAnnotation').mockResolvedValueOnce({ id: 9 }).mockResolvedValueOnce({ id: 10 })
  const edit = vi.spyOn(api, 'editNote').mockResolvedValue({ ok: true })
  const remove = vi.spyOn(api, 'removeAnnotation').mockResolvedValue({ ok: true })
  await saveAnnotation(entry, { entryId: entry.id, anchor })
  const parent = (await read()).items.find(item => item.anchor)!
  await saveAnnotation(entry, { entryId: entry.id, parentId: parent.id, note: 'First draft' })
  const draft = (await read()).items[0]
  await saveAnnotation(entry, { kind: 'edit', id: draft.id, revision: draft.revision, note: 'New draft' })
  await saveAnnotation(entry, { kind: 'delete', id: note.id, revision: note.revision })
  expect((await read()).items).toMatchObject([{ note: 'New draft', parentId: parent.id, revision: 2 }, { id: parent.id, revision: 3 }])
  await replayAnnotationEdits(notify)
  expect(create).not.toHaveBeenCalled()

  online.mockReturnValue(true)
  await Promise.all([replayAnnotationEdits(notify), replayAnnotationEdits(notify)])
  expect(create.mock.calls.map(([input]) => input)).toEqual([
    { entryId: entry.id, anchor, clientId: expect.any(String) },
    { entryId: entry.id, parentId: 9, note: 'First draft', clientId: expect.any(String) },
  ])
  expect(create.mock.calls[0][0].clientId).not.toBe(create.mock.calls[1][0].clientId)
  expect(edit).toHaveBeenCalledExactlyOnceWith(10, 1, 'New draft')
  expect(remove).toHaveBeenCalledExactlyOnceWith(8, 1)
  expect(await read()).toMatchObject({ pending: 0, items: [{ id: 10, parentId: 9, note: 'New draft', revision: 2 }, { id: 9, revision: 3 }] })
})

it('keeps the draft and reports a 409 without replaying it on top of the newer revision', async () => {
  vi.spyOn(api, 'annotations').mockResolvedValue([note])
  await refreshAnnotations(entry.id)
  await saveAnnotation(entry, { kind: 'edit', id: note.id, revision: 1, note: 'Local edit' })
  const edit = vi.spyOn(api, 'editNote').mockRejectedValue(new ApiError('Changed elsewhere', 409))
  await replayAnnotationEdits(notify)
  await replayAnnotationEdits(notify)
  expect(edit).toHaveBeenCalledExactlyOnceWith(note.id, 1, 'Local edit')
  expect(notify).toHaveBeenCalledExactlyOnceWith(expect.stringContaining('Your pending changes are still on this device'))
  expect(await read()).toMatchObject({ pending: 1, issue: expect.stringContaining('changed elsewhere'), items: [{ note: 'Local edit' }] })
})

it('keeps a create queued after losing the response and retries with the same UUID', async () => {
  const create = vi.spyOn(api, 'addAnnotation').mockRejectedValueOnce(new TypeError('Connection dropped')).mockResolvedValueOnce({ id: 9 })
  await saveAnnotation(entry, { entryId: entry.id, note: 'Local draft' })
  await replayAnnotationEdits(notify)
  expect(await read()).toMatchObject({ pending: 1, issue: undefined, items: [{ note: 'Local draft' }] })
  await replayAnnotationEdits(notify)
  expect(create).toHaveBeenCalledTimes(2)
  expect(create.mock.calls[0][0].clientId).toMatch(/^[a-f0-9-]{36}$/)
  expect(create.mock.calls[1][0]).toEqual(create.mock.calls[0][0])
  expect(notify).not.toHaveBeenCalled()
  expect(await read()).toMatchObject({ pending: 0, items: [{ id: 9, note: 'Local draft' }] })
})

it.each([false, true])('handles old unkeyed drafts with a prior send marker of %s', async creating => {
  await saveAnnotation(entry, { entryId: entry.id, note: 'Legacy draft' })
  await new Promise<void>((resolve, reject) => {
    const request = indexedDB.open('paper-offline-annotations')
    request.onerror = () => reject(request.error)
    request.onsuccess = () => {
      const db = request.result
      const tx = db.transaction('articles', 'readwrite')
      tx.oncomplete = () => { db.close(); resolve() }
      tx.onabort = () => { db.close(); reject(tx.error) }
      const store = tx.objectStore('articles')
      const read = store.get(entry.id)
      read.onsuccess = () => {
        const record = read.result
        delete record.changes[0].clientId
        record.creating = creating
        store.put(record)
      }
    }
  })

  const create = vi.spyOn(api, 'addAnnotation').mockResolvedValue({ id: 9 })
  await replayAnnotationEdits(notify)
  if (creating) {
    expect(create).not.toHaveBeenCalled()
    expect(await read()).toMatchObject({ pending: 1, issue: expect.stringContaining('could not confirm') })
  } else {
    expect(create).toHaveBeenCalledExactlyOnceWith({ entryId: entry.id, note: 'Legacy draft', clientId: expect.any(String) })
    expect(await read()).toMatchObject({ pending: 0, items: [{ id: 9, note: 'Legacy draft' }] })
  }
})

it('clears cached annotations and pending changes through the sign-out purge', async () => {
  vi.spyOn(api, 'annotations').mockResolvedValue([note])
  await refreshAnnotations(entry.id)
  await saveAnnotation(entry, { entryId: entry.id, note: 'Local draft' })
  setOfflineLocked(true)
  await clearOffline()
  await expect(read()).rejects.toThrow('Sign in before accessing notes')
  setOfflineLocked(false)
  expect(await read()).toMatchObject({ pending: 0, items: [] })
})
