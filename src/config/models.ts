// Pure model catalog types and context-window / effort-level lookup shared by config, hub, and adapters.
import { THINKING_LEVELS, type ThinkingLevel } from '../protocol/assignment.ts'

export const DEFAULT_MODEL_CONTEXT_WINDOW = 128_000

export interface ModelCatalogModel {
  id: string
  name: string
  contextWindow?: number
  effortLevels?: ThinkingLevel[]
}

export interface ModelCatalogProvider {
  id: string
  name: string
  local: boolean
  models: ModelCatalogModel[]
}

export interface ModelCatalog {
  providers: ModelCatalogProvider[]
  defaultModel: { provider: string; modelId: string }
}

export function normalizeModelEffortLevels(raw: unknown): ThinkingLevel[] | undefined {
  if (!Array.isArray(raw)) return undefined
  const out: ThinkingLevel[] = []
  for (const item of raw) {
    if (typeof item !== 'string') continue
    const v = item.trim().toLowerCase()
    if ((THINKING_LEVELS as readonly string[]).includes(v) && !out.includes(v as ThinkingLevel)) {
      out.push(v as ThinkingLevel)
    }
  }
  return out.length > 0 ? out : undefined
}

export function modelContextWindow(
  catalog: ModelCatalog | undefined,
  provider?: string,
  modelId?: string,
): number {
  const value =
    provider && modelId
      ? catalog?.providers.find((p) => p.id === provider)?.models.find((m) => m.id === modelId)
          ?.contextWindow
      : undefined
  return typeof value === 'number' && Number.isFinite(value) && value > 0
    ? Math.round(value)
    : DEFAULT_MODEL_CONTEXT_WINDOW
}

export function modelAllowedEfforts(
  catalog: ModelCatalog | undefined,
  provider?: string,
  modelId?: string,
): readonly ThinkingLevel[] {
  if (!catalog || !modelId) return THINKING_LEVELS
  const exact = provider
    ? catalog.providers.find((p) => p.id === provider)?.models.find((m) => m.id === modelId)
        ?.effortLevels
    : undefined
  const declared =
    exact ?? catalog.providers.flatMap((p) => p.models).find((m) => m.id === modelId)?.effortLevels
  return declared && declared.length > 0 ? declared : THINKING_LEVELS
}
