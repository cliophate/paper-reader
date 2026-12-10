import { useCallback, useEffect, useLayoutEffect, useRef, useState, type RefObject } from 'react'
import type { Annotation, PassageAnchor } from '../shared/annotations'
import { annotationChangeEvent, cachedAnnotations, refreshAnnotations } from './offlineQueue'
import { locatePassage, passageIndex, passageText } from './passage'

const empty: Annotation[] = []

export function useAnnotations(online: boolean, entryId: string) {
  const [version, setVersion] = useState(0)
  const [result, setResult] = useState<{ entryId: string; data?: Awaited<ReturnType<typeof cachedAnnotations>>; error?: string }>()
  const refresh = useCallback(() => setVersion(value => value + 1), [])
  useEffect(() => {
    const controller = new AbortController()
    const show = (data: Awaited<ReturnType<typeof cachedAnnotations>>) => {
      if (!controller.signal.aborted) setResult({ entryId, data })
    }
    const local = () => cachedAnnotations(entryId).then(show).catch(() => {})
    void local().then(() => {
      if (!online || controller.signal.aborted) return
      return refreshAnnotations(entryId, controller.signal).then(show).catch(error => {
        if (!controller.signal.aborted) setResult(current => ({ entryId, data: current?.entryId === entryId ? current.data : undefined, error: error.message }))
      })
    })
    window.addEventListener(annotationChangeEvent, local)
    return () => {
      controller.abort()
      window.removeEventListener(annotationChangeEvent, local)
    }
  }, [entryId, online, version])
  const current = result?.entryId === entryId ? result : undefined
  return { items: current?.data?.items ?? empty, pending: current?.data?.pending ?? 0, issue: current?.data?.issue,
    loading: online && !current, error: current?.error, refresh }
}

const noRanges = new Map<number, Range>()
export function usePassageRanges(content: RefObject<HTMLDivElement | null>, items: Annotation[], body: PassageAnchor['body'], html: string) {
  const [ranges, setRanges] = useState(noRanges)
  useLayoutEffect(() => {
    const root = content.current?.querySelector<HTMLElement>('.article-content')
    if (!root || !items.length) { setRanges(noRanges); return }
    const projection = passageText(root)
    const index = passageIndex(projection.text)
    const matches = new Map<number, Range>()
    for (const item of items) {
      if (!item.anchor || item.parentId !== null) continue
      const position = locatePassage(index, body, item.anchor)
      const range = position && projection.range(position)
      if (range) matches.set(item.id, range)
    }
    setRanges(matches)
    if (typeof Highlight !== 'undefined' && CSS.highlights) {
      CSS.highlights.set('paper-passages', new Highlight(...matches.values()))
      return () => { CSS.highlights.delete('paper-passages') }
    }
  }, [content, items, body, html])
  return ranges
}

export function usePassageJump(content: RefObject<HTMLDivElement | null>, target: number | undefined, range: Range | undefined, active: boolean) {
  const visited = useRef<number | undefined>(undefined)
  useEffect(() => {
    if (target === undefined) visited.current = undefined
    const scroll = content.current
    if (!active || !scroll || !range || visited.current === target) return
    let timer: ReturnType<typeof setTimeout> | undefined
    let frame = requestAnimationFrame(() => {
      frame = requestAnimationFrame(() => {
        if (!scroll.contains(range.startContainer)) return
        const rect = range.getClientRects()[0]
        if (!rect?.height) return
        visited.current = target
        scroll.scrollTo({ top: scroll.scrollTop + rect.top - scroll.getBoundingClientRect().top - scroll.clientHeight / 3,
          behavior: window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 'instant' : 'smooth' })
        if (typeof Highlight !== 'undefined' && CSS.highlights) {
          CSS.highlights.set('paper-passage-target', new Highlight(range))
          timer = setTimeout(() => CSS.highlights.delete('paper-passage-target'), 1800)
        }
      })
    })
    return () => {
      cancelAnimationFrame(frame)
      if (timer !== undefined) { clearTimeout(timer); CSS.highlights.delete('paper-passage-target') }
    }
  }, [active, content, range, target])
}
