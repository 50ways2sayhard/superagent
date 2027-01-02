// Build a pi-ai Models catalog from the user's own pi configuration
// (~/.pi/agent/models.json + auth.json + settings.json): custom providers (api +
// baseUrl + static models, like a local OpenAI-compatible proxy) get every declared model;
// builtin providers behind a gateway (e.g. openai/anthropic/deepseek on a custom gateway)
// get a small static list since their catalogs are not in models.json.
import { execSync } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import {
  createModels,
  createProvider,
  type MutableModels,
  type Provider,
} from '@earendil-works/pi-ai/models'
import * as anthropicMessages from '@earendil-works/pi-ai/api/anthropic-messages'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import * as openaiResponses from '@earendil-works/pi-ai/api/openai-responses'

type ApiId = 'openai-completions' | 'openai-responses' | 'anthropic-messages'
const APIS: Record<ApiId, unknown> = {
  'openai-completions': openaiCompletions,
  'openai-responses': openaiResponses,
  'anthropic-messages': anthropicMessages,
}

// Gateways without a declared catalog: provider id → api + a few known model ids.
const BUILTIN_FALLBACK: Record<string, { api: ApiId; models: string[] }> = {
  anthropic: { api: 'anthropic-messages', models: ['claude-fable-5'] },
  deepseek: { api: 'openai-completions', models: ['deepseek-v4-flash', 'deepseek-v4-pro'] },
  openai: { api: 'openai-responses', models: ['gpt-5.6-sol', 'gpt-5.6-luna'] },
}

export interface BuiltinEnvProviderSpec {
  id: 'anthropic' | 'openai'
  name: string
  envVar: 'ANTHROPIC_API_KEY' | 'OPENAI_API_KEY'
  api: ApiId
  baseUrl: string
  models: string[]
}

export const BUILTIN_ENV_PROVIDERS: readonly BuiltinEnvProviderSpec[] = [
  {
    id: 'anthropic',
    name: 'Anthropic',
    envVar: 'ANTHROPIC_API_KEY',
    api: 'anthropic-messages',
    baseUrl: 'https://api.anthropic.com',
    models: [
      'claude-sonnet-4-5',
      'claude-sonnet-5-5',
      'claude-opus-5-5',
      'claude-fable-5',
      'claude-haiku-4-5',
    ],
  },
  {
    id: 'openai',
    name: 'OpenAI',
    envVar: 'OPENAI_API_KEY',
    api: 'openai-responses',
    baseUrl: 'https://api.openai.com/v1',
    models: ['gpt-5.6-sol', 'gpt-5.6-luna', 'gpt-5.5'],
  },
]

export function discoverEnvProviders(env: Record<string, string | undefined> = process.env): {
  id: BuiltinEnvProviderSpec['id']
  envVar: BuiltinEnvProviderSpec['envVar']
  defaultModel: string
}[] {
  const out: {
    id: BuiltinEnvProviderSpec['id']
    envVar: BuiltinEnvProviderSpec['envVar']
    defaultModel: string
  }[] = []
  for (const spec of BUILTIN_ENV_PROVIDERS) {
    if (env[spec.envVar]?.trim()) {
      out.push({ id: spec.id, envVar: spec.envVar, defaultModel: spec.models[0] })
    }
  }
  return out
}

// pi's resolveConfigValue: "!cmd" runs it, "$VAR"/"${VAR}" reads env, "$$"/"$!" escape.
export function resolveConfigValue(
  value: string,
  env: Record<string, string | undefined> = process.env,
): string | undefined {
  if (value.startsWith('!')) {
    try {
      return execSync(value.slice(1), { encoding: 'utf8' }).trim()
    } catch {
      return undefined
    }
  }
  const resolved = value.replace(
    /\$!|\$\$|\$\{([^}]+)\}|\$([A-Za-z_][A-Za-z0-9_]*)/g,
    (m, braced, plain) => {
      if (m === '$!') return '!'
      if (m === '$$') return '$'
      return env[braced ?? plain] ?? ''
    },
  )
  return resolved || undefined
}

import {
  DEFAULT_MODEL_CONTEXT_WINDOW,
  modelAllowedEfforts,
  modelContextWindow,
  normalizeModelEffortLevels,
  type ModelCatalog,
  type ModelCatalogProvider,
} from '../../../config/models.ts'

export {
  DEFAULT_MODEL_CONTEXT_WINDOW,
  modelAllowedEfforts,
  modelContextWindow,
  type ModelCatalog,
  type ModelCatalogProvider,
}

export interface LoadedModels {
  models: MutableModels
  catalog: ModelCatalog
  defaultModel: { provider: string; modelId: string }
  describe(): string
}

export function loadPiModels(
  agentDir = join(homedir(), '.pi', 'agent'),
  env: Record<string, string | undefined> = process.env,
): LoadedModels {
  const modelsJson = existsSync(join(agentDir, 'models.json'))
    ? JSON.parse(readFileSync(join(agentDir, 'models.json'), 'utf8'))
    : { providers: {} }
  const authJson = existsSync(join(agentDir, 'auth.json'))
    ? JSON.parse(readFileSync(join(agentDir, 'auth.json'), 'utf8'))
    : {}
  const settings = existsSync(join(agentDir, 'settings.json'))
    ? JSON.parse(readFileSync(join(agentDir, 'settings.json'), 'utf8'))
    : {}

  const models = createModels()
  const loaded: string[] = []
  const providers: ModelCatalogProvider[] = []
  const registeredIds = new Set<string>()

  for (const [id, cfg] of Object.entries<any>(modelsJson.providers ?? {})) {
    const fallback = BUILTIN_FALLBACK[id]
    const providerApi: ApiId | undefined = cfg.api ?? fallback?.api
    const providerBaseUrl: string | undefined = cfg.baseUrl

    const declared: any[] = cfg.models ?? []
    const ids = declared.length ? declared.map((m: any) => m.id) : (fallback?.models ?? [])
    if (!ids.length) continue
    const byId = new Map(declared.map((m: any) => [m.id, m]))
    const resolvedModels: Array<{
      id: string
      raw: any
      api: ApiId
      baseUrl: string
    }> = []
    for (const modelId of ids) {
      const d = byId.get(modelId) ?? {}
      const rawApi = d.api ?? providerApi
      const modelBaseUrl: string | undefined = d.baseUrl ?? providerBaseUrl
      if (typeof rawApi !== 'string' || !(rawApi in APIS) || !modelBaseUrl) continue
      resolvedModels.push({
        id: String(modelId),
        raw: d,
        api: rawApi as ApiId,
        baseUrl: modelBaseUrl,
      })
    }
    if (!resolvedModels.length) continue

    const apiMap: Partial<Record<ApiId, unknown>> = {}
    for (const rm of resolvedModels) {
      if (!apiMap[rm.api]) apiMap[rm.api] = APIS[rm.api]
    }
    const apiKey =
      (cfg.apiKey ? resolveConfigValue(cfg.apiKey, env) : undefined) ?? authJson[id]?.key
    const providerName = String(cfg.name ?? id)
    const effectiveBaseUrl = providerBaseUrl ?? resolvedModels[0].baseUrl
    const local = /^https?:\/\/(localhost|127\.0\.0\.1|\[::1\])(?::|\/|$)/i.test(effectiveBaseUrl)

    models.setProvider(
      createProvider({
        id,
        name: providerName,
        ...(providerBaseUrl ? { baseUrl: providerBaseUrl } : {}),
        ...(cfg.headers ? { headers: resolveHeaders(cfg.headers, env) } : {}),
        auth: {
          apiKey: {
            name: `${id} key`,
            resolve: async () => (apiKey ? { auth: { apiKey } } : undefined),
          },
        },
        models: resolvedModels.map(
          ({ id: modelId, raw: d, api: modelApi, baseUrl: modelBaseUrl }) => ({
            id: modelId,
            name: d.name ?? modelId,
            api: modelApi,
            provider: id,
            baseUrl: modelBaseUrl,
            input: (d.input ?? ['text']).map(String),
            reasoning: Boolean(d.reasoning),
            cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, ...(d.cost ?? {}) },
            contextWindow: d.contextWindow ?? DEFAULT_MODEL_CONTEXT_WINDOW,
            maxTokens: d.maxTokens ?? 8192,
            ...(d.thinkingLevelMap && typeof d.thinkingLevelMap === 'object'
              ? { thinkingLevelMap: d.thinkingLevelMap }
              : {}),
            ...(d.headers ? { headers: resolveHeaders(d.headers, env) } : {}),
            ...(d.compat || cfg.compat
              ? { compat: { ...(cfg.compat ?? {}), ...(d.compat ?? {}) } }
              : {}),
          }),
        ) as never,
        api: apiMap as never,
      }) as Provider,
    )
    providers.push({
      id,
      name: providerName,
      local,
      models: resolvedModels.map(({ id: modelId, raw: d }) => {
        const effortLevels =
          normalizeModelEffortLevels(d.effortLevels ?? d.thinkingLevels) ??
          (d.thinkingLevelMap && typeof d.thinkingLevelMap === 'object'
            ? normalizeModelEffortLevels(Object.keys(d.thinkingLevelMap))
            : undefined)
        return {
          id: modelId,
          name: String(d.name ?? modelId),
          contextWindow: d.contextWindow ?? DEFAULT_MODEL_CONTEXT_WINDOW,
          ...(effortLevels ? { effortLevels } : {}),
        }
      }),
    })
    registeredIds.add(id)
    loaded.push(`${id}(${resolvedModels.length})`)
  }

  for (const spec of BUILTIN_ENV_PROVIDERS) {
    if (registeredIds.has(spec.id)) continue
    const savedKey =
      typeof authJson[spec.id]?.key === 'string' ? authJson[spec.id].key.trim() : undefined
    const apiKey = env[spec.envVar]?.trim() || savedKey
    if (!apiKey) continue
    models.setProvider(
      createProvider({
        id: spec.id,
        name: spec.name,
        baseUrl: spec.baseUrl,
        auth: {
          apiKey: {
            name: `${spec.id} key`,
            resolve: async () => {
              const current = env[spec.envVar]?.trim() || savedKey
              return current ? { auth: { apiKey: current } } : undefined
            },
          },
        },
        models: spec.models.map((modelId) => ({
          id: modelId,
          name: modelId,
          api: spec.api,
          provider: spec.id,
          baseUrl: spec.baseUrl,
          input: ['text'],
          reasoning: false,
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          contextWindow: DEFAULT_MODEL_CONTEXT_WINDOW,
          maxTokens: 8192,
        })) as never,
        api: { [spec.api]: APIS[spec.api] } as never,
      }) as Provider,
    )
    providers.push({
      id: spec.id,
      name: spec.name,
      local: false,
      models: spec.models.map((modelId) => ({
        id: modelId,
        name: modelId,
        contextWindow: DEFAULT_MODEL_CONTEXT_WINDOW,
      })),
    })
    registeredIds.add(spec.id)
    loaded.push(`${spec.id}(${spec.models.length})`)
  }

  const firstProvider = providers[0]
  const defaultProvider = settings.defaultProvider ?? firstProvider?.id ?? 'anthropic'
  const matchedProvider = providers.find((p) => p.id === defaultProvider) ?? firstProvider
  const defaultModel = {
    provider: defaultProvider,
    modelId: settings.defaultModel ?? matchedProvider?.models[0]?.id ?? 'claude-fable-5',
  }
  const catalog: ModelCatalog = { providers, defaultModel }
  return {
    models,
    catalog,
    defaultModel,
    describe: () =>
      `providers: ${loaded.join(', ')}; default ${defaultModel.provider}/${defaultModel.modelId}`,
  }
}

function resolveHeaders(
  headers: Record<string, string>,
  env: Record<string, string | undefined> = process.env,
): Record<string, string> {
  return Object.fromEntries(
    Object.entries(headers).map(([k, v]) => [k, resolveConfigValue(v, env) ?? '']),
  )
}

export interface SaveProviderCredentialsInput {
  provider: string
  modelId: string
  apiKey?: string
  baseUrl?: string
  api?: ApiId
}

const FORBIDDEN_PROVIDER_NAMES = new Set([
  '__proto__',
  'constructor',
  'prototype',
  'toString',
  'valueOf',
  'hasOwnProperty',
])

function isLoopbackHost(hostname: string): boolean {
  const h = hostname.toLowerCase().replace(/^\[|\]$/g, '')
  return h === 'localhost' || h === '127.0.0.1' || h === '::1'
}

function isBlockedMetadataHost(hostname: string): boolean {
  const h = hostname.toLowerCase().replace(/^\[|\]$/g, '')
  if (
    h === '169.254.169.254' ||
    h === '169.254.170.2' ||
    h === 'metadata.google.internal' ||
    h === 'metadata.goog' ||
    h === 'fd00:ec2::254'
  ) {
    return true
  }
  // Link-local IPv4 (169.254.0.0/16), IPv6 (fe80::/10), and IPv4-mapped IPv6
  // (::ffff:169.254.0.0/16, normalized by URL parser to ::ffff:a9fe:xxxx).
  if (/^169\.254\.\d{1,3}\.\d{1,3}$/.test(h)) return true
  if (/^fe[89ab][0-9a-f]:/i.test(h)) return true
  if (/^::ffff:(?:a9fe:[0-9a-f]{1,4}|169\.254\.\d{1,3}\.\d{1,3})$/i.test(h)) return true
  return false
}

function isValidHttpUrl(raw: string): boolean {
  try {
    const u = new URL(raw)
    if (u.username || u.password) return false
    if (isBlockedMetadataHost(u.hostname)) return false
    if (u.protocol === 'https:') return true
    if (u.protocol === 'http:') return isLoopbackHost(u.hostname)
    return false
  } catch {
    return false
  }
}

function bestEffortChmod(targetPath: string, mode: number): void {
  try {
    chmodSync(targetPath, mode)
  } catch {
    // Best-effort on filesystems without POSIX chmod support.
  }
}

function writeFileAtomic(filePath: string, content: string, mode = 0o600): void {
  const tmpPath = `${filePath}.tmp.${process.pid}.${randomBytes(6).toString('hex')}`
  try {
    writeFileSync(tmpPath, content, { mode })
    bestEffortChmod(tmpPath, mode)
    renameSync(tmpPath, filePath)
    bestEffortChmod(filePath, mode)
  } catch (err) {
    try {
      unlinkSync(tmpPath)
    } catch {
      // Ignore cleanup errors.
    }
    throw err
  }
}

export interface ProviderCredentialFilesSnapshot {
  authExisted: boolean
  authContent: string | null
  modelsExisted: boolean
  modelsContent: string | null
}

export function snapshotProviderCredentialFiles(agentDir: string): ProviderCredentialFilesSnapshot {
  const authPath = join(agentDir, 'auth.json')
  const modelsPath = join(agentDir, 'models.json')
  const authExisted = existsSync(authPath)
  const modelsExisted = existsSync(modelsPath)
  return {
    authExisted,
    authContent: authExisted ? readFileSync(authPath, 'utf8') : null,
    modelsExisted,
    modelsContent: modelsExisted ? readFileSync(modelsPath, 'utf8') : null,
  }
}

export function restoreProviderCredentialFiles(
  agentDir: string,
  snapshot: ProviderCredentialFilesSnapshot,
): void {
  const authPath = join(agentDir, 'auth.json')
  const modelsPath = join(agentDir, 'models.json')
  if (snapshot.authExisted && snapshot.authContent !== null) {
    writeFileAtomic(authPath, snapshot.authContent, 0o600)
  } else if (!snapshot.authExisted && existsSync(authPath)) {
    try {
      unlinkSync(authPath)
    } catch {
      // Best-effort rollback.
    }
  }
  if (snapshot.modelsExisted && snapshot.modelsContent !== null) {
    writeFileAtomic(modelsPath, snapshot.modelsContent, 0o600)
  } else if (!snapshot.modelsExisted && existsSync(modelsPath)) {
    try {
      unlinkSync(modelsPath)
    } catch {
      // Best-effort rollback.
    }
  }
}

/**
 * Persists provider credentials atomically to `<agentDir>/auth.json` (mode 0600)
 * and, for custom providers, custom endpoints, or when stripping a stale
 * `models.json` `apiKey`, updates `<agentDir>/models.json` (mode 0600) without
 * storing secrets in `models.json`. Returns the reloaded pi model catalog.
 *
 * Note on storage format: API keys are written to `<agentDir>/auth.json` (0600)
 * rather than `CredentialVault` (`src/adapters/vault/`) because `CredentialVault`
 * is scoped to Hub external integrations and cannot be read by the upstream `pi`
 * CLI / `@earendil-works/pi-ai` agent runtime, which expects `~/.pi/agent/auth.json`.
 * Atomic temp-file + rename writes and rollback on verification failure ensure
 * disk state never drifts on invalid inputs or partial write failures.
 */
export function saveProviderCredentials(
  input: SaveProviderCredentialsInput,
  agentDir = join(homedir(), '.pi', 'agent'),
  env: Record<string, string | undefined> = process.env,
): LoadedModels {
  const provider = input.provider.trim()
  const modelId = input.modelId.trim()
  const apiKey = input.apiKey?.trim()
  const baseUrl = input.baseUrl?.trim()
  const requestedApi = input.api

  if (
    !provider ||
    FORBIDDEN_PROVIDER_NAMES.has(provider) ||
    !/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(provider)
  ) {
    throw new Error('provider must be a non-empty identifier (letters, digits, ., _, -)')
  }
  if (!modelId || /\s/.test(modelId)) {
    throw new Error('modelId must be a non-empty model identifier without whitespace')
  }
  if (requestedApi !== undefined && !Object.hasOwn(APIS, requestedApi)) {
    throw new Error(
      `unsupported api "${String(requestedApi)}"; expected anthropic-messages, openai-responses, or openai-completions`,
    )
  }
  if (baseUrl !== undefined && baseUrl.length > 0 && !isValidHttpUrl(baseUrl)) {
    throw new Error(
      'baseUrl must be a valid https:// URL (or http:// for localhost/loopback) without userinfo',
    )
  }

  const builtin = BUILTIN_ENV_PROVIDERS.find((p) => p.id === provider)
  mkdirSync(agentDir, { recursive: true, mode: 0o700 })
  bestEffortChmod(agentDir, 0o700)

  const authPath = join(agentDir, 'auth.json')
  const modelsPath = join(agentDir, 'models.json')
  const existingAuth: Record<string, unknown> = existsSync(authPath)
    ? (JSON.parse(readFileSync(authPath, 'utf8')) as Record<string, unknown>)
    : {}
  const existingAuthEntry = Object.hasOwn(existingAuth, provider)
    ? (existingAuth[provider] as { key?: unknown } | undefined)
    : undefined
  const existingKey = typeof existingAuthEntry?.key === 'string' ? existingAuthEntry.key.trim() : ''
  const envKey = builtin ? env[builtin.envVar]?.trim() : ''

  const existingModels: { providers?: Record<string, any> } = existsSync(modelsPath)
    ? (JSON.parse(readFileSync(modelsPath, 'utf8')) as { providers?: Record<string, any> })
    : { providers: {} }
  const existingProvidersMap = existingModels.providers ?? {}
  const existingProviderEntry =
    Object.hasOwn(existingProvidersMap, provider) &&
    existingProvidersMap[provider] &&
    typeof existingProvidersMap[provider] === 'object'
      ? (existingProvidersMap[provider] as Record<string, any>)
      : undefined

  if (builtin && !baseUrl && !apiKey && !existingKey && !envKey) {
    throw new Error(`API key is required for provider "${provider}"`)
  }
  if (!builtin && !baseUrl && !existingProviderEntry?.baseUrl) {
    throw new Error(`baseUrl is required for custom provider "${provider}"`)
  }

  const snapshot = snapshotProviderCredentialFiles(agentDir)
  try {
    if (apiKey) {
      const nextAuth: Record<string, unknown> = {
        ...existingAuth,
        [provider]: { type: 'api_key', key: apiKey },
      }
      writeFileAtomic(authPath, `${JSON.stringify(nextAuth, null, 2)}\n`, 0o600)
    }

    const needsModelsJsonUpdate = !builtin || Boolean(baseUrl) || !builtin.models.includes(modelId)
    const hasStaleModelsJsonApiKey =
      Boolean(apiKey) &&
      existingProviderEntry !== undefined &&
      Object.hasOwn(existingProviderEntry, 'apiKey')

    if (needsModelsJsonUpdate) {
      const providersMap: Record<string, any> = { ...existingProvidersMap }
      const prevEntry: Record<string, any> = existingProviderEntry
        ? { ...existingProviderEntry }
        : {}
      const effectiveApi: ApiId =
        requestedApi ?? prevEntry.api ?? builtin?.api ?? 'openai-completions'
      const effectiveBaseUrl: string | undefined = baseUrl || prevEntry.baseUrl || builtin?.baseUrl
      const prevModels: Array<Record<string, unknown>> = Array.isArray(prevEntry.models)
        ? prevEntry.models.map((m: unknown) =>
            m && typeof m === 'object' ? { ...(m as Record<string, unknown>) } : { id: String(m) },
          )
        : builtin
          ? builtin.models.map((id) => ({ id }))
          : []
      if (!prevModels.some((m) => m.id === modelId)) {
        prevModels.unshift({ id: modelId })
      }
      // Never write apiKey into models.json; keep secrets strictly in auth.json (0600).
      delete prevEntry.apiKey
      providersMap[provider] = {
        ...prevEntry,
        name: prevEntry.name ?? builtin?.name ?? provider,
        api: effectiveApi,
        ...(effectiveBaseUrl ? { baseUrl: effectiveBaseUrl } : {}),
        models: prevModels,
      }
      writeFileAtomic(
        modelsPath,
        `${JSON.stringify({ ...existingModels, providers: providersMap }, null, 2)}\n`,
        0o600,
      )
    } else if (hasStaleModelsJsonApiKey && existingProviderEntry) {
      // Remove stale models.json apiKey so the newly saved auth.json key is not shadowed.
      const providersMap: Record<string, any> = { ...existingProvidersMap }
      const cleanedEntry: Record<string, any> = { ...existingProviderEntry }
      delete cleanedEntry.apiKey
      providersMap[provider] = cleanedEntry
      writeFileAtomic(
        modelsPath,
        `${JSON.stringify({ ...existingModels, providers: providersMap }, null, 2)}\n`,
        0o600,
      )
    }

    const loaded = loadPiModels(agentDir, env)
    const prov = loaded.catalog.providers.find((p) => p.id === provider)
    if (!prov || !prov.models.some((m) => m.id === modelId)) {
      throw new Error(`failed to load model ${provider}/${modelId} after saving credentials`)
    }
    return loaded
  } catch (err) {
    restoreProviderCredentialFiles(agentDir, snapshot)
    throw err
  }
}
