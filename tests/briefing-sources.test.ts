import { describe, expect, it, vi } from 'vitest'
import { checkBriefingSources } from '../src/server/briefing-sources.js'
import { selectionEntries, validateSelection } from '../src/server/briefing.js'
import { renderBriefing } from '../src/server/email.js'
import type { BriefingSelection, Entry } from '../src/server/types.js'

const titles = [
  "What OpenAI's latest controversy tells us about the future of math",
  'GOG brings back big box PC games, one printable template at a time',
  'OpenAI researcher allegedly pressured mathematician to drop Anthropic co-author from math breakthrough paper',
  "After Decades Of Making Us Play As Men, GTA 6's Lucia Has A Lot To Prove",
  'OpenAI Just Claimed a Huge Math Discovery. Some Academics Are Crying Foul',
]
const entries = new Map(titles.map((title, index) => {
  const id = String(index)
  return [id, { id, title, url: `https://source${id}.example/story`, feedTitle: `Source ${id}`, contentHtml: `<p>${title}</p>`, thumbnailUrl: `https://source${id}.example/image.jpg` } as Entry]
}))
const selection: BriefingSelection = {
  intro: 'An opening about these stories.',
  news: [{ headline: 'OpenAI math claim sparks a dispute over credit', summary: 'Academics dispute the attribution of an OpenAI mathematics result.', entryIds: [...entries.keys()], role: 'lead', imageEntryId: '1' }],
  worthNoticing: [], social: [],
}
const decisions = { decisions: [...entries.keys()].map(id => ({ id, relevant: ['0', '2', '4'].includes(id) })) }
const verdict = (supported: boolean, raw = decisions, reason = '') => ({ ...raw, supported, reason })
const allRelevant = { decisions: [...entries.keys()].map(id => ({ id, relevant: true })) }
const repaired = { headline: 'OpenAI math claim sparks a credit dispute', summary: 'Academics dispute who deserves credit for an OpenAI mathematics result.', bullets: [] }

describe('briefing source checks', () => {
  it.each(['verification', 'repair', 'second verification'])('stops waiting for a pending %s on cancellation', async stage => {
    const controller = new AbortController()
    const model = vi.fn().mockReturnValue(new Promise(() => {}))
    if (stage !== 'verification') model.mockResolvedValueOnce(verdict(false, decisions, 'Unsupported claim.'))
    if (stage === 'second verification') model.mockResolvedValueOnce(repaired)
    const result = checkBriefingSources(selection, entries, model, new Map(), controller.signal)
    const rejected = expect(result).rejects.toThrow('Synthetic cancellation')
    await vi.waitFor(() => expect(model).toHaveBeenCalledTimes(stage === 'verification' ? 1 : stage === 'repair' ? 2 : 3))
    controller.abort(new Error('Synthetic cancellation'))
    await rejected
  })

  it('propagates cancellation instead of saving a partially checked selection', async () => {
    const controller = new AbortController()
    const model = vi.fn(async () => { controller.abort(); throw new Error('cancelled') })
    await expect(checkBriefingSources(selection, entries, model, new Map(), controller.signal)).rejects.toThrow()
    expect(model).toHaveBeenCalledTimes(1)
  })

  it('verifies each story with one call and keeps a story whose sources all pass', async () => {
    const model = vi.fn().mockResolvedValueOnce(verdict(true, allRelevant))
    expect(await checkBriefingSources(selection, entries, model)).toEqual(selection)
    expect(model).toHaveBeenCalledTimes(1)
  })

  it('repairs a story once from the surviving sources, removes GOG and GTA, and re-verifies', async () => {
    const survivors = { decisions: decisions.decisions.filter(d => d.relevant) }
    const model = vi.fn().mockResolvedValueOnce(verdict(true))
      .mockResolvedValueOnce(repaired).mockResolvedValueOnce(verdict(true, { decisions: survivors.decisions.map(d => ({ ...d, relevant: true })) }))
    const checked = await checkBriefingSources(selection, entries, model)
    expect(model).toHaveBeenCalledTimes(3)
    expect((model.mock.calls[1][1] as { sources: Array<{ id: string }> }).sources.map(s => s.id)).toEqual(['0', '2', '4'])
    expect((model.mock.calls[2][1] as { sources: Array<{ id: string }>; newSourceIds: string[]; headline: string }).sources.map(s => s.id)).toEqual(['0', '2', '4'])
    expect((model.mock.calls[2][1] as { newSourceIds: string[] }).newSourceIds).toEqual(['0', '2', '4'])
    expect((model.mock.calls[2][1] as { headline: string }).headline).toBe(repaired.headline)
    expect(checked.news[0]).toMatchObject({ headline: repaired.headline, summary: repaired.summary, entryIds: ['0', '2', '4'], role: 'lead', imageEntryId: '' })
    expect(checked.intro).toBe('')
    expect(selectionEntries(checked).map(e => e.id)).toEqual(['0', '2', '4'])
    const email = renderBriefing({ kind: 'morning', cutoff: new Date(), selection: checked, entries, confirmUrl: 'https://paper.example/confirm' })
    for (const id of ['0', '2', '4']) expect(email.html).toContain(entries.get(id)!.url)
    for (const id of ['1', '3']) {
      expect(email.html).not.toContain(entries.get(id)!.url)
      expect(email.text).not.toContain(entries.get(id)!.url)
    }
    expect(selection.news[0].entryIds).toHaveLength(5)
  })

  it('repairs an unsupported story with all sources relevant', async () => {
    const model = vi.fn().mockResolvedValueOnce(verdict(false, allRelevant, 'One figure is unsupported.')).mockResolvedValueOnce(repaired).mockResolvedValueOnce(verdict(true, allRelevant))
    const checked = await checkBriefingSources(selection, entries, model)
    expect(model.mock.calls[1][1]).toMatchObject({ problem: 'One figure is unsupported.', role: 'lead' })
    expect(checked.news[0]).toMatchObject({ headline: repaired.headline, entryIds: [...entries.keys()] })
  })

  it('drops the story, and the opening, when the repair is still unsupported', async () => {
    const model = vi.fn().mockResolvedValueOnce(verdict(false)).mockResolvedValueOnce(repaired).mockResolvedValueOnce(verdict(false, { decisions: decisions.decisions.filter(d => d.relevant) }))
    const result = await checkBriefingSources(selection, entries, model)
    expect(model).toHaveBeenCalledTimes(3)
    expect(result.news).toEqual([])
    expect(result.intro).toBe('')
    expect(selectionEntries(result)).toEqual([])
  })

  it('attempts exactly one repair and never loops', async () => {
    const model = vi.fn().mockResolvedValueOnce(verdict(false)).mockResolvedValueOnce(repaired).mockResolvedValue(verdict(false))
    await checkBriefingSources(selection, entries, model)
    expect(model).toHaveBeenCalledTimes(3)
  })

  it('omits a story with no relevant new source without a repair', async () => {
    const model = vi.fn().mockResolvedValueOnce(verdict(true, { decisions: [...entries.keys()].map(id => ({ id, relevant: false })) }))
    expect((await checkBriefingSources(selection, entries, model)).news).toEqual([])
    expect(model).toHaveBeenCalledTimes(1)
  })

  it('skips the repair when the quota cannot cover it', async () => {
    const model = vi.fn().mockResolvedValueOnce(verdict(false))
    expect((await checkBriefingSources(selection, entries, model, new Map(), undefined, { canRepair: () => false })).news).toEqual([])
    expect(model).toHaveBeenCalledTimes(1)
  })

  it('keeps an already-supported story with trimmed sources when repair quota is unavailable', async () => {
    const model = vi.fn().mockResolvedValueOnce(verdict(true))
    const checked = await checkBriefingSources(selection, entries, model, new Map(), undefined, { canRepair: () => false })
    expect(checked.news).toHaveLength(1)
    expect(checked.news[0].entryIds).toEqual(['0', '2', '4'])
    expect(checked.intro).toBe('')
    expect(model).toHaveBeenCalledTimes(1)
  })

  it('rejects an unusable rewrite', async () => {
    const model = vi.fn().mockResolvedValueOnce(verdict(false)).mockResolvedValueOnce({ headline: '', summary: '', bullets: [] })
    expect((await checkBriefingSources(selection, entries, model)).news).toEqual([])
    expect(model).toHaveBeenCalledTimes(2)
  })

  it('rewrites a brief as bullets when the repair returns at least two lines', async () => {
    const brief = { ...selection, news: [{ ...selection.news[0], role: 'brief' as const, summary: '', bullets: ['A claim.', 'Another claim.'] }] }
    const model = vi.fn().mockResolvedValueOnce(verdict(false, allRelevant)).mockResolvedValueOnce({ headline: 'Short', summary: '', bullets: ['Academics dispute credit.', 'OpenAI has not responded.'] })
      .mockResolvedValueOnce(verdict(true, allRelevant))
    const checked = await checkBriefingSources(brief, entries, model)
    expect(checked.news[0]).toMatchObject({ headline: 'Short', summary: '', bullets: ['Academics dispute credit.', 'OpenAI has not responded.'] })
    expect(checked.intro).toBe('')
  })

  it('clears the opening when a repaired brief keeps its headline and sources but changes bullets', async () => {
    const brief = { ...selection, news: [{ ...selection.news[0], role: 'brief' as const, summary: '', bullets: ['Old claim.', 'Second claim.'] }] }
    const model = vi.fn().mockResolvedValueOnce(verdict(false, allRelevant))
      .mockResolvedValueOnce({ headline: brief.news[0].headline, summary: '', bullets: ['Supported claim.', 'Second claim.'] })
      .mockResolvedValueOnce(verdict(true, allRelevant))
    const checked = await checkBriefingSources(brief, entries, model)
    expect(checked.news[0].bullets).toEqual(['Supported claim.', 'Second claim.'])
    expect(checked.intro).toBe('')
  })

  it.each([
    null,
    { decisions: [{ id: '0', relevant: true }], supported: true, reason: '' },
    { decisions: [...decisions.decisions.slice(0, 4), { id: 'unknown', relevant: true }], supported: true, reason: '' },
    { decisions: [...decisions.decisions.slice(0, 4), { id: '0', relevant: true }], supported: true, reason: '' },
    { decisions: decisions.decisions.map(d => ({ ...d, relevant: 'true' })), supported: true, reason: '' },
    { ...allRelevant, supported: 'true', reason: '' },
    allRelevant,
  ])('fails closed on invalid or incomplete verification: %j', async raw => {
    const model = vi.fn().mockResolvedValue(raw)
    expect((await checkBriefingSources(selection, entries, model)).news).toEqual([])
    expect(model).toHaveBeenCalledTimes(1)
  })

  it('omits unchecked news on outage without losing other sections', async () => {
    const candidate = { ...selection, social: [{ entryId: 'social', summary: 'A post', imageEntryId: '' }] }
    const result = await checkBriefingSources(candidate, entries, vi.fn().mockRejectedValue(new Error('offline')))
    expect(result.news).toEqual([])
    expect(result.social).toEqual(candidate.social)
  })

  it('logs only counts, never article text or model output', async () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    try {
      const second = { ...selection.news[0], headline: 'Second story', entryIds: ['1'] }
      const model = vi.fn()
        .mockResolvedValueOnce(verdict(true, allRelevant))
        .mockResolvedValueOnce({ decisions: [{ id: '1', relevant: true }], supported: true, reason: 'Contains SECRET-REASON' })
      await checkBriefingSources({ ...selection, news: [selection.news[0], second] }, entries, model)
      expect(warn).toHaveBeenCalledTimes(1)
      const line = String(warn.mock.calls[0][0])
      expect(line).toBe('Briefing verification of 2 news stories: kept 2, repaired 0, omitted 0')
      for (const title of titles) expect(line).not.toContain(title)
      warn.mockClear()
      const failing = vi.fn().mockResolvedValueOnce(verdict(true, allRelevant)).mockResolvedValueOnce({ decisions: [{ id: '1', relevant: true }], supported: false, reason: 'Contains SECRET-REASON' })
        .mockResolvedValueOnce({ headline: 'Rewritten', summary: 'A rewritten summary.', bullets: [] }).mockResolvedValueOnce({ decisions: [{ id: '1', relevant: true }], supported: false, reason: 'SECRET-REASON' })
      await checkBriefingSources({ ...selection, news: [selection.news[0], second] }, entries, failing)
      const summary = String(warn.mock.calls[0][0])
      expect(summary).toBe('Briefing verification of 2 news stories: kept 1, repaired 0, omitted 1 (1 unsupported after repair)')
      expect(summary).not.toContain('SECRET-REASON')
    } finally { warn.mockRestore() }
  })
})

describe('writer source selection', () => {
  const cluster = { id: 'cluster', kind: 'event' as const, entryIds: [...entries.keys()], domains: [], leadTitle: 'Maths' }
  it('keeps the explicitly chosen subset instead of expanding it back to the full cluster', () => {
    const raw = { ...selection, news: [{ ...selection.news[0], clusterId: 'cluster', entryIds: ['0', '2', '4', '0'] }] }
    expect(validateSelection(raw, entries, [cluster], 'morning').news[0].entryIds).toEqual(['0', '2', '4'])
  })
  it('rejects missing source choices and unknown clusters', () => {
    for (const item of [
      { ...selection.news[0], clusterId: 'cluster', entryIds: undefined },
      { ...selection.news[0], clusterId: 'invented' },
    ]) {
      expect(validateSelection({ ...selection, news: [item] } as unknown as BriefingSelection, entries, [cluster], 'morning').news).toEqual([])
    }
  })
})
