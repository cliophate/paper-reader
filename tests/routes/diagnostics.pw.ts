import { expect, test } from '@playwright/test'
import fixture from '../fixtures/metrickit.json' with { type: 'json' }

test('shows app diagnostics, opens stack frames and switches off intake', async ({ request, page }, testInfo) => {
  const settings = '/api/settings/diagnostics'
  const original = await (await request.get(settings)).json()
  const now = Date.now()
  const client = {
    platform: 'ipados', appVersion: '0.1.3', build: '10502', os: '26.2', model: 'iPad16,1',
    installId: '00000000-0000-4000-8000-000000000003',
  }
  const date = (daysAgo: number) => new Date(now - daysAgo * 86_400_000).toISOString()
  const days = Array.from({ length: 28 }, (_, index) => {
    const count = index % 6 === 0 ? 0 : (index * 7) % 17 + 3
    return {
      day: date(index).slice(0, 10),
      counts: { articleOpened: count * 2, articleReadAuto: count, starred: Math.floor(count / 2), syncSucceeded: index % 8 + 1 },
      timings: { articleOpen: { count: count + 1, p50Ms: 66 + count, p90Ms: 145 + count, maxMs: 220 } },
    }
  })
  const postUsage = () => request.post('/api/diagnostics/usage', { data: { client, days } })
  expect((await postUsage()).status()).toBe(202)
  expect((await request.post('/api/diagnostics/usage', { data: {
    client: { ...client, appVersion: '0.1.2', build: '10201' },
    days: [{ day: date(60).slice(0, 10), counts: { offlineSession: 9 }, timings: {} }],
  } })).status()).toBe(202)
  expect((await request.post('/api/diagnostics/reports', { data: { client, reports: [
    { kind: 'metric', receivedAt: date(0), payload: fixture.metric },
    { kind: 'diagnostic', receivedAt: date(0), payload: fixture.diagnostic },
  ] } })).status()).toBe(202)

  await page.addInitScript(() => {
    localStorage.setItem('paper-theme', localStorage.getItem('diagnostics-test-theme') ?? 'light')
  })
  async function openSettings() {
    await page.goto('/')
    await page.getByRole('button', { name: 'Settings', exact: true }).click()
    await page.getByRole('button', { name: 'Diagnostics', exact: true }).click()
    const heading = page.getByRole('heading', { name: 'Daily usage' })
    await expect(heading).toBeVisible()
    await expect(page.getByRole('img', { name: 'Daily counts for article opened' })).toBeVisible()
  }
  try {
    await page.setViewportSize({ width: 1280, height: 900 })
    await openSettings()
    const panel = page.getByRole('dialog', { name: 'Settings' })
    await expect(page.getByRole('button', { name: '30 days' })).toHaveAttribute('aria-pressed', 'true')
    const firstChart = page.locator('.diagnostics-usage-row').first()
    await expect.poll(() => firstChart.evaluate(row => {
      const [label, chart, count] = Array.from(row.children, item => item.getBoundingClientRect())
      return chart.width > 200 && label.right < chart.left && chart.right < count.left
        && label.top < chart.bottom && label.bottom > chart.top
    })).toBe(true)
    await expect(page.getByRole('heading', { name: '0.1.2' })).toHaveCount(0)
    await expect(page.getByText('MetricKit highlights')).toBeAttached()
    await panel.screenshot({ path: testInfo.outputPath('diagnostics-light.png'), animations: 'disabled' })
    await page.getByRole('button', { name: '90 days' }).click()
    await expect(page.getByRole('heading', { name: '0.1.2' })).toBeAttached()
    await page.getByText('Daily counts', { exact: true }).click()
    await expect(page.getByRole('table')).toBeVisible()
    await page.getByRole('button', { name: '7 days' }).click()
    await expect(page.getByRole('heading', { name: '0.1.2' })).toHaveCount(0)
    await page.getByText('Daily counts', { exact: true }).click()
    await expect(page.getByRole('table').getByRole('row')).toHaveCount(8)

    await page.evaluate(() => localStorage.setItem('diagnostics-test-theme', 'dark'))
    await openSettings()
    await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark')
    await panel.screenshot({ path: testInfo.outputPath('diagnostics-dark.png'), animations: 'disabled' })

    await page.setViewportSize({ width: 390, height: 844 })
    await page.evaluate(() => localStorage.setItem('diagnostics-test-theme', 'black'))
    await openSettings()
    await expect(page.locator('html')).toHaveAttribute('data-theme', 'black')
    const crash = page.getByRole('button', { name: /^Crash Paper/ })
    await crash.click()
    const ownFrames = page.locator('.diagnostics-binary.own').filter({ hasText: 'Paper.FixtureReader.loadList()' })
    await expect(ownFrames).toContainText('Paper.FixtureReader.applySnapshot()')
    await expect(page.getByText('SyntheticRender()')).toBeVisible()
    await expect(page.getByText('+0x200')).toBeVisible()
    await expect(page.getByText('SyntheticWorker()')).toHaveCount(0)
    await page.getByRole('button', { name: 'Thread 2' }).click()
    await expect(page.getByText('SyntheticWorker()')).toBeVisible()
    await page.getByRole('button', { name: /Thread 1/ }).click()
    await ownFrames.scrollIntoViewIfNeeded()
    await expect.poll(() => page.locator('.diagnostics-settings').evaluate(node => node.scrollWidth <= node.clientWidth)).toBe(true)
    await panel.screenshot({ path: testInfo.outputPath('diagnostics-black-mobile.png'), animations: 'disabled' })

    const intake = page.getByRole('checkbox', { name: 'Accept app diagnostics' })
    await expect(intake).toBeChecked()
    await intake.click()
    await expect(intake).not.toBeChecked()
    expect(await (await request.get('/api/status')).json()).toMatchObject({ features: { diagnostics: false } })
    expect((await postUsage()).status()).toBe(204)
    await expect(crash).toBeAttached()
  } finally {
    expect((await request.put(settings, { data: original })).ok()).toBe(true)
  }
})
