// Persistent config for external MCP servers (~/.superagent/mcps.yaml, mode 0600)
// and `sa-ext/v1` plugins (~/.superagent/plugins.yaml, mode 0600).
// Also retains legacy `integrations.yaml` loader for one-time migration.
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname } from 'node:path'
import { parse, stringify } from 'yaml'
import type {
  IntegrationConfig,
  IntegrationKind,
  IntegrationSecretStatus,
  McpAccessMode,
  McpIntegrationSettings,
  PluginDisplayMeta,
  PluginIntegrationSettings,
  PluginPolicySettings,
  PluginRateLimitSettings,
  WebhookDefaultTarget,
} from '../domain/integration.ts'

const INTEGRATION_ID_RE = /^[a-z0-9][a-z0-9._-]{0,47}$/
const VALID_DEFAULT_TARGET_KINDS = new Set<WebhookDefaultTarget['kind']>([
  'watches_only',
  'main',
  'plan',
  'ticket',
])

export function isValidIntegrationId(id: string): boolean {
  return INTEGRATION_ID_RE.test(id)
}

function asStringArray(raw: unknown, label: string): string[] | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!Array.isArray(raw) || !raw.every((x) => typeof x === 'string')) {
    throw new Error(`${label} must be a list of strings`)
  }
  const out = raw.map((x) => x.trim()).filter(Boolean)
  return out.length > 0 ? out : undefined
}

function asStringMap(raw: unknown, label: string): Record<string, string> | undefined {
  if (raw === undefined || raw === null) return undefined
  if (typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error(`${label} must be a string map`)
  }
  const out: Record<string, string> = {}
  for (const [k, v] of Object.entries(raw as Record<string, unknown>)) {
    const key = k.trim()
    if (!key) continue
    if (typeof v !== 'string') throw new Error(`${label}.${key} must be a string`)
    out[key] = v
  }
  return Object.keys(out).length > 0 ? out : undefined
}

function parseMcpSettings(raw: Record<string, unknown>, id: string): McpIntegrationSettings {
  const transport =
    raw.transport === 'http' ? 'http' : raw.transport === 'stdio' ? 'stdio' : undefined
  if (!transport) {
    throw new Error(`integration "${id}": mcp.transport must be "stdio" or "http"`)
  }
  const accessMode: McpAccessMode =
    raw.accessMode === undefined || raw.accessMode === null || raw.accessMode === ''
      ? 'read_only'
      : raw.accessMode === 'read_only' || raw.accessMode === 'read_write'
        ? raw.accessMode
        : (() => {
            throw new Error(
              `integration "${id}": mcp.accessMode must be "read_only" or "read_write"`,
            )
          })()
  let timeoutMs: number | undefined
  if (raw.timeoutMs !== undefined && raw.timeoutMs !== null && raw.timeoutMs !== '') {
    const n = Number(raw.timeoutMs)
    if (!Number.isFinite(n) || n < 1_000 || n > 300_000) {
      throw new Error(`integration "${id}": mcp.timeoutMs must be between 1000 and 300000`)
    }
    timeoutMs = Math.floor(n)
  }
  if (transport === 'stdio') {
    const command = typeof raw.command === 'string' ? raw.command.trim() : ''
    if (!command) throw new Error(`integration "${id}": mcp stdio transport requires command`)
    const args = asStringArray(raw.args, `integration "${id}".args`)
    const env = asStringMap(raw.env, `integration "${id}".env`)
    const allowedTools = asStringArray(raw.allowedTools, `integration "${id}".allowedTools`)
    const blockedTools = asStringArray(raw.blockedTools, `integration "${id}".blockedTools`)
    return {
      transport,
      command,
      ...(args ? { args } : {}),
      ...(env ? { env } : {}),
      accessMode,
      ...(allowedTools ? { allowedTools } : {}),
      ...(blockedTools ? { blockedTools } : {}),
      ...(timeoutMs !== undefined ? { timeoutMs } : {}),
    }
  }
  const url = typeof raw.url === 'string' ? raw.url.trim() : ''
  if (!url) throw new Error(`integration "${id}": mcp http transport requires url`)
  try {
    const parsed = new URL(url)
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
      throw new Error('protocol must be http or https')
    }
  } catch (e) {
    throw new Error(
      `integration "${id}": invalid mcp url "${url}" (${e instanceof Error ? e.message : String(e)})`,
    )
  }
  const headers = asStringMap(raw.headers, `integration "${id}".headers`)
  const allowedTools = asStringArray(raw.allowedTools, `integration "${id}".allowedTools`)
  const blockedTools = asStringArray(raw.blockedTools, `integration "${id}".blockedTools`)
  return {
    transport,
    url,
    ...(headers ? { headers } : {}),
    accessMode,
    ...(allowedTools ? { allowedTools } : {}),
    ...(blockedTools ? { blockedTools } : {}),
    ...(timeoutMs !== undefined ? { timeoutMs } : {}),
  }
}

function parseDefaultTarget(raw: unknown, id: string, label: string): WebhookDefaultTarget {
  const dtRaw =
    raw && typeof raw === 'object' && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {}
  const dtKindRaw =
    typeof dtRaw.kind === 'string' && dtRaw.kind.trim() ? dtRaw.kind.trim() : 'watches_only'
  if (!VALID_DEFAULT_TARGET_KINDS.has(dtKindRaw as WebhookDefaultTarget['kind'])) {
    throw new Error(
      `integration "${id}": ${label}.kind must be watches_only, main, plan, or ticket`,
    )
  }
  const dtKind = dtKindRaw as WebhookDefaultTarget['kind']
  const defaultTarget: WebhookDefaultTarget = { kind: dtKind }
  if (dtKind === 'plan') {
    const pid = Number(dtRaw.planId)
    if (!Number.isInteger(pid) || pid <= 0) {
      throw new Error(`integration "${id}": ${label}.planId must be a positive integer`)
    }
    defaultTarget.planId = pid
  } else if (dtKind === 'ticket') {
    const tid = typeof dtRaw.ticketId === 'string' ? dtRaw.ticketId.trim() : ''
    if (!tid) throw new Error(`integration "${id}": ${label}.ticketId is required`)
    defaultTarget.ticketId = tid
  }
  return defaultTarget
}

function parsePositiveBound(
  raw: unknown,
  label: string,
  min: number,
  max: number,
): number | undefined {
  if (raw === undefined || raw === null || raw === '') return undefined
  const n = Number(raw)
  if (!Number.isFinite(n) || n < min || n > max) {
    throw new Error(`${label} must be between ${min} and ${max}`)
  }
  return n
}

function parsePluginDisplay(raw: unknown, id: string): PluginDisplayMeta | undefined {
  if (raw === undefined || raw === null) return undefined
  if (typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error(`integration "${id}": plugin.display must be an object`)
  }
  const d = raw as Record<string, unknown>
  const label = typeof d.label === 'string' && d.label.trim() ? d.label.trim() : undefined
  const avatar = typeof d.avatar === 'string' && d.avatar.trim() ? d.avatar.trim() : undefined
  const accentColor =
    typeof d.accentColor === 'string' && d.accentColor.trim() ? d.accentColor.trim() : undefined
  if (!label && !avatar && !accentColor) return undefined
  return {
    ...(label ? { label } : {}),
    ...(avatar ? { avatar } : {}),
    ...(accentColor ? { accentColor } : {}),
  }
}

function parsePluginRateLimit(raw: unknown, id: string): PluginRateLimitSettings | undefined {
  if (raw === undefined || raw === null) return undefined
  if (typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error(`integration "${id}": plugin.policy.rateLimit must be an object`)
  }
  const r = raw as Record<string, unknown>
  const channelEventsPerSec = parsePositiveBound(
    r.channelEventsPerSec,
    `integration "${id}".policy.rateLimit.channelEventsPerSec`,
    0.1,
    200,
  )
  const channelBurst = parsePositiveBound(
    r.channelBurst,
    `integration "${id}".policy.rateLimit.channelBurst`,
    1,
    500,
  )
  const noticesPerSec = parsePositiveBound(
    r.noticesPerSec,
    `integration "${id}".policy.rateLimit.noticesPerSec`,
    0.1,
    200,
  )
  const noticesBurst = parsePositiveBound(
    r.noticesBurst,
    `integration "${id}".policy.rateLimit.noticesBurst`,
    1,
    500,
  )
  const maxEvalsPerMin = parsePositiveBound(
    r.maxEvalsPerMin,
    `integration "${id}".policy.rateLimit.maxEvalsPerMin`,
    1,
    600,
  )
  const out: PluginRateLimitSettings = {
    ...(channelEventsPerSec !== undefined ? { channelEventsPerSec } : {}),
    ...(channelBurst !== undefined ? { channelBurst: Math.floor(channelBurst) } : {}),
    ...(noticesPerSec !== undefined ? { noticesPerSec } : {}),
    ...(noticesBurst !== undefined ? { noticesBurst: Math.floor(noticesBurst) } : {}),
    ...(maxEvalsPerMin !== undefined ? { maxEvalsPerMin: Math.floor(maxEvalsPerMin) } : {}),
  }
  return Object.keys(out).length > 0 ? out : undefined
}

function parsePluginPolicy(raw: unknown, id: string): PluginPolicySettings | undefined {
  if (raw === undefined || raw === null) return undefined
  if (typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error(`integration "${id}": plugin.policy must be an object`)
  }
  const p = raw as Record<string, unknown>
  const allowedSendersRaw = asStringArray(
    p.allowedSenders,
    `integration "${id}".policy.allowedSenders`,
  )
  const allowedSenders = allowedSendersRaw ? [...new Set(allowedSendersRaw)] : undefined
  const actorLogin =
    typeof p.actorLogin === 'string' && p.actorLogin.trim() ? p.actorLogin.trim() : undefined
  const senderLogins = asStringMap(p.senderLogins, `integration "${id}".policy.senderLogins`)
  const defaultTarget =
    p.defaultTarget !== undefined && p.defaultTarget !== null
      ? parseDefaultTarget(p.defaultTarget, id, 'plugin.policy.defaultTarget')
      : undefined
  const rateLimit = parsePluginRateLimit(p.rateLimit, id)
  const out: PluginPolicySettings = {
    ...(allowedSenders ? { allowedSenders } : {}),
    ...(actorLogin ? { actorLogin } : {}),
    ...(senderLogins ? { senderLogins } : {}),
    ...(defaultTarget ? { defaultTarget } : {}),
    ...(rateLimit ? { rateLimit } : {}),
  }
  return Object.keys(out).length > 0 ? out : undefined
}

function parsePluginSettings(raw: Record<string, unknown>, id: string): PluginIntegrationSettings {
  const command = typeof raw.command === 'string' ? raw.command.trim() : ''
  if (!command) throw new Error(`integration "${id}": plugin requires command`)
  const args = asStringArray(raw.args, `integration "${id}".args`)
  const env = asStringMap(raw.env, `integration "${id}".env`)
  if (
    raw.config !== undefined &&
    raw.config !== null &&
    (typeof raw.config !== 'object' || Array.isArray(raw.config))
  ) {
    throw new Error(`integration "${id}": plugin.config must be an object`)
  }
  const config =
    raw.config && typeof raw.config === 'object' && !Array.isArray(raw.config)
      ? (raw.config as Record<string, unknown>)
      : undefined
  const secrets = asStringMap(raw.secrets, `integration "${id}".secrets`)
  const timeoutRaw = parsePositiveBound(
    raw.timeoutMs,
    `integration "${id}".timeoutMs`,
    1_000,
    300_000,
  )
  const timeoutMs = timeoutRaw !== undefined ? Math.floor(timeoutRaw) : undefined
  const policy = parsePluginPolicy(raw.policy, id)
  const display = parsePluginDisplay(raw.display, id)
  return {
    command,
    ...(args ? { args } : {}),
    ...(env ? { env } : {}),
    ...(config ? { config } : {}),
    ...(secrets ? { secrets } : {}),
    ...(timeoutMs !== undefined ? { timeoutMs } : {}),
    ...(policy ? { policy } : {}),
    ...(display ? { display } : {}),
  }
}

export function validateIntegrationConfig(raw: unknown): IntegrationConfig {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error('integration config must be an object')
  }
  const r = raw as Record<string, unknown>
  const id = typeof r.id === 'string' ? r.id.trim().toLowerCase() : ''
  if (!isValidIntegrationId(id)) {
    throw new Error(`integration id "${String(r.id ?? '')}" must match ${INTEGRATION_ID_RE.source}`)
  }
  const kind = typeof r.kind === 'string' ? r.kind.trim().toLowerCase() : ''
  if (kind === 'lark_bot') {
    throw new Error(
      `integration "${id}": built-in kind "lark_bot" has been removed; install and configure the external "lark-cli" plugin in plugins.yaml`,
    )
  }
  if (kind === 'webhook') {
    throw new Error(
      `integration "${id}": built-in kind "webhook" has been removed; install and configure the "gitlab", "github", or generic "webhook" plugin in plugins.yaml`,
    )
  }
  if (kind !== 'mcp' && kind !== 'plugin') {
    throw new Error(`integration "${id}": unsupported kind "${kind}" (expected "mcp" or "plugin")`)
  }
  const name = typeof r.name === 'string' && r.name.trim() ? r.name.trim() : id
  const enabled = r.enabled === undefined ? true : Boolean(r.enabled)
  const settingsRaw =
    r.settings && typeof r.settings === 'object' && !Array.isArray(r.settings)
      ? (r.settings as Record<string, unknown>)
      : {}
  const settings =
    kind === 'mcp'
      ? (parseMcpSettings(settingsRaw, id) as unknown as Record<string, unknown>)
      : (parsePluginSettings(settingsRaw, id) as unknown as Record<string, unknown>)
  return { id, kind, name, enabled, settings }
}

export function secretHint(value: string): string {
  const s = value.trim()
  if (s.length <= 4) return '••••'
  if (s.length <= 10) return `…${s.slice(-3)}`
  const dashIdx = s.indexOf('-')
  const prefix = dashIdx > 0 && dashIdx <= 8 ? `${s.slice(0, dashIdx + 1)}` : ''
  return `${prefix}…${s.slice(-4)}`
}

export function redactIntegrationConfig(cfg: IntegrationConfig): {
  settings: Record<string, unknown>
  secretStatus: Record<string, IntegrationSecretStatus>
} {
  const secretStatus: Record<string, IntegrationSecretStatus> = {}
  const out: Record<string, unknown> = { ...cfg.settings }

  if (cfg.kind === 'mcp') {
    const rawEnv = cfg.settings.env as Record<string, string> | undefined
    if (rawEnv && typeof rawEnv === 'object') {
      const envKeys: string[] = []
      for (const [k, v] of Object.entries(rawEnv)) {
        envKeys.push(k)
        secretStatus[`env.${k}`] = { configured: Boolean(v), ...(v ? { hint: secretHint(v) } : {}) }
      }
      out.env = Object.fromEntries(envKeys.map((k) => [k, '']))
      out.envKeys = envKeys
    }
    const rawHeaders = cfg.settings.headers as Record<string, string> | undefined
    if (rawHeaders && typeof rawHeaders === 'object') {
      const headerKeys: string[] = []
      for (const [k, v] of Object.entries(rawHeaders)) {
        headerKeys.push(k)
        secretStatus[`headers.${k}`] = {
          configured: Boolean(v),
          ...(v ? { hint: secretHint(v) } : {}),
        }
      }
      out.headers = Object.fromEntries(headerKeys.map((k) => [k, '']))
      out.headerKeys = headerKeys
    }
    return { settings: out, secretStatus }
  }

  if (cfg.kind === 'plugin') {
    const rawEnv = cfg.settings.env as Record<string, string> | undefined
    if (rawEnv && typeof rawEnv === 'object') {
      const envKeys: string[] = []
      for (const [k, v] of Object.entries(rawEnv)) {
        envKeys.push(k)
        secretStatus[`env.${k}`] = { configured: Boolean(v), ...(v ? { hint: secretHint(v) } : {}) }
      }
      out.env = Object.fromEntries(envKeys.map((k) => [k, '']))
      out.envKeys = envKeys
    }
    const rawSecrets = cfg.settings.secrets as Record<string, string> | undefined
    if (rawSecrets && typeof rawSecrets === 'object') {
      const secretKeys: string[] = []
      for (const [k, v] of Object.entries(rawSecrets)) {
        secretKeys.push(k)
        secretStatus[`secrets.${k}`] = {
          configured: Boolean(v),
          ...(v ? { hint: secretHint(v) } : {}),
        }
      }
      out.secrets = Object.fromEntries(secretKeys.map((k) => [k, '']))
      out.secretKeys = secretKeys
    }
    return { settings: out, secretStatus }
  }

  return { settings: out, secretStatus }
}

/** Merge an incoming integration update with the previous saved config, preserving blank secret values. */
export function mergePreservingSecrets(
  prev: IntegrationConfig | undefined,
  next: IntegrationConfig,
  clearSecrets?: readonly string[],
): IntegrationConfig {
  const clearSet = new Set((clearSecrets ?? []).map((s) => s.trim()).filter(Boolean))
  const settings: Record<string, unknown> = { ...next.settings }

  if (!prev || prev.kind !== next.kind) {
    return { ...next, settings }
  }

  if (next.kind === 'mcp') {
    const prevEnv = (prev.settings.env as Record<string, string> | undefined) ?? {}
    const rawNextEnv = next.settings.env as Record<string, string> | undefined
    if (rawNextEnv !== undefined || Object.keys(prevEnv).length > 0) {
      const mergedEnv: Record<string, string> = {}
      const keys = new Set([...Object.keys(prevEnv), ...Object.keys(rawNextEnv ?? {})])
      for (const k of keys) {
        if (clearSet.has(`env.${k}`)) continue
        const incoming = rawNextEnv?.[k]
        if (incoming !== undefined && incoming !== '') {
          mergedEnv[k] = incoming
        } else if (prevEnv[k] !== undefined && prevEnv[k] !== '') {
          mergedEnv[k] = prevEnv[k]
        }
      }
      if (Object.keys(mergedEnv).length > 0) settings.env = mergedEnv
      else delete settings.env
    }

    const prevHeaders = (prev.settings.headers as Record<string, string> | undefined) ?? {}
    const rawNextHeaders = next.settings.headers as Record<string, string> | undefined
    if (rawNextHeaders !== undefined || Object.keys(prevHeaders).length > 0) {
      const mergedHeaders: Record<string, string> = {}
      const keys = new Set([...Object.keys(prevHeaders), ...Object.keys(rawNextHeaders ?? {})])
      for (const k of keys) {
        if (clearSet.has(`headers.${k}`)) continue
        const incoming = rawNextHeaders?.[k]
        if (incoming !== undefined && incoming !== '') {
          mergedHeaders[k] = incoming
        } else if (prevHeaders[k] !== undefined && prevHeaders[k] !== '') {
          mergedHeaders[k] = prevHeaders[k]
        }
      }
      if (Object.keys(mergedHeaders).length > 0) settings.headers = mergedHeaders
      else delete settings.headers
    }
    return { ...next, settings }
  }

  if (next.kind === 'plugin') {
    const prevEnv = (prev.settings.env as Record<string, string> | undefined) ?? {}
    const rawNextEnv = next.settings.env as Record<string, string> | undefined
    if (rawNextEnv !== undefined || Object.keys(prevEnv).length > 0) {
      const mergedEnv: Record<string, string> = {}
      const keys = new Set([...Object.keys(prevEnv), ...Object.keys(rawNextEnv ?? {})])
      for (const k of keys) {
        if (clearSet.has(`env.${k}`)) continue
        const incoming = rawNextEnv?.[k]
        if (incoming !== undefined && incoming !== '') {
          mergedEnv[k] = incoming
        } else if (prevEnv[k] !== undefined && prevEnv[k] !== '') {
          mergedEnv[k] = prevEnv[k]
        }
      }
      if (Object.keys(mergedEnv).length > 0) settings.env = mergedEnv
      else delete settings.env
    }

    const prevSecrets = (prev.settings.secrets as Record<string, string> | undefined) ?? {}
    const rawNextSecrets = next.settings.secrets as Record<string, string> | undefined
    if (rawNextSecrets !== undefined || Object.keys(prevSecrets).length > 0) {
      const mergedSecrets: Record<string, string> = {}
      const keys = new Set([...Object.keys(prevSecrets), ...Object.keys(rawNextSecrets ?? {})])
      for (const k of keys) {
        if (clearSet.has(`secrets.${k}`)) continue
        const incoming = rawNextSecrets?.[k]
        if (incoming !== undefined && incoming !== '') {
          mergedSecrets[k] = incoming
        } else if (prevSecrets[k] !== undefined && prevSecrets[k] !== '') {
          mergedSecrets[k] = prevSecrets[k]
        }
      }
      if (Object.keys(mergedSecrets).length > 0) settings.secrets = mergedSecrets
      else delete settings.secrets
    }
    return { ...next, settings }
  }

  return { ...next, settings }
}

function writeSecureYamlIfChanged(
  path: string,
  serialized: string,
  writeWhenMissing: boolean,
): void {
  const exists = existsSync(path)
  if (!exists && !writeWhenMissing) return
  if (exists && readFileSync(path, 'utf8') === serialized) return
  mkdirSync(dirname(path), { recursive: true, mode: 0o700 })
  writeFileSync(path, serialized, { mode: 0o600 })
  try {
    chmodSync(path, 0o600)
  } catch {
    // Ignore on filesystems without POSIX modes.
  }
}

function loadTypedList(
  path: string | undefined,
  expectedKind: IntegrationKind,
  rootKey: 'mcps' | 'plugins',
): IntegrationConfig[] {
  if (!path || !existsSync(path)) return []
  const rawDoc = parse(readFileSync(path, 'utf8')) as Record<string, unknown> | unknown[] | null
  const list = Array.isArray(rawDoc) ? rawDoc : rawDoc?.[rootKey]
  if (list === undefined || list === null) return []
  if (!Array.isArray(list)) throw new Error(`${path}: ${rootKey} must be a list`)
  const seen = new Set<string>()
  const out: IntegrationConfig[] = []
  for (const item of list) {
    if (!item || typeof item !== 'object' || Array.isArray(item)) {
      throw new Error(`${path}: ${rootKey} entries must be objects`)
    }
    const entry = item as Record<string, unknown>
    const rawKind =
      typeof entry.kind === 'string' && entry.kind.trim()
        ? entry.kind.trim().toLowerCase()
        : expectedKind
    const cfg = validateIntegrationConfig({ ...entry, kind: rawKind })
    if (cfg.kind !== expectedKind) {
      throw new Error(
        `${path}: entry "${cfg.id}" has kind "${cfg.kind}" (expected "${expectedKind}" in ${rootKey}.yaml)`,
      )
    }
    if (seen.has(cfg.id)) throw new Error(`${path}: duplicate ${expectedKind} id "${cfg.id}"`)
    seen.add(cfg.id)
    out.push(cfg)
  }
  return out
}

function serializeTypedList(
  expectedKind: IntegrationKind,
  rootKey: 'mcps' | 'plugins',
  list: readonly IntegrationConfig[],
): string {
  const seen = new Set<string>()
  const rows: Array<{
    id: string
    name: string
    enabled: boolean
    settings: Record<string, unknown>
  }> = []
  for (const item of list) {
    const cfg = validateIntegrationConfig(item)
    if (cfg.kind !== expectedKind) {
      throw new Error(
        `${rootKey}.yaml: entry "${cfg.id}" has kind "${cfg.kind}" (expected "${expectedKind}")`,
      )
    }
    if (seen.has(cfg.id)) throw new Error(`duplicate ${expectedKind} id "${cfg.id}"`)
    seen.add(cfg.id)
    rows.push({
      id: cfg.id,
      name: cfg.name,
      enabled: cfg.enabled,
      settings: cfg.settings,
    })
  }
  return stringify({ [rootKey]: rows })
}

export function loadMcps(path: string | undefined): IntegrationConfig[] {
  return loadTypedList(path, 'mcp', 'mcps')
}

export function saveMcps(path: string, list: readonly IntegrationConfig[]): void {
  const serialized = serializeTypedList('mcp', 'mcps', list)
  writeSecureYamlIfChanged(path, serialized, true)
}

export function loadPlugins(path: string | undefined): IntegrationConfig[] {
  return loadTypedList(path, 'plugin', 'plugins')
}

export function savePlugins(path: string, list: readonly IntegrationConfig[]): void {
  const serialized = serializeTypedList('plugin', 'plugins', list)
  writeSecureYamlIfChanged(path, serialized, true)
}

export function loadIntegrations(path: string | undefined): IntegrationConfig[] {
  if (!path || !existsSync(path)) return []
  const rawDoc = parse(readFileSync(path, 'utf8')) as
    | { integrations?: unknown[] }
    | unknown[]
    | null
  const list = Array.isArray(rawDoc) ? rawDoc : rawDoc?.integrations
  if (list === undefined || list === null) return []
  if (!Array.isArray(list)) throw new Error(`${path}: integrations must be a list`)
  const seen = new Set<string>()
  const out: IntegrationConfig[] = []
  for (const item of list) {
    const cfg = validateIntegrationConfig(item)
    if (seen.has(cfg.id)) throw new Error(`${path}: duplicate integration id "${cfg.id}"`)
    seen.add(cfg.id)
    out.push(cfg)
  }
  return out
}

export function loadSplitIntegrations(paths: {
  mcpsPath: string
  pluginsPath: string
  legacyIntegrationsPath?: string
}): { items: IntegrationConfig[]; migratedFromLegacy: boolean } {
  const hasMcps = existsSync(paths.mcpsPath)
  const hasPlugins = existsSync(paths.pluginsPath)
  if (
    !hasMcps &&
    !hasPlugins &&
    paths.legacyIntegrationsPath &&
    existsSync(paths.legacyIntegrationsPath)
  ) {
    return {
      items: loadIntegrations(paths.legacyIntegrationsPath),
      migratedFromLegacy: true,
    }
  }
  const mcps = loadMcps(paths.mcpsPath)
  const plugins = loadPlugins(paths.pluginsPath)
  const seen = new Set<string>()
  const items: IntegrationConfig[] = []
  for (const cfg of [...mcps, ...plugins]) {
    if (seen.has(cfg.id)) {
      throw new Error(`duplicate integration id "${cfg.id}" across mcps.yaml and plugins.yaml`)
    }
    seen.add(cfg.id)
    items.push(cfg)
  }
  return { items, migratedFromLegacy: false }
}

export function saveSplitIntegrations(
  paths: { mcpsPath: string; pluginsPath: string },
  list: readonly IntegrationConfig[],
): void {
  const mcps: IntegrationConfig[] = []
  const plugins: IntegrationConfig[] = []
  const seen = new Set<string>()
  for (const raw of list) {
    const cfg = validateIntegrationConfig(raw)
    if (seen.has(cfg.id)) throw new Error(`duplicate integration id "${cfg.id}"`)
    seen.add(cfg.id)
    if (cfg.kind === 'mcp') mcps.push(cfg)
    else plugins.push(cfg)
  }
  writeSecureYamlIfChanged(paths.mcpsPath, serializeTypedList('mcp', 'mcps', mcps), mcps.length > 0)
  writeSecureYamlIfChanged(
    paths.pluginsPath,
    serializeTypedList('plugin', 'plugins', plugins),
    plugins.length > 0,
  )
}
