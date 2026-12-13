import { expect, test } from '@playwright/test'
import type { ConnectionsSettings } from '../../src/shared/connections'
import type { ReadwiseSyncStatus } from '../../src/shared/readwise'

test('uses the shared Readwise connection and shows highlight backfill progress', async ({ page }) => {
  await page.setViewportSize({ width: 1500, height: 900 })
  const status: ReadwiseSyncStatus = { tokenConfigured: false, enabled: false,
    lastError: null, lastSyncedAt: null, pending: 0, backfill: null, retryAt: null }
  const connections: ConnectionsSettings = {
    ai: { provider: 'none', enabled: false, codexEnabled: false, discussionEnabled: false, briefingsEnabled: false, headlinesEnabled: false, collectionsEnabled: false },
    openai: { baseUrl: '', discussionModel: '', headlinesModel: '', groupingModel: '', shortlistModel: '', editorModel: '', tokenConfigured: false, tokenSource: null },
    readwise: { enabled: false, location: 'later', tokenConfigured: false, tokenSource: null },
    kirby: { enabled: false, publishUrl: '', tokenConfigured: false, tokenSource: null },
    saveDestinations: [],
    briefingDelivery: {
      smtp: { host: '', port: 587, security: 'starttls', user: '', from: '', to: '', passwordConfigured: false, passwordSource: null },
      schedule: { enabled: false, morning: '07:30', evening: '18:30' }, timeZone: 'UTC',
    },
  }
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
    if (path === '/api/settings/connections/webhooks') return route.fulfill({ json: { targets: [], deliveries: [] } })
    if (path === '/api/settings/connections') {
      if (request.method() === 'PATCH') {
        expect(request.postDataJSON()).toEqual({ readwise: { token: 'synthetic-browser-fixture', enabled: false, location: 'later' } })
        connections.readwise.tokenConfigured = status.tokenConfigured = true
        connections.readwise.tokenSource = 'settings'
      }
      return route.fulfill({ json: connections })
    }
    if (!path.startsWith('/api/settings/readwise')) return route.fulfill({ json: [] })
    if (path.endsWith('/backfill')) {
      status.backfill = { total: 2, completed: 1 }
      status.pending = 1
    } else if (request.method() === 'PATCH') {
      expect(request.postDataJSON()).toEqual({ enabled: true })
      status.enabled = true
    }
    await route.fulfill({ json: status })
  })
  await page.goto('/')
  await expect(page.locator('.app')).toBeVisible()
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  const readwiseTab = page.getByRole('navigation', { name: 'Settings sections' }).getByRole('button', { name: 'Readwise' })
  await readwiseTab.click()
  const panel = page.getByRole('region', { name: 'Readwise highlights' })
  const toggle = panel.getByRole('checkbox', { name: 'Send highlights to Readwise' })
  const send = panel.getByRole('button', { name: 'Send existing highlights' })
  await expect(toggle).toBeDisabled()
  await expect(send).toBeDisabled()
  await expect(panel.locator('input[type="password"]')).toHaveCount(0)
  await panel.getByRole('button', { name: 'Open connection settings' }).click()
  const reader = page.getByRole('form', { name: 'Readwise Reader' })
  const token = reader.getByLabel('Readwise access token')
  await token.fill('synthetic-browser-fixture')
  await reader.getByRole('button', { name: 'Save Readwise Reader' }).click()
  await expect(token).toHaveValue('')
  await readwiseTab.click()
  await expect(panel.getByText('Readwise connection token configured.')).toBeVisible()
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
  status.enabled = false
  status.lastError = 'Readwise rejected the token. Update it in Reading & connections, then turn sync on.'
  await expect(panel.getByRole('alert')).toHaveText(status.lastError)
  await expect(toggle).not.toBeChecked()
  await expect(toggle).toBeEnabled()
})
