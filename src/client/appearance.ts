import type { ReaderFont } from '../server/reading-preference-values'

export const themes = ['light', 'dark', 'black', 'system', 'e-ink'] as const
export type Theme = typeof themes[number]

export const uiFonts = ['Inter', 'Atkinson Hyperlegible Next'] as const
export type UiFont = typeof uiFonts[number]

export const readerFontLabels: Record<ReaderFont, string> = {
  literata: 'Literata',
  newsreader: 'Newsreader',
  'source-serif-4': 'Source Serif 4',
  alegreya: 'Alegreya',
  atkinson: 'Atkinson Hyperlegible Next',
  source: 'Source Sans 3',
  opendyslexic: 'OpenDyslexic',
}

export function isDarkTheme(theme: string, systemDark: boolean): boolean {
  return theme === 'dark' || theme === 'black' || (theme === 'system' && systemDark)
}

export function toggledTheme(theme: string, systemDark: boolean): 'light' | 'dark' {
  return isDarkTheme(theme, systemDark) ? 'light' : 'dark'
}
