// Protocol-level Session Context inspection types and pure token/cache helpers.
// Shared by `src/hub/session/context-inspect.ts` and `src/adapters/sessions/pi-host.ts`.

export interface ContextSectionInput {
  id: string
  label: string
  text: string
}

export interface ContextSectionView extends ContextSectionInput {
  tokens: number
}

export interface ContextZoneView {
  totalTokens: number
  sections: ContextSectionView[]
}

export interface ContextCacheStats {
  cacheReadTokens: number
  cacheWriteTokens: number
  hitRate: number
}

export interface SessionContextSnapshot {
  target: string
  role?: string
  model?: { provider: string; modelId: string; thinkingLevel?: string }
  contextWindow: number
  estimatedTokens: number
  utilizationRatio: number
  stable: ContextZoneView
  adaptive: ContextZoneView
  cacheStats?: ContextCacheStats
}

export interface LiveSessionContextMetrics {
  historyTokens?: number
  cacheStats?: ContextCacheStats
}

const CJK_RE = /[\u3400-\u9fff\uf900-\ufaff\u3040-\u30ff\uac00-\ud7af]/g

export function estimateTokens(text: string): number {
  const trimmed = text.trim()
  if (!trimmed) return 0
  const cjkMatches = trimmed.match(CJK_RE)
  const cjkCount = cjkMatches ? cjkMatches.length : 0
  const otherCount = Math.max(0, trimmed.length - cjkCount)
  return Math.max(1, Math.ceil(cjkCount / 1.5 + otherCount / 4))
}

export function computeCacheStats(
  cacheReadTokens: number,
  cacheWriteTokens: number,
  inputTokens = 0,
): ContextCacheStats | undefined {
  const read = Math.max(0, Math.round(cacheReadTokens))
  const write = Math.max(0, Math.round(cacheWriteTokens))
  const denom = Math.max(read + write, read + Math.max(0, Math.round(inputTokens)))
  if (read === 0 && write === 0) return undefined
  const hitRate = denom > 0 ? Math.min(1, Math.max(0, read / denom)) : 0
  return {
    cacheReadTokens: read,
    cacheWriteTokens: write,
    hitRate: Number(hitRate.toFixed(4)),
  }
}
