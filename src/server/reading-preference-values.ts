export const readerFontGroups = {
  Serif: ['literata', 'newsreader', 'source-serif-4', 'alegreya'],
  'Sans serif': ['inter', 'atkinson', 'source', 'opendyslexic'],
} as const

export const lineHeightSteps = { min: 12, max: 22, default: 17 } as const
const lineHeightChoices = Array.from({ length: lineHeightSteps.max - lineHeightSteps.min + 1 },
  (_, index) => ((lineHeightSteps.min + index) / 10).toFixed(1))
export const columnWidths = ['small', 'medium', 'large', 'extra-large'] as const
export type ColumnWidth = typeof columnWidths[number]

const legacySpacing = { compact: '1.5', comfortable: '1.7', spacious: '1.9' } as const
const legacyWidths = { narrow: 'medium', standard: 'large', wide: 'extra-large' } as const

// The first choice is the default unless specified in readingValueOrDefault.
export const readingChoices = {
  font: [...readerFontGroups.Serif, ...readerFontGroups['Sans serif']],
  lineHeight: lineHeightChoices,
  columnWidth: columnWidths,
  spacing: ['comfortable', 'compact', 'spacious'],
  width: ['standard', 'narrow', 'wide'],
  markRead: ['automatic', 'manual'],
} as const
const modeChoices = ['auto', 'always', 'never'] as const
const learnedChoices = ['off', 'on'] as const
export type FullTextMode = typeof modeChoices[number]
export type ReaderFont = typeof readingChoices.font[number]
export type ReadingKey = keyof typeof readingChoices | `fullText:${string}` | `learned:${string}`
export type ReadingValues = Partial<Record<ReadingKey, string>>

export function choicesFor(key: string): readonly string[] {
  if (Object.hasOwn(readingChoices, key)) return readingChoices[key as keyof typeof readingChoices]
  if (/^(?:fullText|learned):[^\x00-\x1f\x7f]{1,4096}$/u.test(key)) return key.startsWith('fullText:') ? modeChoices : learnedChoices
  return []
}

export function canonicalReadingKey(key: ReadingKey): ReadingKey {
  if (key === 'spacing') return 'lineHeight'
  if (key === 'width') return 'columnWidth'
  return key
}

export function legacyReadingKey(key: ReadingKey): ReadingKey {
  if (key === 'lineHeight') return 'spacing'
  if (key === 'columnWidth') return 'width'
  return key
}

export function readingEntry<T>(entries: Partial<Record<ReadingKey, T>>, key: ReadingKey): T | undefined {
  return entries[key] ?? entries[legacyReadingKey(key)] ?? entries[canonicalReadingKey(key)]
}

export function readingValueOrDefault(key: ReadingKey, value: string | undefined): string {
  if (key === 'lineHeight') {
    if (value !== undefined && Object.hasOwn(legacySpacing, value)) return legacySpacing[value as keyof typeof legacySpacing]
    return value !== undefined && lineHeightChoices.includes(value) ? value : (lineHeightSteps.default / 10).toFixed(1)
  }
  if (key === 'columnWidth') {
    if (value !== undefined && Object.hasOwn(legacyWidths, value)) return legacyWidths[value as keyof typeof legacyWidths]
    return value !== undefined && choicesFor(key).includes(value) ? value : 'large'
  }
  if (key === 'spacing' && value !== undefined && lineHeightChoices.includes(value)) {
    const height = Number(value)
    return height <= 1.5 ? 'compact' : height >= 1.9 ? 'spacious' : 'comfortable'
  }
  if (key === 'width' && value !== undefined && choicesFor('columnWidth').includes(value)) {
    return value === 'large' ? 'standard' : value === 'extra-large' ? 'wide' : 'narrow'
  }
  const choices = choicesFor(key)
  return value !== undefined && choices.includes(value) ? value : choices[0]
}

export interface ReadingSnapshot {
  storeId?: string
  revision: number
  generation: number
  values: Partial<Record<ReadingKey, { value: string; revision: number; token: string }>>
}

export interface ReadingWrite {
  storeId?: string
  knownRevision?: number
  device: string
  writer: string
  sequence: number
  generation: number
  base: Partial<Record<ReadingKey, string>>
  action: 'edit' | 'reset' | 'import'
  values: ReadingValues
}

export function validReadingWrite(input: unknown): input is ReadingWrite {
  if (!input || typeof input !== 'object') return false
  const { device, writer, sequence, action, values, generation, base, storeId, knownRevision } = input as ReadingWrite
  if (typeof device !== 'string' || !/^[a-f0-9]{32}$/.test(device) || !Number.isSafeInteger(sequence) || sequence <= 0) return false
  if (storeId !== undefined && (typeof storeId !== 'string' || !/^[a-f0-9]{32}$/.test(storeId))) return false
  if (knownRevision !== undefined && (!Number.isSafeInteger(knownRevision) || knownRevision < 0)) return false
  if (typeof writer !== 'string' || !/^[a-f0-9]{32}$/.test(writer)) return false
  if (!Number.isSafeInteger(generation) || generation < 0 || !base || typeof base !== 'object' || Array.isArray(base)) return false
  if (!values || typeof values !== 'object' || Array.isArray(values)) return false
  const entries = Object.entries(values)
  if (action === 'edit') {
    if (Object.keys(base).length !== entries.length || !entries.every(([key]) => {
      const token = base[key as ReadingKey]
      return token === 'none' || (typeof token === 'string' && /^[a-f0-9]{32}$/.test(token))
    })) return false
  } else if (Object.keys(base).length) return false
  if (action === 'reset') return entries.length === 0
  const keys = new Set(entries.map(([key]) => canonicalReadingKey(key as ReadingKey)))
  return (action === 'edit' || action === 'import') && entries.length > 0 && keys.size === entries.length
    && entries.every(([key, value]) => typeof value === 'string' && choicesFor(key).includes(value))
}

export type ReadingWriteResult = ReadingSnapshot & { appliedTokens?: ReadingWrite['base'] }
