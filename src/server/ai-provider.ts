import { interruptedAiWork, type AiActivityStore } from './ai-activity.js'
import { untracked, type AiAttempt } from './ai-usage.js'
import type { ActivityFeature } from '../shared/ai-activity.js'
import type { Config } from './config.js'
import { AI_UNAVAILABLE, aiAvailability, aiExecutionConfigured } from './ai-client.js'
import { CHAT_INSTRUCTIONS, createChatModel, type ChatModel } from './chat-model.js'
import { runCodex } from './codex.js'
import { openaiBatch, openaiChat } from './openai.js'
import { AiError } from './ai-errors.js'

export type AiFeature = 'discussion' | 'headlines' | 'grouping' | 'shortlist' | 'editor'

export function aiEnabled(config: Config) {
  return config.ai.enabled && config.ai.provider !== 'none'
}

const FALLBACK_COOLDOWN_MS = 15 * 60_000
let codexCooldownUntil = 0

// The cooldown is per process. Saving connection settings clears it.
export function resetAiFallbackState() { codexCooldownUntil = 0 }

function fallbackAvailable(config: Config) {
  return config.ai.provider === 'codex' && config.ai.fallbackToOpenAi && Boolean(config.openai.baseUrl)
}

function featureEnabled(config: Config, feature: AiFeature) {
  return feature === 'discussion' ? config.ai.discussionEnabled : feature === 'headlines' ? config.headlines.enabled
    : feature === 'grouping' ? config.collections.enabled : config.ai.briefingsEnabled
}

// Cancellation, daily limits and oversized replies say nothing about Codex's health.
function codexOutage(error: unknown, signal: AbortSignal | undefined, config: Config, feature: AiFeature) {
  if (signal?.aborted || interruptedAiWork(error)) return false
  if (error instanceof AiError && error.category === 'output_limit') return false
  return fallbackAvailable(config) && aiEnabled(config) && featureEnabled(config, feature)
}

function enterCooldown() { codexCooldownUntil = Date.now() + FALLBACK_COOLDOWN_MS }

export function providerConfigured(config: Config) {
  return aiEnabled(config) && (config.ai.provider === 'openai' ? Boolean(config.openai.baseUrl) : aiExecutionConfigured() || fallbackAvailable(config))
}

export async function providerAvailability(config: Config) {
  if (!aiEnabled(config)) return { available: false, message: 'AI is off. Select a provider and enable AI features in Settings.' }
  if (config.ai.provider === 'openai') return { available: true, message: 'OpenAI-compatible API selected. Use Test connection to verify the saved settings.' }
  const codex = await aiAvailability(config.codex.enabled)
  if (!codex.available && fallbackAvailable(config)) return { available: true, message: 'Codex is unavailable. Requests fall back to the OpenAI-compatible API. Use Test connection to verify its saved settings.' }
  return codex
}

export function runAiBatch(config: Config, feature: AiFeature, codexModel: string, instruction: string, input: unknown, schema: Record<string, unknown>, reasoningEffort?: 'low' | 'medium', signal?: AbortSignal, activity?: AiActivityStore, activityFeature: ActivityFeature = feature === 'shortlist' || feature === 'editor' ? 'briefing' : feature) {
  if (!aiEnabled(config)) throw new Error(AI_UNAVAILABLE)
  const primary = config.ai.provider === 'openai' ? 'openai' : 'codex'
  const run = (provider: 'codex' | 'openai') => {
    const model = provider === 'openai' ? config.openai[`${feature}Model`] : codexModel
    const track = activity?.attempt(activityFeature, provider, model, signal) ?? untracked
    const attempt: AiAttempt = (action, deferAdmission) => {
      const check = () => {
        if (!featureEnabled(config, feature) || !aiEnabled(config) || (config.ai.provider !== provider && !(provider === 'openai' && fallbackAvailable(config)))) throw new Error(AI_UNAVAILABLE)
      }
      check()
      return track((report, admit) => action(report, (signal, confirmSlot) => { check(); return admit(signal, confirmSlot) }), deferAdmission)
    }
    if (provider === 'openai') return openaiBatch({ ...config.openai }, model, instruction, input, schema, signal, attempt)
    const background = Boolean(activity && activity.trigger !== 'manual')
    return attempt((report, admit) => runCodex(config.codex, model, instruction, input, schema, reasoningEffort, signal, report, background ? admit : undefined), background)
  }
  if (!fallbackAvailable(config)) return run(primary)
  if (Date.now() < codexCooldownUntil) return run('openai')
  return run('codex').catch(error => {
    if (!codexOutage(error, signal, config, feature)) throw error
    enterCooldown()
    return run('openai')
  })
}

export function createAiChatModel(config: Config, activity?: AiActivityStore): ChatModel {
  return (input, signal, onText) => {
    if (!aiEnabled(config) || !config.ai.discussionEnabled) throw new Error(AI_UNAVAILABLE)
    const run = (provider: 'codex' | 'openai', emit?: (text: string) => void) => {
      const model = provider === 'openai' ? config.openai.discussionModel : config.codex.discussionModel
      const attempt = activity?.attempt('discussion', provider, model, signal) ?? untracked
      if (provider === 'openai') return openaiChat({ ...config.openai }, model, CHAT_INSTRUCTIONS, input, signal, emit ?? onText, attempt)
      return attempt(usage => createChatModel(config.codex.bin, model)(input, signal, emit ?? onText, usage))
    }
    if (config.ai.provider === 'openai') return run('openai')
    if (!fallbackAvailable(config)) return run('codex')
    if (Date.now() < codexCooldownUntil) return run('openai')
    // Switch providers only before any text reaches the reader.
    let streamed = false
    return run('codex', text => { streamed = true; onText(text) }).catch(error => {
      if (streamed || !codexOutage(error, signal, config, 'discussion')) throw error
      enterCooldown()
      return run('openai')
    })
  }
}
