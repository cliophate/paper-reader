import { expect, test, type Page } from '@playwright/test'
import { readFile } from 'node:fs/promises'
import type { PassageAnchor } from '../../src/shared/annotations'

// The Android app renders this page. ReaderFixtureTest.kt keeps the fixture equal to its output.
const fixture = await readFile('tests/fixtures/android-reader.html', 'utf8')
const scripts = (await Promise.all(['ReaderPassage.js', 'ReaderSelection.js']
  .map(name => readFile('apps/android/app/src/main/assets/reader/' + name, 'utf8')))).join('\n')
const address = 'https://appassets.androidplatform.net/reader/article-1'

// Android WebView is Chromium.
test.skip(({ browserName }) => browserName !== 'chromium')

// Like WebView.evaluateJavascript, this runs beside the page's policy, not under it.
function evaluate<T>(page: Page, expression: string) {
  return page.evaluate(`(() => {\nif (location.href !== ${JSON.stringify(address)}) return null;\n${scripts}\nreturn ${expression};\n})()`) as Promise<T>
}

let violations: string[]

test.beforeEach(async ({ page }) => {
  violations = []
  page.on('console', message => { if (/Content Security Policy/.test(message.text())) violations.push(message.text()) })
  const policy = /http-equiv="Content-Security-Policy" content="([^"]*)"/.exec(fixture)![1]
  await page.route('**/*', route => route.request().url() === address
    ? route.fulfill({ contentType: 'text/html; charset=utf-8', headers: { 'Content-Security-Policy': policy }, body: fixture })
    : route.abort())
  await page.goto(address)
})

test('nothing in an article runs, even where WebView has JavaScript on', async ({ page }) => {
  expect(fixture).toContain('<script>window.ran')
  await page.locator('#handler').click()
  await page.locator('#address').click()
  await page.waitForTimeout(200)
  expect(await page.evaluate('window.ran')).toBeUndefined()
  expect(page.url()).toBe(address)
  expect(violations.filter(text => /script/.test(text)).length).toBeGreaterThanOrEqual(4)
  // The app's own calls still work under the same policy.
  expect(await evaluate(page, '1 + 1')).toBe(2)
})

test('a selection across highlights saves the passage the web reader would', async ({ page }) => {
  expect(await evaluate(page, 'paperReader.selection()')).toBeNull()
  await page.evaluate(() => {
    const range = document.createRange()
    range.setStart(document.querySelector('#first em')!.firstChild!, 0)
    range.setEnd(document.querySelector('#first + p')!.lastChild!, ' sat'.length)
    getSelection()!.addRange(range)
  })
  const anchor = await evaluate<PassageAnchor>(page, 'paperReader.selection()')
  expect(anchor).toEqual({
    body: 'feed',
    quote: { exact: 'blue bird & a red bird.\nTwo\nbirds sat', prefix: 'A 🪶 ', suffix: expect.stringMatching(/^ on the wall\./) },
    position: { start: 5, end: 42 },
  })
  await page.evaluate(() => {
    getSelection()!.selectAllChildren(document.querySelector('h1')!)
  })
  expect(await evaluate(page, 'paperReader.selection()')).toBeNull()
})

test('a tap finds its highlight and leaves links alone', async ({ page }) => {
  const at = async (selector: string) => {
    const box = (await page.locator(selector).first().boundingBox())!
    return evaluate(page, `paperReader.passageAt(${box.x + box.width / 2}, ${box.y + box.height / 2})`)
  }
  expect(await at('#first em mark')).toBe('feed-6-38')
  expect(await at('#first a mark')).toBeNull()
  expect(await at('#handler')).toBeNull()
  expect(await at('.paper-note')).toBeNull()
})

test('a passage scrolls into view and the footer changes in place', async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 200 })
  expect(await evaluate(page, 'paperReader.reveal("paper-passage-feed-6-38")')).toBe(true)
  await expect(page.locator('#paper-passage-feed-6-38')).toBeInViewport()
  expect(await evaluate(page, 'paperReader.reveal("paper-passage-feed-0-1")')).toBe(false)

  const footer = page.locator('main > footer')
  await expect(footer).toContainText('Tide tables')
  await evaluate(page, 'paperReader.footer("Next folder · Design", "<b>Type</b>")')
  await expect(footer.locator('strong')).toHaveText('<b>Type</b>')
  await evaluate(page, 'paperReader.footer("", "")')
  await expect(footer).toBeHidden()
})
