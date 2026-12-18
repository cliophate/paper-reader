// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ConnectionSettings } from '../src/client/components/ConnectionSettings'
import { api } from '../src/client/api'
import type { ConnectionsSettings } from '../src/shared/connections'

vi.mock('../src/client/api', () => ({ api: { connections: vi.fn(), updateConnections: vi.fn(), testAiConnection: vi.fn(), testSaveDestination: vi.fn(), briefingDeliveryHistory: vi.fn() } }))
let root: Root
let container: HTMLDivElement
let settings: ConnectionsSettings
const changed = vi.fn(async () => {})
beforeEach(() => {
  Object.assign(globalThis, { IS_REACT_ACT_ENVIRONMENT: true })
  container = document.createElement('div'); document.body.append(container); root = createRoot(container)
  settings = {
    briefingDelivery: {
      smtp: { host: '', port: 587, security: 'starttls', user: '', from: '', to: '', passwordConfigured: false, passwordSource: null },
      schedule: { enabled: false, morning: '07:30', evening: '18:30' }, timeZone: 'UTC',
    },
    ai: { provider: 'codex', enabled: false, codexEnabled: true, discussionEnabled: true, briefingsEnabled: true, headlinesEnabled: true, collectionsEnabled: true, fallbackToOpenAi: false, briefingUnreadOnly: false },
    openai: { baseUrl: 'https://api.example.test/v1', discussionModel: 'discussion', headlinesModel: 'headlines', groupingModel: 'grouping', shortlistModel: 'shortlist', editorModel: 'editor', tokenConfigured: true, tokenSource: 'environment' },
    saveDestinations: [{ id: 'readeck', name: 'Readeck', baseUrl: 'https://save.example.test', enabled: false, savedSecrets: ['token'] }],
    readwise: { enabled: true, location: 'later', tokenConfigured: true, tokenSource: 'environment' },
    kirby: { enabled: false, publishUrl: '', tokenConfigured: false, tokenSource: null },
  }
  vi.mocked(api.connections).mockResolvedValue(settings)
  vi.mocked(api.briefingDeliveryHistory).mockResolvedValue([])
  vi.mocked(api.updateConnections).mockImplementation(async patch => {
    if (patch.readwise) settings = { ...settings, readwise: { ...settings.readwise, ...patch.readwise, tokenConfigured: patch.readwise.token === null ? false : true, tokenSource: patch.readwise.token === null ? null : 'settings' } }
    if (patch.ai) settings = { ...settings, ai: { ...settings.ai, ...patch.ai } }
    if (patch.openai) {
      const { token, ...fields } = patch.openai
      settings = { ...settings, openai: { ...settings.openai, ...fields, tokenConfigured: token === null ? false : true, tokenSource: token === null ? null : 'settings' } }
    }
    return settings
  })
})
afterEach(async () => { await act(async () => root.unmount()); document.body.innerHTML = ''; vi.resetAllMocks() })
const form = (name: string) => container.querySelector<HTMLFormElement>(`form[aria-label="${name}"]`)!
async function render() { await act(async () => root.render(<ConnectionSettings onChanged={changed} />)) }
async function submit(element: HTMLFormElement) { await act(async () => { element.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })) }) }
async function enter(input: HTMLInputElement, value: string) {
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
    input.dispatchEvent(new Event('input', { bubbles: true }))
  })
}

describe('connection settings forms', () => {
  it('tests an unsaved destination, keeps stored credentials blank and clears the replacement after saving', async () => {
    await render()
    const connection = form('Readeck')
    const input = connection.querySelector<HTMLInputElement>('input[type="password"]')!
    expect(input.value).toBe('')
    await enter(input, 'synthetic-new-token')
    const test = [...connection.querySelectorAll('button')].find(button => button.textContent === 'Test connection')!
    await act(async () => test.click())
    const patch = { enabled: false, baseUrl: 'https://save.example.test', token: 'synthetic-new-token' }
    expect(api.testSaveDestination).toHaveBeenCalledWith('readeck', patch)
    expect(api.updateConnections).not.toHaveBeenCalled()
    await submit(connection)
    expect(api.updateConnections).toHaveBeenCalledWith({ readeck: patch })
    expect(input.value).toBe('')
  })

  it('shows setup instructions and keeps existing tokens out of password fields', async () => {
    await render()
    expect(container.textContent).toContain('Every connection is optional')
    expect(container.textContent).toContain('Kirby\'s standard API alone will not work')
    expect(container.textContent).toContain('codex login --device-auth')
    expect(container.querySelector('a[href="https://readwise.io/access_token"]')).not.toBeNull()
    const input = form('Readwise Reader').querySelector<HTMLInputElement>('input[type="password"]')!
    expect(input.value).toBe('')
    expect(input.autocomplete).toBe('new-password')
    expect(form('Readwise Reader').textContent).toContain('provided by the server environment')
    await submit(form('Readwise Reader'))
    expect(api.updateConnections).toHaveBeenCalledWith({ readwise: { enabled: true, location: 'later' } })
    expect(changed).toHaveBeenCalledOnce()
  })

  it('shows worker availability and keeps deployment details out of saved settings', async () => {
    settings.aiRuntime = { available: false, message: 'AI is unavailable. Configure and start the isolated AI worker.' }
    await render()
    expect(form('AI features').textContent).toContain(settings.aiRuntime.message)
    expect(form('AI features').textContent).toContain('--no-deps paper-ai codex login')
    await submit(form('AI features'))
    expect(api.updateConnections).toHaveBeenCalledWith({ ai: settings.ai })
  })

  it('saves a replacement token and clears it from the form after saving', async () => {
    await render()
    const input = form('Readwise Reader').querySelector<HTMLInputElement>('input[type="password"]')!
    await enter(input, 'synthetic-ui-token')
    await submit(form('Readwise Reader'))
    expect(api.updateConnections).toHaveBeenCalledWith({ readwise: { enabled: true, location: 'later', token: 'synthetic-ui-token' } })
    expect(input.value).toBe('')
    expect(form('Readwise Reader').textContent).toContain('settings saved')
  })

  it('stages token removal until Save and explicitly clears environment fallback', async () => {
    await render()
    const remove = [...form('Readwise Reader').querySelectorAll('button')].find(button => button.textContent === 'Remove token')!
    await act(async () => remove.click())
    expect(api.updateConnections).not.toHaveBeenCalled()
    expect(form('Readwise Reader').textContent).toContain('Environment tokens will also stay disabled')
    await submit(form('Readwise Reader'))
    expect(api.updateConnections).toHaveBeenCalledWith({ readwise: { enabled: true, location: 'later', token: null } })
    expect(form('Readwise Reader').textContent).toContain('Add a token to finish setup')
  })

  it('allows the AI master switch and individual features to be saved without changing tokens', async () => {
    await render()
    const ai = form('AI features')
    const toggle = (label: string) => [...ai.querySelectorAll('label')].find(item => item.textContent === label)!.querySelector<HTMLInputElement>('input')!
    expect(toggle('Article discussions and collection questions').matches(':disabled')).toBe(true)
    await act(async () => toggle('Enable AI features').click())
    expect(toggle('Article discussions and collection questions').matches(':disabled')).toBe(false)
    await act(async () => toggle('Clearer headlines').click())
    await submit(ai)
    expect(api.updateConnections).toHaveBeenCalledWith({ ai: { ...settings.ai, enabled: true, headlinesEnabled: false } })
  })

  it('shows the API settings for Codex only when the fallback is on, and tests and saves them', async () => {
    settings.ai.enabled = true
    vi.mocked(api.testAiConnection).mockResolvedValue({ available: true, message: 'API connected.' })
    await render()
    const ai = form('AI features')
    const toggle = (label: string) => [...ai.querySelectorAll('label')].find(item => item.textContent === label)?.querySelector<HTMLInputElement>('input')
    expect(toggle('Fall back to OpenAI-compatible API when Codex fails')?.checked).toBe(false)
    expect([...ai.querySelectorAll('legend')].map(item => item.textContent)).not.toContain('OpenAI-compatible API')
    await act(async () => toggle('Fall back to OpenAI-compatible API when Codex fails')!.click())
    expect([...ai.querySelectorAll('legend')].map(item => item.textContent)).toContain('OpenAI-compatible API')
    const key = ai.querySelector<HTMLInputElement>('input[type="password"]')!
    await enter(key, 'synthetic-fallback-key')
    const test = [...ai.querySelectorAll('button')].find(button => button.textContent === 'Test connection')!
    await act(async () => test.click())
    expect(api.testAiConnection).toHaveBeenCalledWith(expect.objectContaining({ token: 'synthetic-fallback-key' }))
    await submit(ai)
    expect(api.updateConnections).toHaveBeenCalledWith({ ai: { ...settings.ai, fallbackToOpenAi: true }, openai: expect.objectContaining({ token: 'synthetic-fallback-key', baseUrl: 'https://api.example.test/v1' }) })
  })

  it('hides the fallback toggle for other providers and drops the API settings when it is off', async () => {
    settings.ai.enabled = true
    await render()
    const ai = form('AI features'), select = ai.querySelector('select')!
    await act(async () => { select.value = 'none'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    expect(ai.textContent).not.toContain('Fall back to OpenAI-compatible API')
    await act(async () => { select.value = 'openai'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    expect(ai.textContent).not.toContain('Fall back to OpenAI-compatible API')
    expect([...ai.querySelectorAll('legend')].map(item => item.textContent)).toContain('OpenAI-compatible API')
    await act(async () => { select.value = 'codex'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    await submit(ai)
    expect(api.updateConnections).toHaveBeenCalledWith({ ai: settings.ai })
  })

  it('saves the briefing unread-only setting, off by default', async () => {
    settings.ai.enabled = true
    await render()
    const ai = form('AI features')
    const unread = [...ai.querySelectorAll('label')].find(item => item.textContent === 'Limit briefings to unread articles only')!.querySelector<HTMLInputElement>('input')!
    expect(unread.checked).toBe(false)
    await act(async () => unread.click())
    await submit(ai)
    expect(api.updateConnections).toHaveBeenCalledWith({ ai: { ...settings.ai, briefingUnreadOnly: true } })
  })

  it('reports save failures without clearing unsaved input or reporting success', async () => {
    await render()
    vi.mocked(api.updateConnections).mockRejectedValue(new Error('Could not save connection settings.'))
    const input = form('Readwise Reader').querySelector<HTMLInputElement>('input[type="password"]')!
    await enter(input, 'synthetic-unsaved-token')
    await submit(form('Readwise Reader'))
    expect(input.value).toBe('synthetic-unsaved-token')
    expect(form('Readwise Reader').querySelector('[role="alert"]')?.textContent).toContain('Could not save')
    expect(form('Readwise Reader').querySelector('[role="status"]')).toBeNull()
    expect(changed).not.toHaveBeenCalled()
  })

  it('tests the selected API model and key without saving or enabling features', async () => {
    settings.ai.enabled = true
    vi.mocked(api.testAiConnection).mockResolvedValue({ available: true, message: 'API connected.' })
    await render()
    const ai = form('AI features'), select = ai.querySelector('select')!
    expect([...select.options].map(option => option.value)).toEqual(['none', 'codex', 'openai'])
    await act(async () => { select.value = 'openai'; select.dispatchEvent(new Event('change', { bubbles: true })) })
    const key = ai.querySelector<HTMLInputElement>('input[type="password"]')!
    expect(key.value).toBe('')
    expect(ai.textContent).toContain('PAPER_TRUSTED_AI_ORIGINS')
    expect(ai.textContent).toContain('provided by the server environment')
    await enter(key, 'synthetic-api-key')
    const model = [...ai.querySelectorAll('label')].find(label => label.textContent === 'Discussion model')!.querySelector('input')!
    await enter(model, 'changed-model')
    const test = [...ai.querySelectorAll('button')].find(button => button.textContent === 'Test connection')!
    await act(async () => test.click())
    expect(api.updateConnections).not.toHaveBeenCalled()
    expect(api.testAiConnection).toHaveBeenCalledWith(expect.objectContaining({ token: 'synthetic-api-key', discussionModel: 'changed-model' }))
    expect(api.testAiConnection).toHaveBeenCalledOnce()
    expect(key.value).toBe('synthetic-api-key')
    expect(ai.textContent).toContain('API connected.')
  })

  it('stages API key removal and keeps the form input when saving fails', async () => {
    settings.ai.provider = 'openai'
    await render()
    const ai = form('AI features')
    const remove = [...ai.querySelectorAll('button')].find(button => button.textContent === 'Remove key')!
    await act(async () => remove.click())
    expect(api.updateConnections).not.toHaveBeenCalled()
    await submit(ai)
    expect(api.updateConnections).toHaveBeenCalledWith({ ai: settings.ai, openai: expect.objectContaining({ token: null }) })
    const key = ai.querySelector<HTMLInputElement>('input[type="password"]')!
    await enter(key, 'synthetic-unsaved-key')
    vi.mocked(api.updateConnections).mockRejectedValue(new Error('Could not save connection settings.'))
    await submit(ai)
    expect(key.value).toBe('synthetic-unsaved-key')
    expect(api.testAiConnection).not.toHaveBeenCalled()
    expect(ai.textContent).toContain('Could not save connection settings.')
  })

  it('shows a retry after a load failure', async () => {
    vi.mocked(api.connections).mockRejectedValueOnce(new Error('offline'))
    await render()
    expect(container.querySelector('[role="alert"]')).not.toBeNull()
    expect(container.querySelector('form')).toBeNull()
    await act(async () => container.querySelector<HTMLButtonElement>('button')!.click())
    expect(form('AI features')).not.toBeNull()
  })
})
