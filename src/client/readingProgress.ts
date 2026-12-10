import { articleEditsLocked, queueArticleEdit } from './offlineQueue'
import { useEffect, useLayoutEffect, useRef, type RefObject } from 'react'
import { api } from './api'
import type { Entry } from './types'
interface Position { position: number; at: string }
const minimumVisitMs = 1500
function stored(): Record<string, Position> { try { return JSON.parse(localStorage.getItem('paper-reading-positions') || '{}') } catch { return {} } }
export function rememberPosition(id: string, position: number, at: string) {
  if (articleEditsLocked()) return
  const values = stored()
  values[id] = { position, at }
  const limited = Object.fromEntries(Object.entries(values).sort((a, b) => b[1].at.localeCompare(a[1].at)).slice(0, 200))
  try { localStorage.setItem('paper-reading-positions', JSON.stringify(limited)) } catch { /* IndexedDB also holds pending progress. */ }
}
export function useReadingProgress(entry: Entry | null, ref: RefObject<HTMLElement | null>, enabled: boolean, onRestore: () => void, onError: (message: string) => void) {
  const latest = useRef(entry)
  const restoredTop = useRef(0)
  latest.current = entry
  useLayoutEffect(() => {
    if (!entry || !enabled) return
    const scroll = ref.current?.querySelector<HTMLElement>('.article-scroll')
    if (!scroll) return
    const local = stored()[entry.id]
    const position = local && (!entry.lastReadAt || local.at > entry.lastReadAt) ? local.position : entry.readingPosition || 0
    const inset = window.matchMedia('(max-width: 1040px)').matches ? 96 : 0
    const restore = () => {
      scroll.scrollTop = inset + Math.max(0, scroll.scrollHeight - scroll.clientHeight - inset * 2) * position
      restoredTop.current = scroll.scrollTop
      // A restored position, including after fonts or images resize, is not a
      // reading gesture. Reset control visibility before its scroll event fires.
      onRestore()
    }
    restore()
    const frame = requestAnimationFrame(restore)
    // Web fonts, images and measured controls can grow the article after this
    // first layout. Keep the saved fraction until anything else moves the article.
    // Native scroll anchoring would move it first, so it waits until then.
    scroll.style.overflowAnchor = 'none'
    const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(restore)
    observer?.observe(scroll)
    for (const child of Array.from(scroll.children)) observer?.observe(child)
    const inputs = ['wheel', 'touchstart', 'pointerdown'] as const
    const moved = () => { if (Math.abs(scroll.scrollTop - restoredTop.current) > 1) release() }
    const release = () => {
      cancelAnimationFrame(frame)
      observer?.disconnect()
      scroll.style.overflowAnchor = ''
      scroll.removeEventListener('scroll', moved)
      for (const type of inputs) scroll.removeEventListener(type, release, true)
    }
    scroll.addEventListener('scroll', moved, { passive: true })
    for (const type of inputs) scroll.addEventListener(type, release, { capture: true, passive: true })
    return release
  }, [entry?.id, enabled, ref, onRestore])
  useEffect(() => {
    if (!entry || !enabled) return
    const scroll = ref.current?.querySelector<HTMLElement>('.article-scroll')
    if (!scroll) return
    const id = entry.id
    const openedAt = performance.now()
    let timer: ReturnType<typeof setTimeout> | undefined
    let position = entry.readingPosition || 0
    let dirty = false
    let scrolled = false
    let base = entry.lastReadAt ?? null
    const flush = () => {
      clearTimeout(timer)
      if (!dirty) return
      dirty = false
      rememberPosition(id, position, new Date().toISOString())
      if (typeof indexedDB === 'undefined' && navigator.onLine) {
        void api.saveProgress?.(id, position).catch(() => onError('Could not save the reading position.'))
      } else {
        void queueArticleEdit({ id, kind: 'progress', base, position })
          .catch(() => onError('Could not queue the reading position on this device.'))
      }
    }
    const inset = window.matchMedia('(max-width: 1040px)').matches ? 96 : 0
    const update = () => {
      if (!scrolled && Math.abs(scroll.scrollTop - restoredTop.current) <= 1) return
      scrolled = true
      const observed = latest.current?.id === id ? latest.current : entry
      base = observed.lastReadAt ?? null
      const maximum = scroll.scrollHeight - scroll.clientHeight - inset * 2
      position = maximum > 0 ? Math.max(0, Math.min(1, (scroll.scrollTop - inset) / maximum)) : 1
      dirty = true; clearTimeout(timer); timer = setTimeout(flush, 800)
    }
    // A visit belongs in recent reading even before the first scroll.
    dirty = true; const local = stored()[id]; position = local && (!entry.lastReadAt || local.at > entry.lastReadAt) ? local.position : entry.readingPosition || 0
    timer = setTimeout(flush, minimumVisitMs)
    scroll.addEventListener('scroll', update, { passive: true })
    const flushVisit = () => { if (scrolled || performance.now() - openedAt >= minimumVisitMs) flush() }
    window.addEventListener('pagehide', flushVisit)
    const visibility = () => { if (document.hidden) flushVisit() }
    document.addEventListener('visibilitychange', visibility)
    return () => {
      scroll.removeEventListener('scroll', update)
      window.removeEventListener('pagehide', flushVisit)
      document.removeEventListener('visibilitychange', visibility)
      clearTimeout(timer)
      flushVisit()
    }
  }, [entry?.id, enabled, ref])
}
