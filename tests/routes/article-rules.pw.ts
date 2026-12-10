import { expect, test } from '@playwright/test'

for (const query of ['title:"synthetic article 4"', 'title:synthetic title~/^synthetic article 4$/i']) {
  test(`previews ${query} and opens its hidden article on a phone`, async ({ page, request }) => {
    await page.setViewportSize({ width: 390, height: 844 })
    await page.goto('/')
    await page.getByRole('button', { name: 'Settings', exact: true }).click()
    await page.getByRole('button', { name: 'Article rules', exact: true }).click()
    await page.getByRole('textbox', { name: 'Search query', exact: true }).fill(query)
    await expect(page.getByRole('button', { name: 'Save rule' })).toBeDisabled()
    await page.getByRole('button', { name: 'Preview matches' }).press('Enter')
    await expect(page.getByText('1 matching article.')).toBeVisible()
    await expect(page.getByLabel('Also apply to existing matches')).not.toBeChecked()
    if (query.includes('~/')) {
      await page.getByLabel('Mark read', { exact: true }).check()
      await expect(page.getByRole('alert')).toContainText('A regex rule can only hide articles.')
      await expect(page.getByRole('button', { name: 'Save rule' })).toBeDisabled()
      const invalid = await request.post('/api/rules', { data: { query, actions: ['hide', 'star'] } })
      expect(invalid.status()).toBe(400)
      await page.getByLabel('Mark read', { exact: true }).uncheck()
    }
    await page.getByLabel('Also apply to existing matches').check()
    await page.getByRole('button', { name: 'Save rule' }).click()
    try {
      await page.getByRole('button', { name: '1 hidden' }).click()
      expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true)
      await page.getByRole('button', { name: 'Synthetic article 4', exact: true }).press('Enter')
      await expect(page.getByRole('heading', { name: 'Synthetic article 4' }).first()).toBeVisible()
    } finally {
      const rules = await (await request.get('/api/filters')).json()
      const rule = rules.find((r: { phrase: string }) => r.phrase === query)
      if (rule) expect((await request.delete('/api/filters/' + rule.id)).ok()).toBe(true)
    }
  })
}

test('edits an existing rule in place and applies the new match to the archive', async ({ page, request }) => {
  const query = 'title:"synthetic article 2"'
  const replacement = 'title~/^synthetic article 3$/i folder:A'
  const first = await request.post('/api/rules', { data: { query, actions: ['hide'], applyExisting: true } })
  expect(first.status()).toBe(201)
  const rule = await first.json()
  const url = '/api/rules/' + rule.id
  const another = await (await request.post('/api/rules', { data: { query: 'title:unused', actions: ['hide'] } })).json()
  try {
    expect((await request.patch('/api/rules/missing', { data: { query } })).status()).toBe(404)
    expect((await request.patch(url, { data: { query: 'title~/(/' } })).status()).toBe(400)
    expect((await request.patch(url, { data: { actions: [] } })).status()).toBe(400)
    expect((await request.patch(url, { data: { query: another.phrase } })).status()).toBe(409)
    await expect.poll(async () => (await (await request.get(url + '/hidden')).json()).items.map((item: { title: string }) => item.title)).toEqual(['Synthetic article 2'])

    await page.goto('/')
    await page.getByRole('button', { name: 'Settings', exact: true }).click()
    await page.getByRole('button', { name: 'Article rules', exact: true }).click()
    const edit = page.getByRole('button', { name: 'Edit rule ' + query, exact: true })
    await edit.click()
    await expect(page.getByRole('textbox', { name: 'Search query', exact: true })).toHaveValue(query)
    await page.getByRole('textbox', { name: 'Search query', exact: true }).fill(replacement)
    await page.getByRole('button', { name: 'Cancel', exact: true }).click()
    await edit.click()
    await page.getByRole('textbox', { name: 'Search query', exact: true }).fill(replacement)
    await page.getByLabel('Also apply to existing matches').check()
    await page.getByRole('button', { name: 'Save rule' }).click()
    await expect(page.getByRole('button', { name: 'Edit rule ' + replacement, exact: true })).toBeVisible()

    await expect.poll(async () => (await (await request.get(url + '/hidden')).json()).items.map((item: { title: string }) => item.title)).toEqual(['Synthetic article 3'])
    const rules = await (await request.get('/api/filters')).json()
    expect(rules.find((item: { id: string }) => item.id === rule.id)).toMatchObject({
      phrase: replacement, matchCount: 1, matching: false, createdAt: rule.createdAt,
    })
  } finally {
    await request.delete('/api/filters/' + rule.id)
    await request.delete('/api/filters/' + another.id)
  }
})
