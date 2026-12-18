import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { loadConfig, type Config } from '../src/server/config'
import { ConnectionSettings } from '../src/server/connections'
import { AiLimitError } from '../src/server/ai-activity'
import { AiError } from '../src/server/ai-errors'
import { createAiChatModel, providerAvailability, providerConfigured, resetAiFallbackState, runAiBatch } from '../src/server/ai-provider'
import { runCodex } from '../src/server/codex'
import { openaiBatch, openaiChat } from '../src/server/openai'
import { createChatModel } from '../src/server/chat-model'
import { PaperDatabase } from '../src/server/db'

vi.mock('../src/server/codex', () => ({ runCodex: vi.fn() }))
vi.mock('../src/server/openai', async importOriginal => ({ ...await importOriginal<typeof import('../src/server/openai')>(), openaiBatch: vi.fn(), openaiChat: vi.fn() }))
vi.mock('../src/server/chat-model', async importOriginal => {
  const actual = await importOriginal<typeof import('../src/server/chat-model')>()
  const model = vi.fn()
  return { ...actual, createChatModel: vi.fn(() => model), __model: model }
})

const schema = { type: 'object' }
let directory: string
let config: Config
beforeEach(() => {
  directory = fs.mkdtempSync(path.join(os.tmpdir(), 'paper-fallback-test-'))
  for (const [key, value] of Object.entries({
    STATE_DIR: directory, FRESHRSS_BASE_URL: 'https://rss.example.test', FRESHRSS_USERNAME: 'fixture', FRESHRSS_API_PASSWORD: 'synthetic-password',
    PAPER_INTERNAL_SECRET: 'synthetic-internal', PAPER_SIGNING_SECRET: 'synthetic-signing', PAPER_AI_PROVIDER: 'codex',
    PAPER_AI_FALLBACK_OPENAI: 'true', PAPER_OPENAI_API_KEY: 'synthetic-key', PAPER_AI_WORKER_SOCKET: '/synthetic.sock', PAPER_AI_WORKER_SECRET: 'synthetic',
  })) vi.stubEnv(key, value)
  config = loadConfig()
  vi.mocked(runCodex).mockReset().mockResolvedValue({ from: 'codex' })
  vi.mocked(openaiBatch).mockReset().mockResolvedValue({ from: 'openai' })
  vi.mocked(openaiChat).mockReset().mockResolvedValue('from openai')
  resetAiFallbackState()
})
afterEach(() => { vi.useRealTimers(); vi.unstubAllEnvs(); fs.rmSync(directory, { recursive: true, force: true }) })

const run = (signal?: AbortSignal, activity?: PaperDatabase['aiActivity']) => runAiBatch(config, 'shortlist', 'codex-model', 'Do it.', {}, schema, undefined, signal, activity)

describe('Codex model defaults', () => {
  it('uses the current Codex models', () => {
    for (const key of ['PAPER_COLLECTION_MODEL', 'CODEX_SHORTLIST_MODEL', 'PAPER_HEADLINE_WRITER_MODEL', 'PAPER_HEADLINE_REVIEWER_MODEL', 'PAPER_DISCUSSION_MODEL', 'CODEX_EDITOR_MODEL']) vi.stubEnv(key, '')
    const defaults = loadConfig()
    expect(defaults.collections.model).toBe('gpt-6-luna')
    expect(defaults.codex).toMatchObject({ shortlistModel: 'gpt-6-luna', editorModel: 'gpt-6.2-sol', discussionModel: 'gpt-6.2-sol' })
    expect(defaults.headlines).toMatchObject({ writerModel: 'gpt-6.1-terra', reviewerModel: 'gpt-6.2-sol' })
  })
  it('lets the shortlist model set the collection model', () => {
    vi.stubEnv('PAPER_COLLECTION_MODEL', '')
    vi.stubEnv('CODEX_SHORTLIST_MODEL', 'custom-shortlist')
    expect(loadConfig().collections.model).toBe('custom-shortlist')
  })
  it('starts the chat models on gpt-6.2-sol', () => {
    expect(fs.readFileSync(path.resolve('src/server/chat-model.ts'), 'utf8')).toMatch(/createChatModel\(bin: string, model = 'gpt-6\.2-sol'\)[\s\S]*createLocalChatModel\(bin: string, model = 'gpt-6\.2-sol'\)/)
  })
})

describe('Codex fallback setting', () => {
  it('is off unless the environment or Settings turns it on', () => {
    vi.stubEnv('PAPER_AI_FALLBACK_OPENAI', '')
    expect(loadConfig().ai.fallbackToOpenAi).toBe(false)
    expect(config.ai.fallbackToOpenAi).toBe(true)
  })
  it('saves through Settings, applies to the running config and resets the cooldown', async () => {
    vi.stubEnv('PAPER_AI_FALLBACK_OPENAI', '')
    config = loadConfig()
    const settings = new ConnectionSettings(config)
    expect(settings.view().ai).toMatchObject({ fallbackToOpenAi: false, briefingUnreadOnly: false })
    settings.update({ ai: { provider: 'codex', fallbackToOpenAi: true, briefingUnreadOnly: true } })
    expect(config.ai.fallbackToOpenAi).toBe(true)
    expect(config.briefing.unreadOnly).toBe(true)
    expect(new ConnectionSettings(loadConfig()).view().ai).toMatchObject({ fallbackToOpenAi: true, briefingUnreadOnly: true })
    vi.mocked(runCodex).mockRejectedValueOnce(new AiError('unknown'))
    await run()
    expect(vi.mocked(runCodex)).toHaveBeenCalledTimes(1)
    settings.update({ ai: { enabled: true } })
    await run()
    expect(vi.mocked(runCodex)).toHaveBeenCalledTimes(2)
    expect(() => settings.update({ ai: { fallbackToOpenAi: 'yes' } })).toThrow('Switches must be true or false.')
  })
  it('never returns the API key in the view', () => {
    expect(JSON.stringify(new ConnectionSettings(config).view())).not.toContain('synthetic-key')
  })
})

describe('Codex to OpenAI-compatible fallback', () => {
  it.each(['unknown', 'busy', 'auth', 'timeout', 'spawn', 'model_access', 'schema'] as const)('retries a %s failure on the API', async category => {
    vi.mocked(runCodex).mockRejectedValueOnce(new AiError(category))
    await expect(run()).resolves.toEqual({ from: 'openai' })
    expect(openaiBatch).toHaveBeenCalledTimes(1)
    expect(vi.mocked(openaiBatch).mock.calls[0][1]).toBe(config.openai.shortlistModel)
  })

  it('treats an unreachable worker as a Codex failure', async () => {
    vi.mocked(runCodex).mockRejectedValueOnce(new Error('AI is unavailable. Select and configure an AI provider. See Settings > Reading & connections.'))
    await expect(run()).resolves.toEqual({ from: 'openai' })
  })

  it.each([new AiError('cancelled'), new AiError('output_limit'), new AiLimitError()])('does not fall back on %s', async error => {
    vi.mocked(runCodex).mockRejectedValueOnce(error)
    await expect(run()).rejects.toBe(error)
    expect(openaiBatch).not.toHaveBeenCalled()
    await run()
    expect(runCodex).toHaveBeenCalledTimes(2)
  })

  it('does not fall back after the caller aborts', async () => {
    const controller = new AbortController()
    vi.mocked(runCodex).mockImplementationOnce(async () => { controller.abort(); throw new AiError('unknown') })
    await expect(run(controller.signal)).rejects.toBeInstanceOf(AiError)
    expect(openaiBatch).not.toHaveBeenCalled()
  })

  it('skips Codex for 15 minutes after a failure, then tries it again', async () => {
    vi.useFakeTimers()
    vi.mocked(runCodex).mockRejectedValueOnce(new AiError('timeout'))
    await run()
    await run()
    await run()
    expect(runCodex).toHaveBeenCalledTimes(1)
    expect(openaiBatch).toHaveBeenCalledTimes(3)
    vi.advanceTimersByTime(15 * 60_000 - 1)
    await run()
    expect(runCodex).toHaveBeenCalledTimes(1)
    vi.advanceTimersByTime(2)
    await expect(run()).resolves.toEqual({ from: 'codex' })
    expect(runCodex).toHaveBeenCalledTimes(2)
  })

  it('clears the cooldown with resetAiFallbackState', async () => {
    vi.mocked(runCodex).mockRejectedValueOnce(new AiError('timeout'))
    await run()
    resetAiFallbackState()
    await expect(run()).resolves.toEqual({ from: 'codex' })
  })

  it('does not fall back when the setting is off, the API has no base URL or the provider is the API', async () => {
    config.ai.fallbackToOpenAi = false
    vi.mocked(runCodex).mockRejectedValueOnce(new AiError('unknown'))
    await expect(run()).rejects.toBeInstanceOf(AiError)
    config.ai.fallbackToOpenAi = true
    config.openai.baseUrl = ''
    vi.mocked(runCodex).mockRejectedValueOnce(new AiError('unknown'))
    await expect(run()).rejects.toBeInstanceOf(AiError)
    expect(openaiBatch).not.toHaveBeenCalled()
    config.openai.baseUrl = 'https://api.example.test/v1'
    config.ai.provider = 'openai'
    await run()
    expect(runCodex).toHaveBeenCalledTimes(2)
    expect(openaiBatch).toHaveBeenCalledTimes(1)
  })

  it('stops when the feature is turned off while Codex runs', async () => {
    vi.mocked(runCodex).mockImplementationOnce(async () => { config.ai.briefingsEnabled = false; throw new AiError('unknown') })
    await expect(run()).rejects.toBeInstanceOf(AiError)
    expect(openaiBatch).not.toHaveBeenCalled()
  })

  it('records the failed Codex attempt and the API attempt separately', async () => {
    const db = new PaperDatabase(':memory:')
    try {
      vi.mocked(runCodex).mockImplementationOnce((_c, _m, _i, _in, _s, _e, _sig, _r, _a) => Promise.reject(new AiError('timeout')))
      const attempts = vi.spyOn(db.aiActivity, 'attempt')
      await run(undefined, db.aiActivity)
      expect(attempts.mock.calls.map(call => call.slice(0, 3))).toEqual([['briefing', 'codex', 'codex-model'], ['briefing', 'openai', config.openai.shortlistModel]])
      await run(undefined, db.aiActivity)
      expect(attempts.mock.calls.map(call => call[1])).toEqual(['codex', 'openai', 'openai'])
    } finally { db.close() }
  })

  it('reports the API as configured even without a worker', async () => {
    vi.stubEnv('PAPER_AI_WORKER_SOCKET', '')
    vi.stubEnv('PAPER_AI_WORKER_SECRET', '')
    expect(providerConfigured(config)).toBe(true)
    expect(await providerAvailability(config)).toMatchObject({ available: true, message: expect.stringContaining('fall back') })
    config.ai.fallbackToOpenAi = false
    expect(providerConfigured(config)).toBe(false)
  })
})

describe('discussion fallback', () => {
  const codexChat = async () => (await import('../src/server/chat-model') as unknown as { __model: ReturnType<typeof vi.fn> }).__model
  beforeEach(async () => { (await codexChat()).mockReset().mockResolvedValue('from codex'); vi.mocked(createChatModel).mockClear() })

  it('falls back before any text streams and then keeps using the API during the cooldown', async () => {
    const codex = await codexChat()
    codex.mockRejectedValueOnce(new AiError('timeout'))
    const model = createAiChatModel(config)
    await expect(model({}, new AbortController().signal, () => {})).resolves.toBe('from openai')
    await expect(model({}, new AbortController().signal, () => {})).resolves.toBe('from openai')
    expect(codex).toHaveBeenCalledTimes(1)
    expect(openaiChat).toHaveBeenCalledTimes(2)
    expect(vi.mocked(openaiChat).mock.calls[0][1]).toBe(config.openai.discussionModel)
  })

  it('does not switch providers after text reached the reader', async () => {
    const codex = await codexChat()
    const onText = vi.fn()
    codex.mockImplementationOnce(async (_input, _signal, emit: (text: string) => void) => { emit('partial'); throw new AiError('unknown') })
    await expect(createAiChatModel(config)({}, new AbortController().signal, onText)).rejects.toBeInstanceOf(AiError)
    expect(onText).toHaveBeenCalledWith('partial')
    expect(openaiChat).not.toHaveBeenCalled()
  })

  it('does not fall back on cancellation', async () => {
    const codex = await codexChat()
    codex.mockRejectedValueOnce(new AiError('cancelled'))
    await expect(createAiChatModel(config)({}, new AbortController().signal, () => {})).rejects.toBeInstanceOf(AiError)
    expect(openaiChat).not.toHaveBeenCalled()
  })
})
