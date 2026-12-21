import { useEffect, useEffectEvent, useRef, useState, type MouseEventHandler } from 'react'
import type { BriefingDetail, BriefingGenerationStatus, BriefingKind, BriefingSource, BriefingSummary } from '../../shared/briefings'
import { api, ApiError } from '../api'
import { loadBriefingDetail, loadBriefingList } from '../offline'
import { Icon } from './Icon'
import { Modal } from './Modal'

export function BriefingLibrary({ onBack, onOpenEntry, onMarkedRead, onNavigate, refreshKey, online, generationAvailable, onGenerated, unreadCount, onMarkedAllRead }: {
  onBack: () => void; onOpenEntry: (id: string) => void; onMarkedRead: (ids: string[]) => void; onNavigate?: MouseEventHandler<HTMLAnchorElement>; refreshKey: number
  online: boolean; generationAvailable: boolean; onGenerated: () => void; unreadCount?: number; onMarkedAllRead?: () => void
}) {
  const [briefings, setBriefings] = useState<BriefingSummary[]>([])
  const [selectedId, setSelectedId] = useState('')
  const [detail, setDetail] = useState<BriefingDetail | null>(null)
  const [loading, setLoading] = useState(true)
  const [detailLoading, setDetailLoading] = useState(false)
  const [feedbackPending, setFeedbackPending] = useState(false)
  const [error, setError] = useState('')
  const [detailError, setDetailError] = useState('')
  const [retry, setRetry] = useState(0)
  const [confirming, setConfirming] = useState(false)
  const [readPending, setReadPending] = useState(false)
  const [readError, setReadError] = useState('')
  const [confirmingAll, setConfirmingAll] = useState(false)
  const [markAllPending, setMarkAllPending] = useState(false)
  const [markAllError, setMarkAllError] = useState('')
  const [kind, setKind] = useState<BriefingKind>('morning')
  const [job, setJob] = useState<BriefingGenerationStatus>({ status: 'idle' })
  const [starting, setStarting] = useState(false)
  const [generationError, setGenerationError] = useState('')
  const [checkJob, setCheckJob] = useState(0)
  const mutation = useRef(0)
  const lastCompleted = useRef('')
  const generated = useEffectEvent(() => {
    setRetry(value => value + 1)
    onGenerated()
  })
  const trackingJob = useEffectEvent(() => job.status === 'running')

  useEffect(() => {
    if (!online || !generationAvailable) return
    let controller: AbortController | undefined
    let timer: ReturnType<typeof setTimeout> | undefined
    const stop = () => { controller?.abort(); clearTimeout(timer) }
    const check = async () => {
      stop()
      if (document.visibilityState === 'hidden') return
      controller = new AbortController()
      const { signal } = controller
      try {
        const status = await api.briefingGenerationStatus(signal)
        if (signal.aborted) return
        setJob(status)
        setGenerationError('')
        if (status.status === 'running') timer = setTimeout(check, 2000)
        if (status.status === 'completed' && status.jobId !== lastCompleted.current) {
          lastCompleted.current = status.jobId
          generated()
        }
      } catch {
        if (signal.aborted) return
        setGenerationError('Could not check briefing generation.')
        // A temporary connection failure shouldn't stop tracking a running job.
        if (trackingJob()) timer = setTimeout(check, 2000)
      }
    }
    void check()
    document.addEventListener('visibilitychange', check)
    return () => { stop(); document.removeEventListener('visibilitychange', check) }
  }, [online, generationAvailable, checkJob])

  const generate = async () => {
    setStarting(true)
    setGenerationError('')
    try {
      setJob(await api.generateBriefing(kind))
      setCheckJob(value => value + 1)
    } catch (reason) {
      if (reason instanceof ApiError && reason.status === 409) setCheckJob(value => value + 1)
      setGenerationError(reason instanceof Error ? reason.message : 'Could not start briefing generation.')
    } finally { setStarting(false) }
  }

  useEffect(() => {
    const controller = new AbortController()
    const { signal } = controller
    const generation = mutation.current
    setError('')
    loadBriefingList(online, signal).then(items => {
      if (signal.aborted || generation !== mutation.current) return
      setBriefings(items)
      setSelectedId(current => items.some(item => item.id === current) ? current
        : !window.matchMedia('(max-width: 1040px)').matches ? items[0]?.id || '' : '')
    }).catch(reason => { if (!signal.aborted) setError(reason.message) }).finally(() => { if (!signal.aborted) setLoading(false) })
    return () => controller.abort()
  }, [online, retry, refreshKey])

  useEffect(() => {
    if (!selectedId) { setDetail(null); return }
    const controller = new AbortController()
    const { signal } = controller
    const generation = mutation.current
    setDetail(current => current?.id === selectedId ? current : null)
    setDetailLoading(true)
    setDetailError('')
    loadBriefingDetail(selectedId, online, signal).then(item => {
      if (!signal.aborted && generation === mutation.current) setDetail(item ?? null)
    }).catch(reason => { if (!signal.aborted && generation === mutation.current) setDetailError(reason.message) })
      .finally(() => { if (!signal.aborted) setDetailLoading(false) })
    return () => controller.abort()
  }, [online, selectedId, retry, refreshKey])

  const sendFeedback = async (feedback: 'useful' | 'too_broad' | 'missed') => {
    if (!online || !detail || feedbackPending) return
    const id = detail.id
    setFeedbackPending(true)
    try {
      await api.briefingFeedback(id, feedback)
      setDetail(current => current?.id === id ? { ...current, feedback } : current)
      setBriefings(current => current.map(item => item.id === id ? { ...item, feedback } : item))
      setRetry(value => value + 1)
    } catch (reason) { setError(reason instanceof Error ? reason.message : 'Could not save feedback') }
    finally { setFeedbackPending(false) }
  }

  const markRead = async () => {
    if (!online || !detail || readPending) return
    const id = detail.id
    mutation.current++
    setReadPending(true); setReadError('')
    try {
      const result = await api.markBriefingRead(id)
      mutation.current++
      setDetail(current => current?.id === id ? result.briefing : current)
      setBriefings(current => current.map(item => item.id === id ? result.briefing : item))
      setConfirming(false)
      onMarkedRead(result.sourceIds)
    } catch (reason) { setReadError(reason instanceof Error ? reason.message : 'Could not mark this briefing read. Please try again.') }
    finally { setReadPending(false) }
  }

  const markAllRead = async () => {
    if (!online || markAllPending) return
    mutation.current++
    setMarkAllPending(true); setMarkAllError('')
    try {
      const result = await api.markAllBriefingsRead()
      mutation.current++
      const acknowledge = <T extends BriefingSummary>(item: T): T => item.acknowledgedAt ? item
        : { ...item, acknowledgedAt: result.acknowledgedAt, status: item.status === 'delivered' ? 'acknowledged' : item.status }
      setBriefings(current => current.map(acknowledge))
      setDetail(current => current ? acknowledge(current) : current)
      setConfirmingAll(false)
      onMarkedAllRead?.()
      setRetry(value => value + 1)
    } catch (reason) { setMarkAllError(reason instanceof Error ? reason.message : 'Could not mark briefings read. Please try again.') }
    finally { setMarkAllPending(false) }
  }

  const unreadBriefings = unreadCount ?? briefings.filter(item => !item.acknowledgedAt).length
  const complete = Boolean(detail?.acknowledgedAt && !detail.unreadCount)
  return <section className={`briefing-library panel ${selectedId ? 'has-selection' : ''}`}>
    <div className="briefing-list">
      <header><button className="briefing-library-back mobile-back icon-button" onClick={onBack} aria-label="Back to sources"><Icon name="back" /></button><h1>Briefings</h1><span>{briefings.length}</span>
        {unreadBriefings > 0 && <button className="briefing-mark-all" disabled={!online || markAllPending || readPending} onClick={() => { setMarkAllError(''); setConfirmingAll(true) }}>Mark all read</button>}</header>
      <div className="briefing-generate">
        <fieldset disabled={!online || !generationAvailable || starting || job.status === 'running'}>
          <select aria-label="Briefing edition" value={kind} onChange={event => setKind(event.target.value === 'evening' ? 'evening' : 'morning')}>
            <option value="morning">Morning</option><option value="evening">Evening</option>
          </select>
          <button onClick={() => void generate()}>Generate briefing</button>
        </fieldset>
        <div role="status">{!online ? 'Offline. You can read briefings saved on this device.'
          : starting ? 'Starting briefing...'
          : job.status === 'running' ? `Generating ${job.kind} briefing...`
          : job.status === 'completed' ? 'Briefing ready.'
          : !generationAvailable ? 'Enable AI briefings in Settings to generate an edition.' : ''}</div>
        {online && (generationError || job.status === 'failed') && <p className="form-error" role="alert">{generationError || (job.status === 'failed' && job.error)}</p>}
      </div>
      {error && <p className="form-error" role="alert">{error} <button onClick={() => setRetry(value => value + 1)}>Retry</button></p>}
      {loading && <p className="briefing-empty">Loading briefings</p>}
      {!error && !loading && !briefings.length && <div className="briefing-empty"><h2>{online ? 'No briefings yet' : 'No briefings saved offline'}</h2></div>}
      {briefings.map(item => <button key={item.id} className={selectedId === item.id ? 'active' : ''} disabled={readPending || markAllPending} onClick={() => { setSelectedId(item.id); setReadError('') }}>
        <span className="briefing-kind">{item.kind}</span><strong>{briefingTitle(item.subject)}</strong>
        <span className="briefing-delivery">{deliveryStatus(item)}</span>
        <span className={`briefing-status ${item.acknowledgedAt ? 'is-read' : ''}`}>{briefingStatus(item)}</span>
        <time>{formatDate(item.createdAt)}</time>
      </button>)}
    </div>
    <div className="briefing-preview">
      {detailLoading && !detail ? <p role="status">Loading briefing...</p> : detail ? <>
        <div className="briefing-preview-bar">
          <button className="briefing-back icon-button" disabled={readPending || markAllPending} onClick={() => setSelectedId('')} aria-label="Back to briefings"><Icon name="back" /></button>
          <div className="briefing-preview-title"><strong>{briefingTitle(detail.subject)}</strong><span>{deliveryStatus(detail)} · {detail.entryCount} source {detail.entryCount === 1 ? 'story' : 'stories'} · {briefingStatus(detail)}</span></div>
          {online && <div className="briefing-feedback" aria-label="Briefing feedback"><span>Was this useful?</span><button className={detail.feedback === 'useful' ? 'active' : ''} disabled={feedbackPending} onClick={() => void sendFeedback('useful')}>Yes</button><button className={detail.feedback === 'too_broad' ? 'active' : ''} disabled={feedbackPending} onClick={() => void sendFeedback('too_broad')}>Too much</button><button className={detail.feedback === 'missed' ? 'active' : ''} disabled={feedbackPending} onClick={() => void sendFeedback('missed')}>Missed</button></div>}
        </div>
        {!online && <div className="offline-banner" role="status">Offline. Reading a saved briefing.</div>}
        {detailError && <p className="form-error" role="alert">{detailError} <button onClick={() => setRetry(value => value + 1)}>Retry</button></p>}
        <div className="briefing-content-scroll"><BriefingContent detail={detail} onOpenEntry={onOpenEntry} onNavigate={onNavigate} /></div>
        <div className="briefing-read-bar">
          <p role="status">{detail.acknowledgedAt ? 'Briefing marked read. ' : ''}{sourceReadStatus(detail)}</p>
          <button className="briefing-read-button" disabled={!online || readPending || markAllPending || complete} onClick={() => { setReadError(''); setConfirming(true) }}><Icon name={complete ? 'check' : 'archive'} />{complete ? 'Briefing read' : 'Mark briefing read'}</button>
        </div>
      </> : selectedId ? <div className="briefing-empty">
        <button className="briefing-back icon-button" onClick={() => setSelectedId('')} aria-label="Back to briefings"><Icon name="back" /></button>
        {online ? <p role="alert">{detailError || 'Paper could not open this briefing.'} <button onClick={() => setRetry(value => value + 1)}>Retry</button></p>
          : <p role="status">This briefing is unavailable offline. Open it while online to save a copy.</p>}
      </div> : <div className="briefing-empty"><h2>Select a briefing</h2></div>}
    </div>
    {confirming && detail && <Modal title="Mark briefing read?" className="briefing-read-dialog" busy={readPending} onClose={() => setConfirming(false)}>
      <p>{detail.unreadCount ? `${detail.unreadCount} unread source ${detail.unreadCount === 1 ? 'story will' : 'stories will'} be marked read.` : 'The available source stories are already read. Confirm to mark the briefing read too.'}</p>
      <p className="muted">This applies to the stories represented in this briefing.</p>
      <ul className="briefing-confirm-sources">{detail.sources.filter(source => representedIds(detail).has(source.id)).map(source => <li key={source.id}><span>{source.title}</span><span>{source.read ? 'Read' : 'Unread'}</span></li>)}</ul>
      {detail.missingCount > 0 && <p className="muted">{detail.missingCount} source {detail.missingCount === 1 ? 'story is' : 'stories are'} no longer available. Paper will mark the remaining stories and this briefing read.</p>}
      {readError && <p className="form-error" role="alert">{readError}</p>}
      <div className="briefing-dialog-actions"><button disabled={readPending} onClick={() => setConfirming(false)}>Cancel</button><button className="briefing-read-button" disabled={!online || readPending} onClick={() => void markRead()}>{readPending ? 'Marking read...' : 'Mark briefing and stories read'}</button></div>
    </Modal>}
    {confirmingAll && <Modal title="Mark all briefings read?" className="briefing-read-dialog" busy={markAllPending} onClose={() => setConfirmingAll(false)}>
      <p>Mark {unreadBriefings.toLocaleString()} unread {unreadBriefings === 1 ? 'briefing' : 'briefings'} as read?</p>
      <p className="muted">Source articles stay unread.</p>
      {markAllError && <p className="form-error" role="alert">{markAllError}</p>}
      <div className="briefing-dialog-actions"><button disabled={markAllPending} onClick={() => setConfirmingAll(false)}>Cancel</button><button className="briefing-read-button" disabled={!online || markAllPending} onClick={() => void markAllRead()}>{markAllPending ? 'Marking read...' : 'Mark all briefings read'}</button></div>
    </Modal>}
  </section>
}

function representedIds(detail: BriefingDetail) {
  return new Set(detail.sourceIds)
}

function BriefingContent({ detail, onOpenEntry, onNavigate }: { detail: BriefingDetail; onOpenEntry: (id: string) => void; onNavigate?: MouseEventHandler<HTMLAnchorElement> }) {
  const sources = new Map(detail.sources.map(source => [source.id, source]))
  const news = [...detail.selection.news].sort((a, b) => Number(b.role === 'lead') - Number(a.role === 'lead'))
  const empty = !news.length && !detail.selection.worthNoticing.length && !detail.selection.social.length
  return <article className="briefing-document" aria-label="Briefing content">
    <header><p className="briefing-edition">Paper · {detail.kind} edition</p><h1>{detail.kind === 'morning' ? 'Your morning briefing' : 'Your evening briefing'}</h1><time>{formatDate(detail.createdAt)}</time></header>
    {empty && <p>Nothing cleared the bar for this briefing.</p>}
    {detail.selection.intro && <p className="briefing-intro">{detail.selection.intro}</p>}
    {news.map((item, index) => {
      const bullets = item.role === 'lead' ? [] : item.bullets || []
      const lead = item.role === 'lead' || (index === 0 && !bullets.length)
      const url = !bullets.length && imageUrl(sources.get(item.imageEntryId || '')?.thumbnailUrl)
      const image = url && <img key={url} className="briefing-story-image" src={url} alt="" loading="lazy" onError={event => { event.currentTarget.hidden = true }} />
      const cited = new Set(item.entryIds)
      const background = new Set((item.backgroundEntryIds || []).filter(id => !cited.has(id)))
      const sourceId = `briefing-news-${index + 1}-sources`
      const sourceLabel = `Based on ${cited.size} ${cited.size === 1 ? 'source' : 'sources'}`
      return <section className={`briefing-story ${lead ? 'is-lead' : ''}`} key={index}>
        {lead && image}
        <h2>{item.headline}</h2>
        {!lead && image}
        {bullets.length ? <ul className="briefing-bullets">{bullets.map((line, index) => <li key={index}>{line}</li>)}</ul> : <p>{item.summary}</p>}
        <p className="briefing-source-count">{cited.size ? <a href={`#${sourceId}`}>{sourceLabel}</a> : sourceLabel}</p>
        <SourceStories id={sourceId} ids={item.entryIds} sources={sources} onOpenEntry={onOpenEntry} />
        {background.size > 0 && <>
          <p className="briefing-source-count"><a href={`#${sourceId}-background`}>{background.size} background {background.size === 1 ? 'source' : 'sources'}</a></p>
          <SourceStories id={`${sourceId}-background`} ids={[...background]} sources={sources} onOpenEntry={onOpenEntry} />
        </>}
        {item.collectionId && <p className="briefing-pulse-link"><a href={`/pulse?collection=${encodeURIComponent(item.collectionId)}&filter=new`} onClick={onNavigate}>Follow this story in Pulse</a></p>}
      </section>
    })}
    {detail.selection.worthNoticing.length > 0 && <section className="briefing-section"><h2>Worth noticing</h2>{detail.selection.worthNoticing.map(item => <div className="briefing-story" key={item.entryId}><SourceStories ids={[item.entryId]} sources={sources} onOpenEntry={onOpenEntry} /><p>{item.summary || item.reason}</p></div>)}</section>}
    {detail.selection.social.length > 0 && <section className="briefing-section"><h2>Seen in the feeds</h2>{detail.selection.social.map(item => {
      const source = sources.get(item.entryId)
      const original = source && ['x', 'threads', 'bluesky', 'mastodon'].includes(source.kind) && source.text.length <= 700 ? source.text : ''
      return <div className="briefing-story" key={item.entryId}>{source?.author && <h3>{source.author}</h3>}<p>{original || item.summary || source?.text}</p><SourceStories ids={[item.entryId]} sources={sources} onOpenEntry={onOpenEntry} /></div>
    })}</section>}
  </article>
}

function SourceStories({ id, ids, sources, onOpenEntry }: { id?: string; ids: string[]; sources: Map<string, BriefingSource>; onOpenEntry: (id: string) => void }) {
  return <ul id={id} tabIndex={id ? -1 : undefined} className="briefing-source-stories">{[...new Set(ids)].map(id => {
    const source = sources.get(id)
    return <li key={id} data-entry-id={id} data-read={source?.read}>
      {source ? <><div><button onClick={() => onOpenEntry(id)}>{source.title}</button><span>{source.feedTitle}</span></div><span className={`briefing-source-state ${source.read ? 'is-read' : ''}`}>{source.read ? 'Read' : 'Unread'}</span></>
        : <span>Source story is no longer available.</span>}
    </li>
  })}</ul>
}

function briefingTitle(subject: string) {
  return subject.replace(/^(?:Paper (?:morning|evening)(?: briefing)?|(?:Morning|Evening) Paper Briefing) \| /i, '')
}

function briefingStatus(item: BriefingSummary) {
  if (item.unreadCount) return item.acknowledgedAt ? `Read · ${item.unreadCount} unread` : `${item.unreadCount} unread`
  return item.acknowledgedAt ? 'Read' : 'Source stories read'
}

function deliveryStatus(item: BriefingSummary) {
  return item.deliveredAt || item.status === 'delivered' ? 'Delivered' : 'Generated'
}

function sourceReadStatus(item: BriefingSummary) {
  if (item.missingCount) return `${item.entryCount - item.unreadCount - item.missingCount} read · ${item.unreadCount} unread · ${item.missingCount} unavailable`
  if (item.unreadCount) return `${item.unreadCount} of ${item.entryCount} source stories unread`
  return item.entryCount ? `All ${item.entryCount} source ${item.entryCount === 1 ? 'story is' : 'stories are'} read.` : 'No source stories in this briefing.'
}

function formatDate(value: string) {
  const date = new Date(value)
  return Number.isFinite(date.getTime()) ? new Intl.DateTimeFormat('en-GB', { dateStyle: 'long', timeStyle: 'short' }).format(date) : 'Date unavailable'
}

function imageUrl(value?: string) {
  try { const url = new URL(value || '', window.location.origin); return value && ['http:', 'https:'].includes(url.protocol) ? url.href : undefined }
  catch { return undefined }
}
