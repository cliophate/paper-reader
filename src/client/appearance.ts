import type { ColumnWidth, ReaderFont } from '../server/reading-preference-values'

export const themes = ['light', 'dark', 'black', 'system', 'e-ink'] as const
export type Theme = typeof themes[number]

export const uiFonts = ['Inter', 'Atkinson Hyperlegible Next'] as const
export type UiFont = typeof uiFonts[number]

export const readerFontLabels: Record<ReaderFont, string> = {
  literata: 'Literata',
  newsreader: 'Newsreader',
  'source-serif-4': 'Source Serif 4',
  alegreya: 'Alegreya',
  inter: 'Inter',
  atkinson: 'Atkinson Hyperlegible Next',
  source: 'Source Sans 3',
  opendyslexic: 'OpenDyslexic',
}

export const columnWidthLabels: Record<ColumnWidth, string> = {
  small: 'Small',
  medium: 'Medium',
  large: 'Large',
  'extra-large': 'Extra large',
}

export const readerSizeBounds = { min: 14, max: 32, default: 19 } as const
const legacyReaderSizes: Record<string, number> = { small: 17, medium: 19, large: 21 }

export function readReaderSize(value: string | null): number {
  if (value !== null && Object.hasOwn(legacyReaderSizes, value)) return legacyReaderSizes[value]
  const size = value !== null && /^\d{2}$/.test(value) ? Number(value) : NaN
  return size >= readerSizeBounds.min && size <= readerSizeBounds.max ? size : readerSizeBounds.default
}

export function isDarkTheme(theme: string, systemDark: boolean): boolean {
  return theme === 'dark' || theme === 'black' || (theme === 'system' && systemDark)
}

export function toggledTheme(theme: string, systemDark: boolean): 'light' | 'dark' {
  return isDarkTheme(theme, systemDark) ? 'light' : 'dark'
}
