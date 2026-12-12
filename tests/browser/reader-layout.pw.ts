import { randomBytes } from 'node:crypto'
import { expect, test, type Page } from '@playwright/test'
import { FRESHRSS_ORGANIZATION_CAPABILITIES } from '../../src/server/organization'
import { MAX_ENCLOSURES } from '../../src/server/enclosure-limits'
import { type ReadingKey, type ReadingSnapshot, type ReadingWrite } from '../../src/server/reading-preference-values'
import type { Entry } from '../../src/client/types'

const entry = (id: string, paragraphs = 40): Entry => ({
  id, feedId: 'fixture', feedTitle: 'Synthetic feed', feedUrl: 'https://example.test/feed',
  title: `Synthetic article ${id}`, author: 'Fixture writer', url: `https://example.test/${id}`,
  contentHtml: Array.from({ length: paragraphs }, (_, i) => `<p id="paragraph-${i}">Paragraph ${i}. This synthetic article exercises scrolling, controls, and navigation without an account.</p>`).join(''),
  excerpt: '', publishedAt: '2026-11-11T12:00:00Z', timestamp: 1794398400000,
  read: true, starred: false, readingMinutes: 5, thumbnailUrl: '', kind: 'article',
})

async function openReader(page: Page, short = false, crossFeeds = false, episode?: Partial<Entry>, preferencesReady?: Promise<ReadingSnapshot['values'] | void>) {
  const items = [{ ...entry('a', short ? 1 : 40), ...episode }, entry('b')]
  const navigation = { unread: 0, starred: 0, uncategorized: [{ id: 'fixture', title: 'Synthetic feed', url: 'https://example.test/feed', unread: 0 }], folders: [] }
  if (crossFeeds) navigation.uncategorized.push({ id: 'second', title: 'Second synthetic feed', url: 'https://example.test/second', unread: 0 })
  let preferences: ReadingSnapshot | undefined
  await page.route('**/api/**', async route => {
    const pathname = new URL(route.request().url()).pathname
    if (pathname === '/api/playback') {
      const { id, url, position, updatedAt } = route.request().postDataJSON()
      const file = items.find(item => item.id === id)?.enclosures?.find(file => file.url === url)
      if (!file) return route.fulfill({ status: 404, json: {} })
      if (updatedAt > (file.updatedAt ?? 0)) Object.assign(file, { position, updatedAt })
      return route.fulfill({ json: { position: file.position, updatedAt: file.updatedAt } })
    }
    if (pathname === '/api/settings/reading' && preferencesReady) {
      const initial = await preferencesReady
      preferences ??= { revision: initial ? 1 : 0, generation: 0, values: { ...initial } }
      if (route.request().method() !== 'PATCH') return route.fulfill({ json: preferences })
      const write = route.request().postDataJSON() as ReadingWrite
      const revision = ++preferences.revision
      const appliedTokens: ReadingWrite['base'] = {}
      for (const [key, value] of Object.entries(write.values) as [ReadingKey, string][]) {
        const token = randomBytes(16).toString('hex')
        appliedTokens[key] = token
        preferences.values[key] = { value, revision, token }
      }
      return route.fulfill({ json: { ...preferences, appliedTokens } })
    }
    const json = pathname === '/api/organization' ? { backend: 'freshrss', revision: null, capabilities: FRESHRSS_ORGANIZATION_CAPABILITIES, navigation }
      : pathname === '/api/status' ? { backend: 'freshrss', backendInstance: 'fixture', discussionConfigured: false, readwiseConfigured: true, saveDestinations: [{ id: 'linkding', name: 'Linkding' }], kirbyConfigured: false, briefingConfigured: false, sync: { lastCompletedAt: null } }
      : pathname === '/api/entries' ? { items, continuation: '' }
      : pathname === '/api/entries/item' ? { entry: items.find(item => item.id === route.request().postDataJSON().id) }
      : pathname === '/api/pulse' ? { revision: 'fixture', collections: [], status: { enabled: false, running: false, lastCompletedAt: null, failed: false } }
      : pathname === '/api/briefings' ? []
      : pathname === '/api/annotations' ? { items: [], parents: {}, next: null } : pathname === '/api/reading' ? [] : { ok: true }
    if (pathname === '/api/events') return route.fulfill({ contentType: 'text/event-stream', body: ': fixture\n\n' })
    await route.fulfill({ json })
  })
  await page.goto(`/?kind=${crossFeeds ? 'feed' : 'all'}&id=${crossFeeds ? 'fixture' : 'all'}&entry=a&pane=article&unread=0`)
  await expect(page.locator('.article-header h1')).toHaveText('Synthetic article a')
  await page.evaluate(async () => {
    await document.fonts.ready
    // Reading progress restores once in a layout effect and again next frame.
    await new Promise(requestAnimationFrame)
    await new Promise(requestAnimationFrame)
  })
  const inset = await page.evaluate(() => matchMedia('(max-width: 1040px)').matches ? 96 : 0)
  await expect.poll(() => page.locator('.article-scroll').evaluate(el => el.scrollTop)).toBe(inset)
}

function contrast(first: string, second: string) {
  function luminance(hex: string) {
    const [r, g, b] = [1, 3, 5].map(offset => {
      const value = parseInt(hex.slice(offset, offset + 2), 16) / 255
      return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4
    })
    return 0.2126 * r + 0.7152 * g + 0.0722 * b
  }
  const a = luminance(first), b = luminance(second)
  return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
}

async function palette(page: Page) {
  return page.evaluate(() => {
    const style = getComputedStyle(document.documentElement)
    const tokens = ['bg', 'panel', 'panel-strong', 'reader-bg', 'soft', 'hover', 'selected', 'ink', 'muted', 'faint',
      'line', 'accent', 'accent-ink', 'signal', 'danger', 'highlight-fill', 'highlight-ink', 'highlight-target-fill']
    return Object.fromEntries(tokens.map(key => [key, style.getPropertyValue('--' + key).trim()]))
  })
}

for (const theme of ['light', 'dark', 'black'] as const) {
  test(`${theme} library and reader contrast`, async ({ page }, testInfo) => {
    await page.setViewportSize({ width: 1500, height: 900 })
    await page.addInitScript(value => localStorage.setItem('paper-theme', value), theme)
    await page.clock.setFixedTime(new Date('2026-11-11T13:00:00Z'))
    await openReader(page, false, false, {
      contentHtml: '<p>Read the <a href="https://example.test/notes">field notes</a> for the full report.</p>' + entry('a').contentHtml,
    })
    const colors = await palette(page)
    expect(colors.accent).toBe('#fe852e')
    expect(colors['reader-bg']).toBe(theme === 'black' ? '#000000' : colors['panel-strong'])
    await expect(page.locator('#paper-theme-color')).toHaveAttribute('content', colors.bg)
    for (const surface of ['bg', 'panel', 'panel-strong', 'reader-bg', 'soft', 'hover', 'selected']) {
      for (const text of ['ink', 'muted', 'signal', 'faint']) {
        expect(contrast(colors[text], colors[surface]), `${text} on ${surface}`).toBeGreaterThanOrEqual(text === 'faint' ? 3 : 4.5)
      }
    }
    expect(contrast(colors['accent-ink'], colors.accent)).toBeGreaterThanOrEqual(4.5)
    expect(contrast(colors['highlight-ink'], colors['highlight-fill'])).toBeGreaterThanOrEqual(4.5)
    const selected = { light: '#ebe5df', dark: '#2a2a2a', black: '#1c1c1c' }
    expect(colors.selected).toBe(selected[theme])
    const rgb = (hex: string) => 'rgb(' + hex.slice(1).match(/../g)!.map(part => parseInt(part, 16)).join(', ') + ')'
    const checkSelection = async (selector: string, label = selector) => {
      await expect(page.locator(selector)).toHaveCSS('background-color', rgb(colors.selected))
      await expect(page.locator(label)).toHaveCSS('color', rgb(colors.signal))
      await expect(page.locator(label)).toHaveCSS('font-weight', '600')
    }
    await checkSelection('.sidebar .source-row.active')
    await checkSelection('.story-pane .segmented button.active')
    await checkSelection('.story-row.active', '.story-row.active h2')
    await page.screenshot({ path: testInfo.outputPath(`${theme}-library.png`) })
    await page.getByRole('button', { name: 'Appearance' }).click()
    await checkSelection('.appearance-group:first-of-type .choice-row button.active')
    await checkSelection('.reading-choice .choice-row button.active')
    await checkSelection('.font-choice.active')
    await page.screenshot({ path: testInfo.outputPath(`${theme}-appearance.png`) })
    await page.setViewportSize({ width: 430, height: 932 })
    await page.reload()
    await expect(page.locator('.article-header h1')).toBeInViewport()
    await page.evaluate(() => document.fonts.ready)
    await page.screenshot({ path: testInfo.outputPath(`${theme}-reader.png`) })

    if (theme !== 'black') {
      await page.emulateMedia({ colorScheme: theme })
      await page.evaluate(() => { document.documentElement.dataset.theme = 'system' })
      expect(await palette(page)).toEqual(colors)
    }
  })
}

test('applies numeric reading controls and keeps the widest column inside the viewport', async ({ page }) => {
  await page.setViewportSize({ width: 1700, height: 900 })
  await page.addInitScript(() => localStorage.setItem('paper-reader-size', 'small'))
  const token = 'a'.repeat(32)
  await openReader(page, false, false, undefined, Promise.resolve({
    spacing: { value: 'compact', revision: 1, token },
    width: { value: 'wide', revision: 1, token },
  }))
  const root = page.locator('html')
  const article = page.locator('.article-content')
  await expect(root).toHaveAttribute('data-reader-width', 'extra-large')
  await expect(article).toHaveCSS('font-size', '17px')
  expect(await root.evaluate(node => getComputedStyle(node).getPropertyValue('--reader-line'))).toBe('1.5')
  expect(await root.evaluate(node => getComputedStyle(node).getPropertyValue('--reader-width'))).toBe('880px')
  await expect.poll(() => page.evaluate(() => localStorage.getItem('paper-reader-size'))).toBe('17')

  await page.getByRole('button', { name: 'Appearance' }).click()
  const dialog = page.getByRole('dialog', { name: 'Appearance' })
  const size = dialog.getByRole('group', { name: 'Size', exact: true })
  const spacing = dialog.getByRole('group', { name: 'Line spacing', exact: true })
  const serif = dialog.getByRole('group', { name: 'Serif', exact: true })
  const sans = dialog.getByRole('group', { name: 'Sans serif', exact: true })
  await expect(serif.getByRole('button')).toHaveText(['Literata', 'Newsreader', 'Source Serif 4', 'Alegreya'])
  await expect(sans.getByRole('button')).toHaveText(['Inter', 'Atkinson Hyperlegible Next', 'Source Sans 3', 'OpenDyslexic'])
  await expect(size.getByRole('status')).toHaveText('17 px')
  await expect(spacing.getByRole('status')).toHaveText('1.5')
  await expect(dialog.getByRole('button', { name: 'Extra large' })).toHaveAttribute('aria-pressed', 'true')

  await serif.getByRole('button', { name: 'Newsreader' }).click()
  await expect(article).toHaveCSS('font-size', '18px')
  await serif.getByRole('button', { name: 'Alegreya' }).click()
  await expect(article).toHaveCSS('font-size', '18px')
  await sans.getByRole('button', { name: 'Inter', exact: true }).click()
  await expect(article).toHaveCSS('font-family', /Inter Variable/)
  await expect(article).toHaveCSS('font-feature-settings', '"ss04"')
  await expect(article).toHaveCSS('font-size', '17px')

  const smaller = size.getByRole('button', { name: 'Smaller text' })
  await smaller.press('Enter')
  await smaller.tap()
  await smaller.tap()
  await expect(smaller).toBeDisabled()
  await expect(size.getByRole('status')).toHaveText('14 px')
  await expect(article).toHaveCSS('font-size', '14px')
  const less = spacing.getByRole('button', { name: 'Less line spacing' })
  for (const height of ['1.4', '1.3', '1.2']) {
    await less.tap()
    await expect(spacing.getByRole('status')).toHaveText(height)
  }
  await expect(less).toBeDisabled()
  expect(await root.evaluate(node => getComputedStyle(node).getPropertyValue('--reader-line'))).toBe('1.2')
  await dialog.getByRole('button', { name: 'Close', exact: true }).click()

  const column = page.locator('.article-column')
  const scroll = page.locator('.article-scroll')
  for (const width of [1700, 1100, 820, 393, 320]) {
    await page.setViewportSize({ width, height: 900 })
    const columnBox = (await column.boundingBox())!
    const scrollBox = (await scroll.boundingBox())!
    expect(columnBox.x - scrollBox.x).toBeGreaterThanOrEqual(20)
    expect(scrollBox.x + scrollBox.width - columnBox.x - columnBox.width).toBeGreaterThanOrEqual(20)
    expect(columnBox.width).toBeLessThanOrEqual(880)
  }
})

test('shows both steppers at their upper bounds on a phone in e-ink mode', async ({ page }) => {
  await page.setViewportSize({ width: 393, height: 852 })
  await page.addInitScript(() => {
    localStorage.setItem('paper-theme', 'e-ink')
    localStorage.setItem('paper-reader-size', '32')
  })
  const token = 'a'.repeat(32)
  await openReader(page, false, false, undefined, Promise.resolve({
    lineHeight: { value: '2.2', revision: 1, token },
    font: { value: 'inter', revision: 1, token },
  }))
  const article = page.locator('.article-content')
  await expect(article).toHaveCSS('font-family', /Inter Variable/)
  await expect(article).toHaveCSS('font-weight', '500')
  await expect(article).toHaveCSS('font-size', '32px')
  expect(await article.evaluate(node => parseFloat(getComputedStyle(node).lineHeight))).toBeCloseTo(70.4)

  await page.getByRole('button', { name: 'Appearance' }).tap()
  const dialog = page.getByRole('dialog', { name: 'Appearance' })
  await expect(dialog.getByRole('group', { name: 'Size', exact: true }).getByRole('status')).toHaveText('32 px')
  await expect(dialog.getByRole('group', { name: 'Line spacing', exact: true }).getByRole('status')).toHaveText('2.2')
  await expect(dialog.getByRole('button', { name: 'Larger text' })).toBeDisabled()
  await expect(dialog.getByRole('button', { name: 'More line spacing' })).toBeDisabled()
  await expect(dialog.getByRole('button', { name: 'Extra large' })).toBeInViewport()
})

test('saves through the article options on a phone', async ({ page }) => {
  await page.setViewportSize({ width: 393, height: 875 })
  await openReader(page)
  await page.getByText('Article options', { exact: true }).click()
  await page.locator('.article-options-menu').getByRole('button', { name: 'Save article' }).click()
  const chooser = page.getByRole('dialog', { name: 'Save article to' })
  await expect(chooser.getByRole('button', { name: 'Readwise Reader' })).toBeVisible()
  await chooser.getByRole('button', { name: 'Linkding' }).click()
  await expect(page.getByText('Saved to Linkding', { exact: true })).toBeVisible()
  await expect(chooser).toHaveCount(0)
})

for (const viewport of [{ width: 320, height: 700 }, { width: 820, height: 1180 }]) {
  test(`marks an article read and unread at ${viewport.width}px`, async ({ page }) => {
    await page.setViewportSize(viewport)
    await openReader(page)
    const toolbar = page.locator('.reader-toolbar')
    const markUnread = toolbar.getByRole('button', { name: 'Mark unread' })
    await expect(markUnread).toBeVisible()
    expect(await toolbar.evaluate(node => node.scrollWidth - node.clientWidth)).toBe(0)
    await markUnread.click()
    const markRead = toolbar.getByRole('button', { name: 'Mark read', exact: true })
    await expect(markRead).toBeVisible()
    await markRead.click()
    await expect(markUnread).toBeVisible()
  })
}

test('switches between phone, tablet, and desktop panes at the layout boundaries', async ({ page }) => {
  const resize = (width: number) => page.setViewportSize({ width, height: 875 })
  await resize(699)
  await openReader(page)
  const sidebar = page.locator('.sidebar')
  const stories = page.locator('.story-pane')
  const article = page.locator('.reader-pane')
  const toggle = page.getByRole('button', { name: 'Toggle sidebar' })
  await expect(sidebar).toBeHidden()
  await expect(stories).toBeHidden()
  await expect(article).toBeVisible()
  await expect(toggle).toBeHidden()

  for (const width of [700, 1040]) {
    await resize(width)
    await expect(toggle).toHaveAttribute('aria-expanded', 'false')
    await expect(sidebar).toBeHidden()
    await expect(stories).toBeVisible()
    await expect(article).toBeVisible()
    const listBox = (await stories.boundingBox())!
    const readerBox = (await article.boundingBox())!
    expect(listBox.x + listBox.width).toBeCloseTo(readerBox.x, 0)
    expect(readerBox.x + readerBox.width).toBeCloseTo(width, 0)
    await toggle.click()
    await expect(toggle).toHaveAttribute('aria-expanded', 'true')
    await expect(sidebar).toBeVisible()
    expect(await article.boundingBox()).toEqual(readerBox)
    await page.keyboard.press('[')
    await expect(toggle).toHaveAttribute('aria-expanded', 'false')
    await expect(sidebar).toBeHidden()
  }

  const tabs = page.getByRole('navigation', { name: 'Mobile navigation' })
  await tabs.getByRole('button', { name: 'Sources', exact: true }).click()
  await expect(sidebar).toBeVisible()
  await expect(stories).toBeVisible()
  await expect(article).toBeHidden()
  const sourceBox = (await sidebar.boundingBox())!
  expect(sourceBox.x + sourceBox.width).toBeCloseTo((await stories.boundingBox())!.x, 0)
  await stories.getByRole('button', { name: 'Synthetic article a', exact: true }).click()
  await expect(article).toBeVisible()
  await expect(sidebar).toBeHidden()

  await resize(1041)
  await expect(sidebar).toBeVisible()
  await expect(stories).toBeVisible()
  await expect(article).toBeVisible()
  await toggle.click()
  await expect(sidebar).toBeHidden()
  await page.keyboard.press('[')
  await expect(sidebar).toBeVisible()
})

test('touch swipes change row state without opening the article', async ({ page }) => {
  await page.setViewportSize({ width: 393, height: 875 })
  await openReader(page)
  await page.getByRole('button', { name: 'Stories', exact: true }).click()
  const row = page.locator('.story-row').filter({ hasText: 'Synthetic article a' })
  await expect(row).toHaveClass(/\bread\b/)
  const y = Math.round((await row.boundingBox())!.y + 22)
  const swipe = async (x: number, endX: number, endY = y, cancelled = false) => {
    const touch = { pointerId: 1, pointerType: 'touch', isPrimary: true, clientY: y, bubbles: true }
    await row.dispatchEvent('pointerdown', { ...touch, clientX: x })
    await row.dispatchEvent('pointermove', { ...touch, clientX: endX, clientY: endY })
    await row.dispatchEvent(cancelled ? 'pointercancel' : 'pointerup', { ...touch, clientX: endX, clientY: endY })
  }
  await swipe(23, 135)
  await swipe(393 - 23, 260)
  await swipe(100, 145)
  await swipe(100, 190, y + 100)
  await swipe(100, 190, y, true)
  await expect(row).toHaveClass(/\bread\b/)
  await expect(row.locator('.story-meta .filled')).toHaveCount(0)
  await swipe(100, 190)
  await expect(row).not.toHaveClass(/\bread\b/)
  await swipe(190, 100)
  await expect(row.locator('.story-meta .filled')).toBeVisible()
  await row.dispatchEvent('click', { detail: 1 })
  await expect(page.locator('.reader-pane')).toBeHidden()
  await row.getByRole('button', { name: 'Synthetic article a', exact: true }).press('Enter')
  await expect(page.locator('.reader-pane')).toBeVisible()
})

test('shares the article title and URL and ignores a cancelled share', async ({ page }) => {
  await page.addInitScript(() => Object.defineProperty(navigator, 'share', { value: async (data: ShareData) => {
    document.documentElement.dataset.shared = JSON.stringify(data)
    throw new DOMException('Share cancelled', 'AbortError')
  } }))
  await openReader(page)
  await page.getByText('Article options', { exact: true }).click()
  await page.getByRole('button', { name: 'Share article' }).click()
  await expect(page.locator('html')).toHaveAttribute('data-shared', JSON.stringify({
    title: 'Synthetic article a', url: 'https://example.test/a',
  }))
  await expect(page.locator('.toast')).toHaveCount(0)
})

test('enlarges article images and keeps linked images navigable', async ({ page }) => {
  const photo = 'https://example.test/photo.svg'
  const lead = 'https://example.test/lead.svg'
  await page.route('https://example.test/*.svg', route => route.fulfill({
    contentType: 'image/svg+xml', body: '<svg xmlns="http://www.w3.org/2000/svg" width="600" height="160"/>',
  }))
  await openReader(page, false, false, {
    thumbnailUrl: lead,
    contentHtml: `<p>Intro</p><img src="${photo}" alt="Diagram"><a href="https://example.test/original"><img src="${photo}" alt="Linked diagram"></a>`,
  })
  const dialog = page.getByRole('dialog', { name: 'Article image' })
  const image = page.getByRole('button', { name: 'Enlarge image: Diagram' })
  await image.press('Enter')
  await expect(dialog.getByAltText('Diagram')).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(dialog).toHaveCount(0)
  await expect(image).toBeFocused()

  await page.getByRole('button', { name: 'Enlarge image', exact: true }).click()
  await expect(dialog.locator('img')).toHaveAttribute('src', lead)
  await dialog.getByRole('button', { name: 'Close image' }).click()
  await expect(dialog).toHaveCount(0)
  await image.click()
  await page.mouse.click(5, 5)
  await expect(dialog).toHaveCount(0)
  await expect(page.getByRole('link', { name: 'Linked diagram' })).toHaveAttribute('href', 'https://example.test/original')
  await expect(page.getByAltText('Linked diagram')).not.toHaveAttribute('data-enlarge')
})

test('keeps wide tables scrollable inside the phone reader', async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 700 })
  await openReader(page, false, false, {
    contentHtml: `<table><tr>${Array.from({ length: 20 }, (_, i) => `<td>Column ${i}</td>`).join('')}</tr></table>`,
  })
  const widths = await page.locator('.article-content table').evaluate(table => {
    table.scrollLeft = 100
    const scroll = table.closest('.article-scroll')!
    return { left: table.scrollLeft, reader: scroll.clientWidth, content: scroll.scrollWidth }
  })
  expect(widths.left).toBeGreaterThan(0)
  expect(widths.content).toBe(widths.reader)
})

test('switches automatic full-text requests when moving to the next article', async ({ page }) => {
  await page.addInitScript(() => {
    const fetch = window.fetch
    window.fetch = (input, init) => {
      if (input === '/api/fulltext' && JSON.parse(String(init?.body)).entryId === 'a') {
        init?.signal?.addEventListener('abort', () => { document.documentElement.dataset.fullTextAborted = 'a' }, { once: true })
      }
      return fetch(input, init)
    }
  })
  const preferencesReady = Promise.withResolvers<ReadingSnapshot['values']>()
  await openReader(page, false, false, undefined, preferencesReady.promise)
  const firstStarted = Promise.withResolvers<void>()
  const releaseFirst = Promise.withResolvers<void>()
  await page.route('**/api/fulltext', async route => {
    const { entryId } = route.request().postDataJSON()
    if (entryId === 'a') {
      firstStarted.resolve()
      await releaseFirst.promise
    }
    await route.fulfill({ json: { contentHtml: `<p>Full article ${entryId}</p>`, readingMinutes: 2 } })
  })
  preferencesReady.resolve({ 'fullText:fixture': { value: 'always', revision: 1, token: '1'.repeat(32) } })
  try {
    await firstStarted.promise
    await page.getByRole('button', { name: 'Next', exact: true }).click()
    await expect(page.locator('html')).toHaveAttribute('data-full-text-aborted', 'a')
    await expect(page.locator('.article-content')).toHaveText('Full article b')
  } finally {
    releaseFirst.resolve()
  }
})

async function geometry(page: Page) {
  return page.locator('.article-scroll').evaluate(el => ({
    top: el.scrollTop, height: el.clientHeight, content: el.scrollHeight,
    marker: el.querySelector('#paragraph-0')!.getBoundingClientRect().top,
    progress: (el.scrollTop - 96) / (el.scrollHeight - el.clientHeight - 192),
  }))
}

async function scrollTo(page: Page, top: number | 'end') {
  const before = await page.locator('.article-scroll').evaluate((el, target) => {
    el.scrollTop = target === 'end' ? el.scrollHeight - el.clientHeight - 100 : target
    return {
      top: el.scrollTop, height: el.clientHeight, content: el.scrollHeight,
      marker: el.querySelector('#paragraph-0')!.getBoundingClientRect().top,
      progress: (el.scrollTop - 96) / (el.scrollHeight - el.clientHeight - 192),
    }
  }, top)
  await page.evaluate(() => new Promise(requestAnimationFrame))
  return before
}

const hidden = (page: Page) => page.locator('.app.mobile-reader-chrome-hidden')

for (const viewport of [{ width: 393, height: 875 }, { width: 820, height: 1180 }, { width: 1024, height: 768 }, { width: 1024, height: 1366 }]) {
  test.describe(`${viewport.width}x${viewport.height}`, () => {
    test.use({ viewport })

    test('hides and reveals controls without moving the article or changing progress', async ({ page }) => {
      await openReader(page)
      const before = await scrollTo(page, 240)
      await expect(hidden(page)).toHaveCount(1)
      await expect(page.locator('.reader-chrome')).toHaveCSS('opacity', '0')
      expect(await geometry(page)).toEqual(before)
      await page.touchscreen.tap(viewport.width / 2, viewport.height / 2)
      await expect(hidden(page)).toHaveCount(0)
      await expect(page.locator('.reader-chrome')).toHaveCSS('opacity', '1')
      expect(await geometry(page)).toEqual(before)
      await scrollTo(page, 300)
      await expect(hidden(page)).toHaveCount(1)
      await scrollTo(page, 260)
      await expect(hidden(page)).toHaveCount(0)
    })

    test('does not arm article navigation when hiding near the bottom', async ({ page }) => {
      await openReader(page)
      const before = await scrollTo(page, 'end')
      await expect(hidden(page)).toHaveCount(1)
      await expect(page.locator('.reader-chrome')).toHaveCSS('opacity', '0')
      expect(await geometry(page)).toEqual(before)
      await expect(page.locator('.article-edge-zone.next.ready')).toHaveCount(0)
      const zone = await page.locator('.article-edge-zone.next').boundingBox()
      expect(zone!.y).toBeGreaterThanOrEqual(viewport.height)
      await page.locator('.article-scroll').dispatchEvent('touchend')
      await expect(page.locator('.article-header h1')).toHaveText('Synthetic article a')
      await page.locator('.article-scroll').evaluate(el => { el.scrollTop = el.scrollHeight - el.clientHeight - 96 + 56 })
      await expect(page.locator('.article-edge-zone.next.ready')).toHaveCount(1)
      await page.locator('.article-scroll').dispatchEvent('touchend')
      await expect(page.locator('.article-header h1')).toHaveText('Synthetic article b')
      await expect(hidden(page)).toHaveCount(0)
      await expect.poll(() => page.locator('.article-scroll').evaluate(el => el.scrollTop)).toBe(96)
      await scrollTo(page, 0)
      await expect(page.locator('.article-edge-zone.previous.ready')).toHaveCount(1)
      const previous = await page.locator('.article-edge-zone.previous').boundingBox()
      const controls = await page.locator('.reader-chrome').boundingBox()
      expect(previous!.y).toBeGreaterThanOrEqual(controls!.y + controls!.height)
      await page.locator('.article-scroll').dispatchEvent('touchend')
      await expect(page.locator('.article-header h1')).toHaveText('Synthetic article a')
    })

    test('measures growing controls and reveals them for focus and orientation changes', async ({ page, context }) => {
      await openReader(page)
      await scrollTo(page, 240)
      await expect(hidden(page)).toHaveCount(1)
      await context.setOffline(true)
      await expect(page.locator('.offline-banner')).toHaveCount(1)
      const before = await geometry(page)
      await page.locator('.article-view').focus()
      await expect(hidden(page)).toHaveCount(0)
      await expect(page.locator('.reader-chrome')).toHaveCSS('opacity', '1')
      expect(await geometry(page)).toEqual(before)
      await context.setOffline(false)
      await expect(page.locator('.offline-banner')).toHaveCount(0)
      await page.getByText('Article options', { exact: true }).click()
      const menu = await page.locator('.article-options-menu').boundingBox()
      expect(menu!.x).toBeGreaterThanOrEqual(0)
      expect(menu!.x + menu!.width).toBeLessThanOrEqual(viewport.width)
      expect(menu!.y + menu!.height).toBeLessThanOrEqual(viewport.height)
      await page.getByText('Article options', { exact: true }).click()
      await scrollTo(page, 360)
      await expect(hidden(page)).toHaveCount(1)
      await page.evaluate(() => window.dispatchEvent(new Event('orientationchange')))
      await expect(hidden(page)).toHaveCount(0)
    })

    test('restores reading progress with the reserved control space already present', async ({ page }) => {
      await openReader(page)
      await page.locator('.article-scroll').evaluate(el => { el.scrollTop = 96 + (el.scrollHeight - el.clientHeight - 192) * 0.37 })
      await expect.poll(() => page.evaluate(() => JSON.parse(localStorage.getItem('paper-reading-positions') || '{}').a?.position)).toBeCloseTo(0.37, 2)
      await page.reload()
      await expect(page.locator('.article-header h1')).toHaveText('Synthetic article a')
      await expect.poll(async () => (await geometry(page)).progress).toBeCloseTo(0.37, 2)
    })

    test('preserves the position through Stories, Reading, and a Stories deep link', async ({ page }) => {
      await openReader(page)
      const middle = await page.locator('.article-scroll').evaluate(el => 96 + (el.scrollHeight - el.clientHeight - 192) * 0.46)
      await scrollTo(page, middle)
      // A frame can run before WebKit delivers the scroll event.
      await expect(hidden(page)).toHaveCount(1)
      await page.locator('.article-view').focus()
      await expect(hidden(page)).toHaveCount(0)
      const before = await geometry(page)
      const tabs = page.getByRole('navigation', { name: 'Mobile navigation' })
      await tabs.getByRole('button', { name: 'Stories', exact: true }).click()
      await expect(page.locator('.reader-pane')).toBeHidden()
      await page.evaluate(() => new Promise(requestAnimationFrame))
      expect(await page.locator('.article-scroll').evaluate(el => el.style.getPropertyValue('--reader-controls-height'))).not.toBe('0px')
      await tabs.getByRole('button', { name: 'Reading', exact: true }).click()
      await expect(page.locator('.reader-pane')).toBeVisible()
      await page.evaluate(() => new Promise(requestAnimationFrame))
      const returned = await geometry(page)
      expect(returned.top).toBeCloseTo(before.top, 0)
      expect(returned.marker).toBeCloseTo(before.marker, 0)
      expect(returned.progress).toBeCloseTo(before.progress, 3)

      await page.goto('/?kind=all&id=all&entry=a&pane=stories&unread=0')
      await expect(tabs.getByRole('button', { name: 'Reading', exact: true })).toBeEnabled()
      await page.evaluate(() => document.fonts.ready)
      await tabs.getByRole('button', { name: 'Reading', exact: true }).click()
      await expect.poll(async () => (await geometry(page)).progress).toBeCloseTo(before.progress, 2)
    })

    test('shows the next-article feedback above the tabs on a short article', async ({ page }) => {
      await openReader(page, true)
      // Model a home-indicator inset as part of the reserved tab height.
      await page.addStyleTag({ content: '.app { --mobile-tabs-height: 92px !important; } .mobile-tabs { padding-bottom: 34px !important; }' })
      const readyTop = await page.locator('.article-scroll').evaluate(el => el.scrollHeight - el.clientHeight - 96 + 56)
      const before = await scrollTo(page, readyTop)
      await expect(page.locator('.article-edge-zone.next.ready')).toHaveCount(1)
      await expect(hidden(page)).toHaveCount(0)
      await expect(page.locator('.mobile-tabs')).toHaveCSS('opacity', '0')
      const label = await page.locator('.article-edge-zone.next small').boundingBox()
      const tabs = await page.locator('.mobile-tabs').boundingBox()
      expect(label!.y + label!.height).toBeLessThanOrEqual(viewport.height)
      expect(label!.y + label!.height).toBeLessThanOrEqual(tabs!.y)
      expect(await geometry(page)).toEqual(before)
      await page.locator('.article-scroll').dispatchEvent('touchcancel')
      await expect(page.locator('.mobile-tabs')).toHaveCSS('opacity', '1')
      await expect(page.locator('.article-edge-zone.next.active')).toHaveCount(0)
      await expect(page.locator('.article-header h1')).toHaveText('Synthetic article a')
    })

    test('keeps controls visible for an article that only scrolls through the edge zones', async ({ page }) => {
      await openReader(page, true)
      await page.locator('.article-scroll').evaluate(el => { el.scrollTop = el.scrollHeight })
      await expect(page.locator('.article-edge-zone.next.active')).toHaveCount(1)
      await expect(hidden(page)).toHaveCount(0)
    })

    test('keeps auto-hide stable for an article near the reading-distance cutoff', async ({ page }) => {
      await openReader(page, true)
      await page.locator('.article-scroll').evaluate(el => {
        const style = getComputedStyle(el)
        const readingHeight = el.clientHeight - parseFloat(style.scrollPaddingTop) - parseFloat(style.scrollPaddingBottom)
        const column = el.querySelector<HTMLElement>('.article-column')!
        column.style.minHeight = `${readingHeight + Math.max(320, readingHeight / 2) + 20}px`
      })
      const before = await scrollTo(page, 240)
      await expect(hidden(page)).toHaveCount(1)
      await expect(page.locator('.reader-chrome')).toHaveCSS('opacity', '0')
      expect(await geometry(page)).toEqual(before)
      await scrollTo(page, 270)
      await expect(hidden(page)).toHaveCount(1)
      await scrollTo(page, 230)
      await expect(hidden(page)).toHaveCount(0)
    })
  })
}

test('keeps the desktop toolbar in the normal layout', async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1000 })
  await openReader(page)
  const controls = await page.locator('.reader-chrome').boundingBox()
  const scroll = await page.locator('.article-scroll').boundingBox()
  expect(scroll!.y).toBeCloseTo(controls!.y + controls!.height, 0)
  await scrollTo(page, 240)
  await expect(hidden(page)).toHaveCount(0)
})

test('keeps the article beside discussion at 1280px', async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 900 })
  await openReader(page)
  await page.route('**/api/status', route => route.fulfill({ json: { backend: 'freshrss', backendInstance: 'fixture', discussionConfigured: true, sync: { lastCompletedAt: null } } }))
  await page.route('**/api/discussion?entryId=a', route => route.fulfill({ json: {
    enabled: true, discussion: { messages: [], source: { kind: 'feed', paragraphs: [] } },
  } }))
  await page.reload()
  await page.getByRole('button', { name: 'Discuss article' }).click()
  const discussion = page.getByRole('dialog', { name: 'Article discussion' })
  const article = page.locator('.reader-pane')
  await expect(discussion).toBeVisible()
  const readerBox = (await article.boundingBox())!
  expect(readerBox.x + readerBox.width).toBeCloseTo((await discussion.boundingBox())!.x, 0)
  await page.setViewportSize({ width: 1279, height: 900 })
  await expect.poll(() => discussion.boundingBox().then(box => box?.x)).toBe(0)
})

test('tracks article reading progress without counting the mobile edge zones', async ({ page }) => {
  await page.setViewportSize({ width: 820, height: 1180 })
  await openReader(page)
  const chrome = page.locator('.reader-chrome')
  const progress = () => chrome.evaluate(el => Number((el as HTMLElement).style.getPropertyValue('--reading-progress')))
  await expect.poll(progress).toBeCloseTo(0)
  expect(await chrome.evaluate(el => getComputedStyle(el, '::after').height)).toBe('2px')
  const halfway = await page.locator('.article-scroll').evaluate(el => 96 + (el.scrollHeight - el.clientHeight - 192) / 2)
  await scrollTo(page, halfway)
  await expect.poll(progress).toBeCloseTo(0.5, 2)
  await page.locator('.article-scroll').evaluate(el => { el.scrollTop = el.scrollHeight })
  await expect.poll(progress).toBe(1)
})

for (const viewport of [{ width: 820, height: 1180 }, { width: 1024, height: 1366 }, { width: 1180, height: 820 }]) {
  test.describe(`iPad ${viewport.width}x${viewport.height}`, () => {
    test.use({ viewport })

    test('keeps the header opaque and tabs padded inside the visible viewport', async ({ page }, testInfo) => {
      await openReader(page)
      const inspect = () => page.evaluate(() => {
        const header = document.querySelector<HTMLElement>('.topbar')!
        const tabs = document.querySelector<HTMLElement>('.mobile-tabs')!
        const button = tabs.querySelector('button')!
        return {
          headerBackground: getComputedStyle(header).backgroundColor,
          panel: getComputedStyle(document.documentElement).getPropertyValue('--panel').trim(),
          headerFilter: getComputedStyle(header).filter,
          headerBackdrop: getComputedStyle(header).backdropFilter,
          headerTransform: getComputedStyle(header).transform,
          overlayCount: document.querySelectorAll('.modal-backdrop, .settings-modal-backdrop').length,
          tabPadding: parseFloat(getComputedStyle(tabs).paddingTop),
          buttonHeight: button.getBoundingClientRect().height,
          tabBottom: tabs.getBoundingClientRect().bottom,
          appHeight: document.querySelector('.app')!.getBoundingClientRect().height,
          viewportHeight: innerHeight,
        }
      })
      const before = await inspect()
      await testInfo.attach('header-and-tabs-before-scroll', { body: JSON.stringify(before, null, 2), contentType: 'application/json' })
      const expectedColor = await page.evaluate(panel => {
        const el = document.createElement('div')
        el.style.backgroundColor = panel
        document.body.append(el)
        const color = getComputedStyle(el).backgroundColor
        el.remove()
        return color
      }, before.panel)
      expect(before.headerBackground).toBe(expectedColor)
      expect(before.headerFilter).toBe('none')
      expect(before.headerBackdrop).toBe('none')
      expect(before.headerTransform).toBe('none')
      expect(before.overlayCount).toBe(0)
      if (viewport.width <= 1040) {
        expect(before.tabPadding).toBeGreaterThanOrEqual(8)
        expect(before.buttonHeight).toBeGreaterThanOrEqual(44)
        expect(before.tabBottom).toBe(viewport.height)
        // A changing viewport approximates toolbar expansion, not Safari chrome.
        await page.setViewportSize({ ...viewport, height: viewport.height - 120 })
        const smaller = await inspect()
        expect(smaller.appHeight).toBe(smaller.viewportHeight)
        expect(smaller.tabBottom).toBe(smaller.viewportHeight)
        expect(smaller.buttonHeight).toBeGreaterThanOrEqual(44)
        // Model safe areas because desktop WebKit does not expose iPad insets.
        await page.addStyleTag({ content: '.app { --mobile-topbar-height: 76px; --mobile-tabs-height: 100px; } .topbar { padding-top: 24px; } .mobile-tabs { padding-bottom: 42px; }' })
        expect((await inspect()).buttonHeight).toBeGreaterThanOrEqual(44)
      } else {
        await expect(page.locator('.mobile-tabs')).toBeHidden()
        const controls = await page.locator('.reader-chrome').boundingBox()
        const scroll = await page.locator('.article-scroll').boundingBox()
        expect(scroll!.y).toBeCloseTo(controls!.y + controls!.height, 0)
      }
      await scrollTo(page, 240)
      await page.locator('.article-view').focus()
      await expect(page.locator('.topbar')).toHaveCSS('transform', 'none')
      await page.getByRole('textbox', { name: 'Search articles' }).tap()
      await expect(page.getByRole('textbox', { name: 'Search articles' })).toBeFocused()
    })

    test('changes articles without a transparent document or a moving header', async ({ page }) => {
      await openReader(page)
      await page.evaluate(() => {
        const samples: { title: string | null; opacity: string; animation: string; top: number; chromeAnimations: number }[] = []
        Object.assign(window, { navigationSamples: samples })
        const sample = () => {
          const doc = document.querySelector('.article-document')!
          const style = getComputedStyle(doc)
          samples.push({ title: doc.querySelector('h1')?.textContent || null, opacity: style.opacity,
            animation: style.animationName, top: document.querySelector('.article-scroll')!.scrollTop,
            chromeAnimations: [...document.querySelectorAll('.topbar, .reader-chrome, .mobile-tabs')].flatMap(el => el.getAnimations()).length })
          if (samples.length < 90) requestAnimationFrame(sample)
        }
        requestAnimationFrame(sample)
      })
      if (viewport.width <= 1040) {
        await page.locator('.article-scroll').evaluate(el => { el.scrollTop = el.scrollHeight })
        await expect(page.locator('.article-edge-zone.next.ready')).toHaveCount(1)
        await page.locator('.article-scroll').dispatchEvent('touchend')
      } else await page.getByRole('button', { name: 'Next', exact: true }).click()
      await expect(page.locator('.article-header h1')).toHaveText('Synthetic article b')
      await page.evaluate(async () => { for (let i = 0; i < 15; i++) await new Promise(requestAnimationFrame) })
      const samples = await page.evaluate(() => (window as unknown as { navigationSamples: { title: string | null; opacity: string; animation: string; top: number; chromeAnimations: number }[] }).navigationSamples)
      const destination = samples.filter(sample => sample.title === 'Synthetic article b')
      expect(destination.length).toBeGreaterThan(0)
      expect(destination.every(sample => sample.opacity === '1' && sample.animation === 'none')).toBe(true)
      expect(destination.every(sample => sample.chromeAnimations === 0)).toBe(true)
      expect(destination.every(sample => sample.top === (viewport.width <= 1040 ? 96 : 0))).toBe(true)
      expect(samples.every(sample => sample.title === 'Synthetic article a' || sample.title === 'Synthetic article b')).toBe(true)
      await page.getByRole('button', { name: 'Previous', exact: true }).click()
      await expect(page.locator('.article-header h1')).toHaveText('Synthetic article a')
      await expect(page.locator('.article-document')).toHaveCSS('animation-name', 'none')
    })

    for (const reducedMotion of ['no-preference', 'reduce'] as const) {
      test(`retains content across slow feed navigation and late images, motion=${reducedMotion}`, async ({ page }) => {
        await page.emulateMedia({ reducedMotion })
        await openReader(page, false, true)
        const scroll = await page.locator('.article-scroll').elementHandle()
        await page.getByRole('button', { name: 'Next', exact: true }).click()
        await expect(page.locator('.article-header h1')).toHaveText('Synthetic article b')
        let release!: () => void
        const response = new Promise<void>(resolve => { release = resolve })
        let requests = 0
        const c = { ...entry('c'), feedId: 'second', contentHtml: '<img src="/fixture-tall.svg" width="600" height="900" alt="Tall fixture">' + entry('c').contentHtml }
        let releaseImage!: () => void
        const imageResponse = new Promise<void>(resolve => { releaseImage = resolve })
        await page.route('**/fixture-tall.svg', async route => {
          await imageResponse
          await route.fulfill({ contentType: 'image/svg+xml', body: '<svg xmlns="http://www.w3.org/2000/svg" width="600" height="900"><rect width="600" height="900" fill="teal"/></svg>' })
        })
        await page.route('**/api/entries?**', async route => {
          if (new URL(route.request().url()).searchParams.get('id') !== 'second') return route.fallback()
          requests++
          await response
          await route.fulfill({ json: { items: [c, { ...entry('d'), feedId: 'second', contentHtml: '<img src="data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%22600%22 height=%22100%22/%3E" width="600" height="100" alt="Short fixture">' + entry('d').contentHtml }], continuation: '' } })
        })
        await page.getByRole('button', { name: 'Next', exact: true }).click()
        await expect.poll(() => requests).toBe(1)
        await expect(page.locator('.article-navigation-status')).toBeVisible()
        await expect(page.locator('.article-header h1')).toHaveText('Synthetic article b')
        // Repeated keyboard and touch releases must not start another request.
        await page.keyboard.press('j')
        await page.keyboard.press('j')
        await page.locator('.article-scroll').dispatchEvent('touchend')
        expect(requests).toBe(1)
        release()
        await expect(page.locator('.article-header h1')).toHaveText('Synthetic article c')
        await expect(page.locator('.article-navigation-status')).toHaveCount(0)
        expect(await scroll!.evaluate(el => el === document.querySelector('.article-scroll'))).toBe(true)
        const beforeImage = await geometry(page)
        releaseImage()
        await expect.poll(() => page.getByAltText('Tall fixture').evaluate((el: HTMLImageElement) => el.naturalHeight)).toBe(900)
        expect(await geometry(page)).toEqual(beforeImage)
        await page.getByRole('button', { name: 'Next', exact: true }).click()
        await expect(page.locator('.article-header h1')).toHaveText('Synthetic article d')
        await page.getByRole('button', { name: 'Previous', exact: true }).click()
        await expect(page.locator('.article-header h1')).toHaveText('Synthetic article c')
        await page.getByRole('button', { name: 'Previous', exact: true }).click()
        await expect(page.locator('.article-header h1')).toHaveText('Synthetic article b')
        await expect(page.locator('.article-document')).toHaveCSS('animation-name', 'none')
      })
    }
  })
}

for (const viewport of [{ width: 820, height: 1180 }, { width: 1180, height: 820 }]) {
  test(`keeps header controls below the home-screen edge blur at ${viewport.width}x${viewport.height}`, async ({ page }) => {
    await page.setViewportSize(viewport)
    await openReader(page)
    // Browsers can't emulate an iOS home-screen app, so set the band it would add.
    await page.addStyleTag({ content: ':root { --top-inset: 40px; --topbar-row: 44px; }' })
    const header = await page.locator('.topbar').boundingBox()
    expect(header!.y).toBe(0)
    expect(header!.height).toBe(84)
    for (const control of [page.locator('.wordmark'), page.getByRole('textbox', { name: 'Search articles' })]) {
      const box = (await control.boundingBox())!
      expect(box.y).toBeGreaterThanOrEqual(40)
      expect(box.y + box.height).toBeLessThanOrEqual(84)
    }
    const chrome = await page.locator('.reader-chrome').boundingBox()
    expect(chrome!.y).toBeGreaterThanOrEqual(header!.y + header!.height - 1)
  })
}


test('keeps alternate video sources without modern URL helpers and limits mounted players', async ({ page }) => {
  await page.addInitScript(() => Object.defineProperty(URL, 'parse', { value: undefined }))
  const url = 'https://example.test/clip.mp4'
  const files = Array.from({ length: MAX_ENCLOSURES + 5 }, (_, i) => ({ url: i ? url + '?' + i : url, type: 'video/mp4' }))
  await openReader(page, false, false, { enclosures: files, contentHtml: `
    <video preload="none" src="/clip.mp4"><source src="/alternate.webm"></video>
    <video preload="none"><source src="/clip.mp4"><source src="/alternate.webm"></video>
    <video src="/clip.mp4"></video>` })
  await expect(page.locator('.enclosure-player')).toHaveCount(MAX_ENCLOSURES)
  const inline = page.locator('.article-content video')
  await expect(inline).toHaveCount(2)
  await expect(inline.locator('source')).toHaveCount(2)
  expect(await inline.locator('source').evaluateAll(nodes => nodes.map(source => (source as HTMLSourceElement).src)))
    .toEqual(['https://example.test/alternate.webm', 'https://example.test/alternate.webm'])
  await expect(page.locator('.article-content [src="/clip.mp4"]')).toHaveCount(0)
})

test('keeps the feed photo in the body and offers playback only for the video file', async ({ page }) => {
  const photo = 'https://example.test/photo.svg'
  await page.route(photo, route => route.fulfill({ contentType: 'image/svg+xml', body: '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"/>' }))
  await openReader(page, false, false, { thumbnailUrl: photo, contentHtml: `<p>Intro.</p><img src="${photo}">`,
    enclosures: [{ url: 'https://www.youtube.com/embed/synthetic', type: 'video' }, { url: 'https://example.test/clip.mp4', type: 'video/mp4' }] })
  await expect(page.getByRole('button', { name: 'Play video for Synthetic article a' })).toBeVisible()
  await expect(page.locator('.article-column img')).toHaveCount(1)
  await expect(page.locator('.article-content img')).toHaveAttribute('src', photo)
})

test('uses the opening full-text figure and restores the feed thumbnail in feed view', async ({ page }) => {
  const thumbnail = 'https://example.test/cover.webp'
  const fullImage = 'https://example.test/cover_og.jpg'
  for (const url of [thumbnail, fullImage]) {
    await page.route(url, route => route.fulfill({ contentType: 'image/svg+xml', body: '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"/>' }))
  }
  await openReader(page, false, false, { thumbnailUrl: thumbnail })
  await expect(page.locator('.article-lead-image img')).toHaveAttribute('src', thumbnail)
  await page.route('**/api/fulltext', route => route.fulfill({ json: {
    contentHtml: `<figure><img src="${fullImage}"></figure><div class="page"><p>Full story.</p></div>`, readingMinutes: 2,
  } }))
  await page.getByRole('button', { name: 'Fetch full article' }).click()
  await expect(page.locator('.article-content img')).toHaveAttribute('src', fullImage)
  await expect(page.locator('.article-lead-image')).toHaveCount(0)
  await page.getByText('Article options', { exact: true }).click()
  await page.getByRole('button', { name: 'Show feed version' }).click()
  await expect(page.locator('.article-lead-image img')).toHaveAttribute('src', thumbnail)
})

test('keeps a video enclosure in the same space when playback starts', async ({ page }) => {
  const poster = 'https://example.test/cover.svg'
  const clip = 'https://example.test/clip.mp4'
  let requested = false
  await page.route(poster, route => route.fulfill({ contentType: 'image/svg+xml',
    body: '<svg xmlns="http://www.w3.org/2000/svg" width="360" height="640"><rect width="360" height="640" fill="navy"/></svg>' }))
  await page.route(clip, route => { requested = true; return route.abort() })
  await openReader(page, false, false, { enclosures: [{ url: clip, type: 'video/mp4' }], thumbnailUrl: poster,
    contentHtml: '<p>Clip from the feed.</p>' })
  await expect(page.locator('.article-lead-image')).toHaveCount(0)
  const image = page.locator('.enclosure-player img')
  const play = page.getByRole('button', { name: 'Play video for Synthetic article a' })
  await expect.poll(() => image.evaluate((img: HTMLImageElement) => img.naturalHeight)).toBe(640)
  await play.scrollIntoViewIfNeeded()
  const before = await image.boundingBox()
  expect(requested).toBe(false)
  await play.click()
  await expect.poll(() => requested).toBe(true)
  const player = page.locator('.enclosure-player video')
  await expect(player).toBeVisible()
  expect(await player.boundingBox()).toEqual(before)
})

test('keeps the mini-player through articles, libraries and layout changes', async ({ page, context }) => {
  await page.setViewportSize({ width: 320, height: 812 })
  const url = 'https://media.example.test/episode.wav'
  const video = 'https://media.example.test/clip.mp4'
  const requests: string[] = []
  // Two minutes of silent mono PCM at 8 kHz.
  const wave = Buffer.concat([Buffer.from('UklGRiT6AABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQD6AAA=', 'base64'), Buffer.alloc(960_000, 128)])
  wave.writeUInt32LE(wave.length - 8, 4)
  wave.writeUInt32LE(wave.length - 44, 40)
  await page.route('https://media.example.test/**', async route => {
    requests.push(route.request().url())
    if (route.request().url() !== url) return route.abort()
    const range = /^bytes=(\d+)-(\d*)$/.exec(route.request().headers().range || '')
    const start = Number(range?.[1] || 0)
    const end = Math.min(range?.[2] ? Number(range[2]) : wave.length - 1, wave.length - 1)
    await route.fulfill({ contentType: 'audio/wav', status: range ? 206 : 200,
      headers: { 'Accept-Ranges': 'bytes', ...(range && { 'Content-Range': `bytes ${start}-${end}/${wave.length}` }) },
      body: wave.subarray(start, end + 1) })
  })
  await openReader(page, false, false, { enclosures: [{ url, type: 'audio/wav', position: 2.5 }, { url: video, type: 'video/mp4' }],
    contentHtml: `<video controls preload="auto"><source src="${video}"></video><p>Episode notes.</p>` })
  const audio = page.locator('audio')
  const mini = page.getByRole('region', { name: 'Audio mini-player' })
  const tabs = page.getByRole('navigation', { name: 'Mobile navigation' })
  const play = page.getByRole('button', { name: 'Play audio 1 for Synthetic article a' })
  await expect(audio).toHaveAttribute('preload', 'none')
  await expect(page.locator('.article-content video')).toHaveCount(0)
  await expect(page.locator('.enclosure-player video')).toHaveAttribute('preload', 'none')
  await page.getByText('Article options', { exact: true }).click()
  await page.getByRole('button', { name: 'Save offline' }).click()
  await expect(page.getByText('Saved for offline reading on this device')).toBeVisible()
  await context.setOffline(true)
  await expect(play).toBeDisabled()
  await expect(page.getByText('Connect to the internet to start audio.')).toBeVisible()
  await context.setOffline(false)
  await expect(play).toBeEnabled()
  expect(requests).toEqual([])
  await play.focus()
  await play.press('Enter')
  await expect.poll(() => requests).toContain(url)
  expect(requests).not.toContain(video)
  await expect.poll(() => audio.evaluate((el: HTMLAudioElement) => el.currentTime)).toBeGreaterThanOrEqual(2.5)
  await expect(mini.getByRole('button', { name: 'Pause audio' })).toBeVisible()
  await expect(page.getByRole('button', { name: 'Playing in mini-player' })).toBeVisible()
  if (await page.evaluate(() => typeof MediaMetadata === 'function' && !!navigator.mediaSession)) {
    await expect.poll(() => page.evaluate(() => navigator.mediaSession.metadata?.title)).toBe('Synthetic article a')
  }

  const readerPane = page.locator('.reader-pane')
  for (const width of [320, 820, 1200, 320]) {
    await page.setViewportSize({ width, height: 812 })
    await expect(readerPane).toBeVisible()
    const bar = (await mini.boundingBox())!
    const reader = (await readerPane.boundingBox())!
    expect(reader.y + reader.height).toBeCloseTo(bar.y, 0)
    expect(bar.x + bar.width).toBeLessThanOrEqual(width)
    if (width <= 1040) expect(bar.y + bar.height).toBeCloseTo((await tabs.boundingBox())!.y, 0)
  }

  await audio.evaluate(el => { el.dataset.originalPlayer = 'true' })
  await tabs.getByRole('button', { name: 'Stories' }).click()
  await page.getByRole('button', { name: 'Synthetic article b', exact: true }).click()
  await expect(page.locator('.article-header h1')).toHaveText('Synthetic article b')
  for (const library of ['Pulse', 'Briefings', 'Highlights']) {
    await tabs.getByRole('button', { name: 'Sources' }).click()
    await page.locator('.source-nav').getByRole('button', { name: library, exact: true }).click()
    await expect(page.getByRole('heading', { name: library, exact: true })).toBeVisible()
    await expect(mini.getByRole('button', { name: 'Pause audio' })).toBeVisible()
    await expect(audio).toHaveAttribute('data-original-player', 'true')
    if (library === 'Pulse') {
      const collections = (await page.getByRole('group', { name: 'Collections' }).boundingBox())!
      expect(collections.y + collections.height).toBeLessThan((await mini.boundingBox())!.y)
    }
  }
  await mini.getByRole('button', { name: 'Open article Synthetic article a' }).click()
  await expect(page.locator('.article-header h1')).toHaveText('Synthetic article a')
  await expect(audio).toHaveCount(1)
  expect(await audio.evaluate((el: HTMLAudioElement) => el.paused)).toBe(false)
  await mini.getByRole('button', { name: 'Pause audio' }).click()
  const progress = mini.getByRole('slider', { name: 'Audio position' })
  await progress.press('Home')
  await expect.poll(() => audio.evaluate((el: HTMLAudioElement) => el.currentTime)).toBe(0)
  await mini.getByRole('button', { name: 'Skip forward 30 seconds' }).click()
  await expect.poll(() => audio.evaluate((el: HTMLAudioElement) => el.currentTime)).toBe(30)
  const saved = page.waitForRequest(request => request.url().endsWith('/api/playback') && request.postDataJSON().position === 5)
  await audio.evaluate((el: HTMLAudioElement) => { el.currentTime = 5 })
  expect((await saved).postDataJSON()).toMatchObject({ id: 'a', url, position: 5, updatedAt: expect.any(Number) })
  await mini.getByRole('button', { name: 'Close mini-player' }).click()
  await expect(mini).toBeHidden()
  await expect(audio).not.toHaveAttribute('src', /.+/)
  if (await page.evaluate(() => !!navigator.mediaSession)) expect(await page.evaluate(() => navigator.mediaSession.metadata)).toBeNull()
  await tabs.getByRole('button', { name: 'Sources' }).click()
  await page.getByRole('button', { name: 'Offline articles' }).click()
  await page.locator('.story-row').filter({ hasText: 'Synthetic article a' }).click()
  await audio.evaluate((el: HTMLAudioElement) => {
    el.addEventListener('seeking', () => { el.dataset.resume = String(el.currentTime) }, { once: true })
  })
  await play.click()
  await expect.poll(() => audio.getAttribute('data-resume').then(Number)).toBeCloseTo(5, 1)
})

test('the upgrade choice leaves the 390px reader in place when it appears and when dismissed by keyboard', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 })
  await page.addInitScript(() => localStorage.setItem('paper-reader-width', 'standard'))
  let release!: () => void
  const preferencesReady = new Promise<void>(resolve => { release = resolve })
  await openReader(page, false, false, undefined, preferencesReady)
  const before = await geometry(page)
  const status = page.locator('#root > section').getByRole('status')
  await expect(status).toBeEmpty()
  const initialRegion = await status.elementHandle()
  release()
  const notice = page.getByRole('region', { name: 'Reading preferences' })
  await expect(notice.getByRole('status')).toContainText('Use this browser')
  expect(await initialRegion!.evaluate(node => node.isConnected && node.textContent)).toContain('Use this browser')
  expect(await geometry(page)).toEqual(before)
  await notice.getByRole('button', { name: 'Share preferences' }).focus()
  await page.keyboard.press('Tab')
  await expect(notice.getByRole('button', { name: 'Keep on this device' })).toBeFocused()
  await page.keyboard.press('Enter')
  await expect(notice).toHaveCount(0)
  expect(await geometry(page)).toEqual(before)
})

test('selects offline copies and keeps the storage limit at phone width', async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 700 })
  await openReader(page)
  await page.getByRole('button', { name: 'Stories', exact: true }).click()
  await page.getByText('Offline downloads', { exact: true }).click()
  const limit = page.getByRole('spinbutton', { name: 'Storage limit in MiB' })
  await limit.fill('1')
  await page.getByRole('button', { name: 'Select articles' }).click()
  await page.getByRole('checkbox', { name: 'Select Synthetic article a' }).check()
  await expect(page.getByRole('button', { name: 'Download selected (1)' })).toBeInViewport()
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true)
  await page.reload()
  await page.getByText('Offline downloads', { exact: true }).click()
  await expect(limit).toHaveValue('1')
})
