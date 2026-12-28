// Read-only Session Context inspection & Prompt Cache zone helpers (E5).
// Strictly separates cache-friendly Stable prefixes from dynamic Adaptive tails,
// and never injects untrusted external message bodies into prompt sections (Rule #1).
import {
  computeCacheStats,
  estimateTokens,
  type ContextCacheStats,
  type ContextSectionInput,
  type ContextSectionView,
  type ContextZoneView,
  type LiveSessionContextMetrics,
  type SessionContextSnapshot,
} from '../../protocol/context.ts'

export {
  computeCacheStats,
  estimateTokens,
  type ContextCacheStats,
  type ContextSectionInput,
  type ContextSectionView,
  type ContextZoneView,
  type LiveSessionContextMetrics,
  type SessionContextSnapshot,
}

export function buildZone(raw: readonly ContextSectionInput[]): ContextZoneView {
  const sections: ContextSectionView[] = raw
    .map((s) => {
      const text = s.text.trim()
      return {
        id: s.id,
        label: s.label,
        text,
        tokens: estimateTokens(text),
      }
    })
    .filter((s) => s.text.length > 0)
  const totalTokens = sections.reduce((sum, s) => sum + s.tokens, 0)
  return { totalTokens, sections }
}

export function buildContextSnapshot(opts: {
  target: string
  role?: string
  model?: { provider: string; modelId: string; thinkingLevel?: string }
  stable: readonly ContextSectionInput[]
  adaptive: readonly ContextSectionInput[]
  historyTokens?: number
  cacheStats?: ContextCacheStats
  contextWindow: number
}): SessionContextSnapshot {
  const stable = buildZone(opts.stable)
  const adaptive = buildZone(opts.adaptive)
  const contextWindow = opts.contextWindow
  const historyTokens = Math.max(0, Math.round(opts.historyTokens ?? 0))
  const estimatedTokens = stable.totalTokens + adaptive.totalTokens + historyTokens
  const utilizationRatio =
    contextWindow > 0 ? Number(Math.min(1, estimatedTokens / contextWindow).toFixed(4)) : 0
  return {
    target: opts.target,
    ...(opts.role ? { role: opts.role } : {}),
    ...(opts.model ? { model: opts.model } : {}),
    contextWindow,
    estimatedTokens,
    utilizationRatio,
    stable,
    adaptive,
    ...(opts.cacheStats ? { cacheStats: opts.cacheStats } : {}),
  }
}
