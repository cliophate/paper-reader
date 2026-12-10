import { useState } from 'react'
import { createPortal } from 'react-dom'
import type { ArticleLabel, LabelSummary } from '../../shared/article-labels'
import { api } from '../api'
import type { StreamRef } from '../types'
import { Icon } from './Icon'
import { Modal } from './Modal'

export function LabelSources({ labels, active, online, onOpen, onChanged }: {
  labels: LabelSummary[]; active: string; online: boolean;
  onOpen: (stream: StreamRef) => void; onChanged: () => Promise<unknown>
}) {
  const [editor, setEditor] = useState<ArticleLabel | 'new' | null>(null)
  return <>
    <div className="label-sources-heading"><span>Labels</span><button className="icon-button" aria-label="Create label" disabled={!online} onClick={() => setEditor('new')}><Icon name="plus" /></button></div>
    {labels.map(label => <div className="label-source-row" key={label.id}>
      <button className={'source-row' + (active === String(label.id) ? ' active' : '')} onClick={() => onOpen({ kind: 'label', id: String(label.id), title: label.title })}>
        <span className="source-label">{label.title}</span><span className="source-count" title="Unread articles">{label.unreadCount || ''}</span>
      </button>
      <button className="icon-button" aria-label={'Edit label ' + label.title} disabled={!online} onClick={() => setEditor(label)}><Icon name="edit" /></button>
    </div>)}
    {editor && createPortal(<LabelEditor label={editor === 'new' ? undefined : editor}
      onClose={() => setEditor(null)} onChanged={onChanged} />, document.body)}
  </>
}

function LabelEditor({ label, onClose, onChanged }: {
  label?: ArticleLabel; onClose: () => void; onChanged: () => Promise<unknown>
}) {
  const [title, setTitle] = useState(label?.title ?? '')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  async function change(action: () => Promise<unknown>) {
    setBusy(true)
    setError('')
    try { await action() }
    catch (reason) { setError((reason as Error).message); setBusy(false); return }
    onClose()
    void onChanged().catch(() => {})
  }
  return <Modal title={label ? 'Edit label' : 'Create label'} onClose={onClose} busy={busy} className="view-editor">
    <form onSubmit={event => { event.preventDefault(); void change(() => api.saveLabel(title.trim(), label?.id)) }}>
      <fieldset disabled={busy}>
        <label>Name<input required maxLength={120} value={title} onChange={event => setTitle(event.target.value)} /></label>
        {error && <span className="form-error" role="alert">{error}</span>}
        <div className="view-editor-actions">
          <button type="submit" disabled={!title.trim()}>Save label</button>
          <button type="button" onClick={onClose}>Cancel</button>
          {label && <button type="button" onClick={() => {
            if (window.confirm(`Delete “${label.title}” from all articles?`)) void change(() => api.deleteLabel(label.id))
          }}>Delete label</button>}
        </div>
      </fieldset>
    </form>
  </Modal>
}

export function ArticleLabelControls({ entryId, assigned = [], labels, online, onChanged }: {
  entryId: string; assigned?: ArticleLabel[]; labels?: LabelSummary[]; online: boolean;
  onChanged: (entryId: string, labels: ArticleLabel[]) => void
}) {
  const [expanded, setExpanded] = useState(false)
  const [choice, setChoice] = useState('')
  const [title, setTitle] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const available = labels?.filter(label => !assigned.some(item => item.id === label.id)) ?? []
  const create = choice === 'new' || !available.length
  async function change(action: () => Promise<{ labels: ArticleLabel[] }>) {
    setBusy(true)
    setError('')
    try {
      onChanged(entryId, (await action()).labels)
      setExpanded(false)
      setChoice('')
      setTitle('')
    } catch (reason) { setError((reason as Error).message) }
    finally { setBusy(false) }
  }
  if (!assigned.length && (!online || !labels)) return null
  return <div className="article-labels" aria-label="Article labels" role="group">
    {assigned.map(label => <span className="article-label" key={label.id}>{label.title}
      {online && labels && <button type="button" disabled={busy} aria-label={'Remove label ' + label.title}
        onClick={() => void change(() => api.detachLabel(entryId, label.id))}><Icon name="close" /></button>}
    </span>)}
    {online && labels && <button type="button" className="article-label" disabled={busy} aria-expanded={expanded}
      onClick={() => { setExpanded(!expanded); setError('') }}><Icon name="plus" />Add label</button>}
    {expanded && online && <form onSubmit={event => {
      event.preventDefault()
      void change(() => api.attachLabel(entryId, create ? { title: title.trim() } : { labelId: Number(choice) }))
    }}>
      {available.length > 0 && <select aria-label="Choose label" disabled={busy} value={choice} onChange={event => setChoice(event.target.value)}>
        <option value="">Choose label</option>
        {available.map(label => <option key={label.id} value={label.id}>{label.title}</option>)}
        <option value="new">New label</option>
      </select>}
      {create && <input aria-label="New label name" placeholder="New label name" required maxLength={120} disabled={busy}
        value={title} onChange={event => setTitle(event.target.value)} />}
      <button type="submit" disabled={busy || (create ? !title.trim() : !choice)}>Add</button>
    </form>}
    {error && <span className="form-error" role="alert">{error}</span>}
  </div>
}
