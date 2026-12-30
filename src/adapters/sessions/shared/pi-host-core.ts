// Core pi-durable host primitives shared by PiMainSession, PiSessionPool, PiRoleSessions,
// and PiPlanSessions. Encapsulates SQLite storage/harness opening, model/thinkingLevel sync,
// submission lifecycle tracking, and live context-window metrics extraction.
import { mkdirSync } from 'node:fs'
import { dirname } from 'node:path'
import { BACKGROUND_CONTEXT, withCancel, type Context } from '@earendil-works/chord/context'
import {
  createRegistry,
  Harness,
  type CompactionPolicy,
  type CompactionSettings,
  type Conversation,
  type Extension,
  type HarnessSettings,
  type Registry,
  type Submission,
} from '@earendil-works/pi-durable'
import { openNodeSqliteStorage } from '@earendil-works/pi-durable/storage/sqlite/node'
import { NodeExecutionEnv } from '@earendil-works/pi-durable/env/node'
import type { Models } from '@earendil-works/pi-ai/models'
import type { ThinkingLevel } from '../../../config/defaults.ts'
import {
  computeCacheStats,
  estimateTokens,
  type LiveSessionContextMetrics,
} from '../../../protocol/context.ts'

export const PI_BACKGROUND_CTX = BACKGROUND_CONTEXT

export const DEFAULT_COMPACTION_WATERMARK = 0.65

/**
 * Computes a low-watermark compaction policy directly from a model's real catalog
 * `contextWindow` (never model-name heuristics). Returns `undefined` when absent/invalid.
 */
export function computeCompactionPolicyForContextWindow(
  contextWindow: number,
  watermarkRatio: number = DEFAULT_COMPACTION_WATERMARK,
): CompactionPolicy | undefined {
  if (!Number.isFinite(contextWindow) || contextWindow <= 0) return undefined
  const ratio = Math.min(0.95, Math.max(0.4, watermarkRatio))
  const reserveTokens = Math.min(16_384, Math.max(2_048, Math.floor(contextWindow * 0.15)))
  const blocking = contextWindow - reserveTokens
  const targetBackground = Math.floor(contextWindow * ratio)
  const backgroundTokens = Math.max(0, blocking - targetBackground)
  const keepRecentTokens = Math.min(20_000, Math.max(2_048, Math.floor(targetBackground * 0.25)))
  return {
    enabled: true,
    reserveTokens,
    keepRecentTokens,
    backgroundTokens,
  }
}

export function buildLowWatermarkCompactionSettings(
  models: Models,
  watermarkRatio: number = DEFAULT_COMPACTION_WATERMARK,
): CompactionSettings {
  const modelOverrides: Record<string, Partial<CompactionPolicy>> = {}
  for (const m of models.getModels()) {
    const policy = computeCompactionPolicyForContextWindow(m.contextWindow, watermarkRatio)
    if (policy) {
      modelOverrides[`${m.provider}/${m.id}`] = policy
    }
  }
  return {
    enabled: true,
    ...(Object.keys(modelOverrides).length > 0 ? { modelOverrides } : {}),
  }
}

export interface PiModelTarget {
  provider: string
  modelId: string
  thinkingLevel?: ThinkingLevel
}

export type PiSqliteStorage = Awaited<ReturnType<typeof openNodeSqliteStorage>>

export interface OpenedPiConversation {
  storage: PiSqliteStorage
  harness: Harness
  root: Conversation
  registry: Registry
  thinkingLevel?: ThinkingLevel
}

export function formatSubmissionDetail(detail: unknown): string {
  if (detail === undefined || detail === null) return ''
  const text = typeof detail === 'string' ? detail : JSON.stringify(detail)
  return text.trim().slice(0, 500)
}

export async function syncModelConfig(
  entry: { root: Conversation; thinkingLevel?: ThinkingLevel },
  target: PiModelTarget,
  opts?: { trackThinking?: boolean },
): Promise<void> {
  const agent = await entry.root.agent(PI_BACKGROUND_CTX)
  const modelMismatch =
    agent.model?.provider !== target.provider || agent.model?.modelId !== target.modelId
  const trackThinking = opts?.trackThinking ?? true
  const thinkingChanged = trackThinking && entry.thinkingLevel !== target.thinkingLevel
  const thinkingMismatch =
    target.thinkingLevel !== undefined && agent.thinkingLevel !== target.thinkingLevel
  if (modelMismatch || thinkingChanged || thinkingMismatch) {
    await entry.root.configure(
      {
        model: { provider: target.provider, modelId: target.modelId },
        ...(thinkingChanged || target.thinkingLevel !== undefined
          ? { thinkingLevel: target.thinkingLevel ?? null }
          : {}),
      },
      PI_BACKGROUND_CTX,
    )
    entry.thinkingLevel = target.thinkingLevel
  }
}

export async function openPiConversation(opts: {
  dbPath: string
  cwd: string
  models: Models
  model: PiModelTarget
  extension: Extension
  extraExtensions?: readonly Extension[]
  settings?: HarnessSettings
  compactionWatermark?: number
  onReport?: (report: unknown) => void
}): Promise<OpenedPiConversation> {
  mkdirSync(dirname(opts.dbPath), { recursive: true })
  const storage = await openNodeSqliteStorage(opts.dbPath)
  const registry = createRegistry()
  registry.install(opts.extension)
  for (const ext of opts.extraExtensions ?? []) {
    registry.install(ext)
  }
  const compaction =
    opts.settings?.compaction ??
    buildLowWatermarkCompactionSettings(
      opts.models,
      opts.compactionWatermark ?? DEFAULT_COMPACTION_WATERMARK,
    )
  const harness = await Harness.open(
    storage,
    {
      models: opts.models,
      registry,
      settings: { steeringMode: 'all', followUpMode: 'all', ...opts.settings, compaction },
      env: () => new NodeExecutionEnv({ cwd: opts.cwd }),
      onReport: opts.onReport ?? (() => {}),
    },
    PI_BACKGROUND_CTX,
  )
  const root = await harness.root(PI_BACKGROUND_CTX, {
    agent: {
      model: { provider: opts.model.provider, modelId: opts.model.modelId },
      ...(opts.model.thinkingLevel ? { thinkingLevel: opts.model.thinkingLevel } : {}),
    },
  })
  const entry: OpenedPiConversation = {
    storage,
    harness,
    root,
    registry,
    thinkingLevel: opts.model.thinkingLevel,
  }
  await syncModelConfig(entry, opts.model, { trackThinking: false })
  harness.resume()
  return entry
}

export function extractPiContextMetrics(messages: readonly unknown[]): LiveSessionContextMetrics {
  let historyTokens = 0
  let cacheRead = 0
  let cacheWrite = 0
  let inputTokens = 0
  for (const msg of messages) {
    if (!msg || typeof msg !== 'object') continue
    const rec = msg as Record<string, unknown>
    if (typeof rec.content === 'string') {
      historyTokens += estimateTokens(rec.content)
    } else if (Array.isArray(rec.content)) {
      for (const block of rec.content) {
        if (block && typeof block === 'object') {
          const b = block as Record<string, unknown>
          if (typeof b.text === 'string') historyTokens += estimateTokens(b.text)
          else if (typeof b.thinking === 'string') historyTokens += estimateTokens(b.thinking)
        }
      }
    }
    const usage = rec.usage
    if (usage && typeof usage === 'object') {
      const u = usage as Record<string, unknown>
      const r = Number(u.cacheRead ?? u.cache_read_input_tokens ?? 0)
      const w = Number(u.cacheWrite ?? u.cache_creation_input_tokens ?? 0)
      const inp = Number(u.input ?? u.inputTokens ?? u.input_tokens ?? 0)
      if (Number.isFinite(r) && r > 0) cacheRead += r
      if (Number.isFinite(w) && w > 0) cacheWrite += w
      if (Number.isFinite(inp) && inp > 0) inputTokens += inp
    }
  }
  const cacheStats = computeCacheStats(cacheRead, cacheWrite, inputTokens)
  return {
    historyTokens,
    ...(cacheStats ? { cacheStats } : {}),
  }
}

export async function inspectConversationContext(
  root: Conversation | undefined,
): Promise<LiveSessionContextMetrics | undefined> {
  if (!root) return undefined
  try {
    const view = await root.context(PI_BACKGROUND_CTX)
    return extractPiContextMetrics(view.messages)
  } catch {
    return undefined
  }
}

export interface SubmissionWatchCallbacks {
  isCancelled: () => boolean
  onStart?: () => void
  onFailed?: (reason: string, detail?: string) => void
  onIdle?: () => void
  onCallbackError?: (error: unknown) => void
}

export class SubmissionWatcher {
  private watchControl: { context: Context; cancel: (reason?: unknown) => void } | undefined
  private watchedSubs = new Set<string>()
  private activeByKey = new Map<string, number>()

  open(): void {
    this.watchControl = withCancel(PI_BACKGROUND_CTX)
  }

  clearKey(sessionKey: string): void {
    this.activeByKey.delete(sessionKey)
    const prefix = `${sessionKey}:`
    for (const subKey of this.watchedSubs) {
      if (subKey.startsWith(prefix)) this.watchedSubs.delete(subKey)
    }
  }

  watch(sessionKey: string, sub: Submission, callbacks: SubmissionWatchCallbacks): void {
    const watchCtx = this.watchControl?.context
    if (!watchCtx) return
    const subKey = `${sessionKey}:${String(sub.id)}`
    if (this.watchedSubs.has(subKey)) return
    this.watchedSubs.add(subKey)
    const prevCount = this.activeByKey.get(sessionKey) ?? 0
    this.activeByKey.set(sessionKey, prevCount + 1)
    try {
      callbacks.onStart?.()
    } catch (err) {
      callbacks.onCallbackError?.(err)
    }
    const decrementActive = () => {
      const next = (this.activeByKey.get(sessionKey) ?? 1) - 1
      if (next <= 0) {
        this.activeByKey.delete(sessionKey)
        return 0
      }
      this.activeByKey.set(sessionKey, next)
      return next
    }
    sub.wait(watchCtx).then(
      (rec) => {
        const remaining = decrementActive()
        if (!this.watchControl || callbacks.isCancelled()) return
        if (rec.status === 'unanswered') {
          const detail = formatSubmissionDetail(rec.detail)
          try {
            callbacks.onFailed?.(rec.reason, detail || undefined)
          } catch (err) {
            callbacks.onCallbackError?.(err)
          }
          return
        }
        if (remaining === 0) {
          try {
            callbacks.onIdle?.()
          } catch (err) {
            callbacks.onCallbackError?.(err)
          }
        }
      },
      () => {
        decrementActive()
      },
    )
  }

  close(): void {
    this.watchControl?.cancel()
    this.watchControl = undefined
    this.watchedSubs.clear()
    this.activeByKey.clear()
  }
}
