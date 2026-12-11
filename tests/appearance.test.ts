import { describe, expect, it } from 'vitest'
import { isDarkTheme, readReaderSize, toggledTheme } from '../src/client/appearance.js'

describe('appearance toggle', () => {
  it('switches explicit themes', () => {
    expect(toggledTheme('light', false)).toBe('dark')
    expect(toggledTheme('dark', false)).toBe('light')
    expect(isDarkTheme('black', false)).toBe(true)
    expect(toggledTheme('black', false)).toBe('light')
  })

  it('switches away from the effective system theme', () => {
    expect(isDarkTheme('system', true)).toBe(true)
    expect(toggledTheme('system', true)).toBe('light')
    expect(toggledTheme('system', false)).toBe('dark')
  })

  it('treats the e-ink preset as a light theme', () => {
    expect(isDarkTheme('e-ink', true)).toBe(false)
    expect(toggledTheme('e-ink', true)).toBe('dark')
  })
})

it.each([
  ['small', 17], ['medium', 19], ['large', 21],
  ['14', 14], ['26', 26], ['32', 32],
  ['13', 19], ['33', 19], ['19.5', 19], ['0x14', 19], [null, 19],
] as const)('reads the saved reader size %s as %s pixels', (value, size) => {
  expect(readReaderSize(value)).toBe(size)
})
