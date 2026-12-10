import { expect, test } from '@playwright/test'

test('validates label names and filters the archive by label membership', async ({ request }) => {
  const { items } = await (await request.get('/api/entries?unread=0')).json()
  const entry = items.find((item: { title: string }) => item.title === 'Synthetic article 1')
  const url = '/api/entries/' + encodeURIComponent(entry.id) + '/labels'
  expect((await request.post('/api/labels', { data: { title: ' a ' } })).status()).toBe(400)
  expect((await request.post('/api/labels', { data: { title: 'ａ' } })).status()).toBe(409)

  const created = await request.post('/api/labels', { data: { title: 'Zeta fixture' } })
  expect(created.status()).toBe(201)
  const { id } = await created.json()
  let other: number | undefined
  try {
    expect((await request.post('/api/labels', { data: { title: 'zeta fixture' } })).status()).toBe(409)
    expect((await request.patch('/api/labels/' + id, { data: { title: 'A' } })).status()).toBe(409)
    expect((await request.post(url, { data: { labelId: id, title: 'Both' } })).status()).toBe(400)
    expect((await request.post(url, { data: { labelId: 999999 } })).status()).toBe(404)
    expect((await request.post('/api/entries/missing/labels', { data: { title: 'Atomic fixture' } })).status()).toBe(404)
    expect((await request.post(url, { data: { title: 'Zeta fixture' } })).status()).toBe(409)
    const tagged = { id, title: 'Zeta fixture' }
    expect(await (await request.post(url, { data: { labelId: id } })).json()).toEqual({ labels: [tagged] })
    expect(await (await request.post(url, { data: { labelId: id } })).json()).toEqual({ labels: [tagged] })
    const { labels } = await (await request.post(url, { data: { title: 'Alpha fixture' } })).json()
    other = labels[0].id
    expect(labels).toEqual([{ id: other, title: 'Alpha fixture' }, tagged])
    expect(await (await request.get('/api/labels')).json()).toEqual([
      { id: other, title: 'Alpha fixture', count: 1, unreadCount: Number(!entry.read) },
      { ...tagged, count: 1, unreadCount: Number(!entry.read) },
    ])
    const page = await (await request.get(`/api/entries?label=${id}&unread=0&q=synthetic`)).json()
    expect(page.items).toMatchObject([{ id: entry.id, labels }])
    const detail = await (await request.post('/api/entries/item', { data: { id: entry.id } })).json()
    expect(detail.entry.labels).toEqual(labels)

    expect(await (await request.patch('/api/labels/' + id, { data: { title: 'Renamed fixture' } })).json()).toMatchObject({ id, title: 'Renamed fixture' })
    expect((await request.delete(url + '/999999')).status()).toBe(404)
    expect((await request.delete('/api/entries/missing/labels/' + id)).status()).toBe(404)
    expect(await (await request.delete(url + '/' + id)).json()).toEqual({ labels: [labels[0]] })
    expect((await (await request.get(`/api/entries?kind=label&id=${id}&unread=0`)).json()).items).toEqual([])
    expect(await (await request.delete('/api/labels/' + id)).json()).toEqual({ ok: true })
    expect((await request.delete('/api/labels/' + id)).status()).toBe(404)
    expect((await request.patch('/api/labels/' + id, { data: { title: 'Missing fixture' } })).status()).toBe(404)
    expect((await request.get('/api/entries?label=' + id)).status()).toBe(404)
  } finally {
    if (other !== undefined) await request.delete('/api/labels/' + other)
    await request.delete('/api/labels/' + id)
  }
})

test('manages labels in the sidebar and on an open article', async ({ page, request }) => {
  await page.goto('/')
  const title = 'Reader label fixture'
  try {
    await page.getByRole('button', { name: 'Create label', exact: true }).click()
    await page.getByLabel('Name', { exact: true }).fill(title)
    await page.getByRole('button', { name: 'Save label' }).click()
    const source = page.locator('.label-source-row .source-row').filter({ hasText: title })
    await expect(source).toBeVisible()

    const { items } = await (await request.get('/api/entries?unread=0')).json()
    const article = items.find((item: { title: string }) => item.title === 'Synthetic article 1')
    await page.goto('/a/' + article.linkNumber)
    await page.getByRole('button', { name: 'Add label' }).click()
    await page.getByLabel('Choose label').selectOption({ label: title })
    await page.getByRole('button', { name: 'Add', exact: true }).click()
    await expect(page.getByRole('button', { name: 'Remove label ' + title })).toBeVisible()

    await source.click()
    await expect(page).toHaveURL(/\/label\/\d+/)
    const labelUrl = page.url()
    await page.reload()
    await expect(page).toHaveURL(labelUrl)
    await expect(page.locator('.story-row')).toHaveCount(1)
    await page.locator('.story-row').click()
    await page.getByRole('button', { name: 'Remove label ' + title }).click()
    await expect(page.getByRole('button', { name: 'Remove label ' + title })).toHaveCount(0)

    await page.getByRole('button', { name: 'Edit label ' + title }).click()
    await page.getByLabel('Name', { exact: true }).fill('Renamed reader label')
    await page.getByRole('button', { name: 'Save label' }).click()
    await expect(page.getByRole('heading', { name: 'Renamed reader label' })).toBeVisible()
    await page.getByRole('button', { name: 'Edit label Renamed reader label' }).click()
    page.once('dialog', dialog => dialog.accept())
    await page.getByRole('button', { name: 'Delete label' }).click()
    await expect(page.getByRole('heading', { name: 'All articles' })).toBeVisible()
  } finally {
    const labels = await (await request.get('/api/labels')).json()
    for (const label of labels.filter((item: { title: string }) => [title, 'Renamed reader label'].includes(item.title))) {
      await request.delete('/api/labels/' + label.id)
    }
  }
})
