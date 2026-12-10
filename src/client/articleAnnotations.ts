import { useCallback, useEffect, useLayoutEffect, useState, type RefObject } from 'react'
import type { Annotation, PassageAnchor } from '../shared/annotations'
import { api } from './api'
import { locatePassage, passageIndex, passageText } from './passage'

const empty: Annotation[] = []

export function useAnnotations(online: boolean, entryId: string) {
  const [version, setVersion] = useState(0)
  const [result, setResult] = useState<{ entryId: string; items: Annotation[]; error?: string }>()
  const refresh = useCallback(() => setVersion(value => value + 1), [])
  useEffect(() => {
    if (!online) { setResult(undefined); return }
    const controller = new AbortController()
    api.annotations(entryId, controller.signal).then(items => {
      if (!controller.signal.aborted) setResult({ entryId, items })
    }).catch(error => {
      if (!controller.signal.aborted) setResult({ entryId, items: [], error: error.message })
    })
    return () => controller.abort()
  }, [entryId, online, version])
  const current = online && result?.entryId === entryId ? result : undefined
  return { items: current?.items ?? empty, loading: online && !current, error: current?.error, refresh }
}

export function usePassageRanges(content: RefObject<HTMLDivElement | null>, items: Annotation[], body: PassageAnchor['body'], html: string) {
  const [found, setFound] = useState<Set<number>>(new Set())
  useLayoutEffect(() => {
    const root = content.current?.querySelector<HTMLElement>('.article-content')
    if (!root || !items.length) { setFound(new Set()); return }
    const projection = passageText(root)
    const index = passageIndex(projection.text)
    const matches = new Set<number>(), ranges: Range[] = []
    for (const item of items) {
      if (!item.anchor || item.parentId !== null) continue
      const position = locatePassage(index, body, item.anchor)
      const range = position && projection.range(position)
      if (range) { ranges.push(range); matches.add(item.id) }
    }
    setFound(matches)
    if (typeof Highlight !== 'undefined' && CSS.highlights) {
      CSS.highlights.set('paper-passages', new Highlight(...ranges))
      return () => { CSS.highlights.delete('paper-passages') }
    }
  }, [content, items, body, html])
  return found
}
