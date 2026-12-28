// Pure model catalog types and context-window lookup shared by config, hub, and adapters.

export const DEFAULT_MODEL_CONTEXT_WINDOW = 128_000

export interface ModelCatalogProvider {
  id: string
  name: string
  local: boolean
  models: { id: string; name: string; contextWindow?: number }[]
}

export interface ModelCatalog {
  providers: ModelCatalogProvider[]
  defaultModel: { provider: string; modelId: string }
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
