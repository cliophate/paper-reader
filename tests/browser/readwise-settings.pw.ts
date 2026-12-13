import { expect, test } from '@playwright/test'
import type { ReadwiseSyncStatus } from '../../src/shared/readwise'

test('verifies Readwise credentials, enables sync and shows backfill progress', async ({ page }) => {
  await page.setViewportSize({ width: 1500, height: 900 })
  const status: ReadwiseSyncStatus = { tokenConfigured: false, tokenVerified: false, enabled: false,
    lastError: null, lastSyncedAt: null, pending: 0, backfill: null, retryAt: null }
  await page.route('**/api/**', async route => {
    const request = route.request()
    const path = new URL(request.url()).pathname
    if (path === '/api/auth/status') return route.fulfill({ json: { enabled: false, authenticated: false } })
    if (path === '/api/status') return route.fulfill({ json: { backend: 'standalone', sync: {} } })
    if (path === '/api/entries') return route.fulfill({ json: { items: [], continuation: '' } })
    if (path === '/api/organization') return route.fulfill({ json: { backend: 'standalone', revision: 1, capabilities: {}, navigation: { folders: [], uncategorized: [], unread: 0, starred: 0 } } })
    if (path === '/api/events') return route.fulfill({ contentType: 'text/event-stream', body: ': fixture\n\n' })
    if (path === '/api/feed-checks') return route.fulfill({ json: { backend: 'standalone', enabled: false, feeds: [], folders: [] } })
    if (path === '/api/feed-checks/maintenance') return route.fulfill({ json: { staleDays: [90, 182, 365], articleCounts: {} } })
    if (!path.startsWith('/api/settings/readwise')) return route.fulfill({ json: [] })
    if (path.endsWith('/verify')) {
      expect(request.postDataJSON()).toEqual({ token: 'synthetic-browser-fixture' })
      status.tokenConfigured = status.tokenVerified = true
    } else if (path.endsWith('/backfill')) {
      status.backfill = { total: 2, completed: 1 }
      status.pending = 1
    } else if (request.method() === 'PATCH') status.enabled = request.postDataJSON().enabled
    await route.fulfill({ json: status })
  })
  await page.goto('/')
  await expect(page.locator('.app')).toBeVisible()
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await page.getByRole('navigation', { name: 'Settings sections' }).getByRole('button', { name: 'Readwise' }).click()
  const panel = page.getByRole('region', { name: 'Readwise highlights' })
  const toggle = panel.getByRole('checkbox', { name: 'Send highlights to Readwise' })
  const send = panel.getByRole('button', { name: 'Send existing highlights' })
  const token = panel.getByLabel('Access token')
  await expect(toggle).toBeDisabled()
  await expect(send).toBeDisabled()
  await token.fill('synthetic-browser-fixture')
  await panel.getByRole('button', { name: 'Verify', exact: true }).click()
  await expect(token).toHaveValue('')
  await expect(toggle).not.toBeChecked()
  await toggle.click()
  await expect(toggle).toBeChecked()
  await send.click()
  await expect(panel.getByText('Processed 1 of 2 existing highlights.')).toBeVisible()
  await expect(send).toBeDisabled()
  status.backfill!.completed = 2
  status.lastSyncedAt = '2026-01-02T03:04:05Z'
  status.pending = 0
  await expect(panel.getByText('Finished processing existing highlights.')).toBeVisible()
  status.enabled = status.tokenVerified = false
  status.lastError = 'Readwise rejected the token. Verify a valid token to resume sync.'
  await expect(panel.getByRole('alert')).toHaveText(status.lastError)
  await expect(toggle).toBeDisabled()
})
