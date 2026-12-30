// Parser, normalizer, validator, and redactor for bulk-importing standard
// Claude Code / Cursor `mcpServers` JSON blocks (or bare server maps) into
// SuperAgent `IntegrationConfig` records.
import type {
  IntegrationConfig,
  McpJsonImportConflictMode,
  McpJsonImportEntryAction,
  McpJsonImportEntryView,
  McpJsonImportSummary,
  RedactedIntegrationView,
} from '../domain/integration.ts'
import {
  isForbiddenObjectKey,
  isValidIntegrationId,
  normalizeIntegrationId,
  redactIntegrationConfig,
  validateIntegrationConfig,
} from './integrations.ts'

export const MAX_MCP_IMPORT_JSON_BYTES = 256 * 1024
export const MAX_MCP_IMPORT_SERVERS = 64
export const MAX_MCP_IMPORT_ARGS = 64
export const MAX_MCP_IMPORT_ENV_ENTRIES = 64
export const MAX_MCP_IMPORT_HEADER_ENTRIES = 32
export const MAX_MCP_IMPORT_TOOL_RULES = 128
export const MAX_MCP_IMPORT_STRING_LEN = 4096
export const MAX_MCP_IMPORT_KEY_LEN = 128

export interface ParsedMcpImportEntry {
  view: McpJsonImportEntryView
  config?: IntegrationConfig
}

export interface ParsedMcpImportBatch {
  ok: boolean
  error?: string
  conflictMode: McpJsonImportConflictMode
  valid: boolean
  summary: McpJsonImportSummary
  entries: ParsedMcpImportEntry[]
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return Boolean(value) && typeof value === 'object' && !Array.isArray(value)
}

function maskUrlEndpoint(rawUrl: string): string {
  const trimmed = rawUrl.trim()
  if (!trimmed) return ''
  try {
    const parsed = new URL(trimmed)
    const hasAuth = Boolean(parsed.username || parsed.password)
    const authPrefix = hasAuth ? '***@' : ''
    const querySuffix = parsed.search ? '?…' : ''
    return `${parsed.protocol}//${authPrefix}${parsed.host}${parsed.pathname}${querySuffix}`
  } catch {
    return trimmed
      .replace(/([a-zA-Z][a-zA-Z0-9+.-]*:\/\/)[^/@\s]+@/g, '$1***@')
      .replace(/\?.*$/, '?…')
  }
}

function formatEndpoint(settings: Record<string, unknown>, transport: 'stdio' | 'http'): string {
  if (transport === 'stdio') {
    const command = typeof settings.command === 'string' ? settings.command.trim() : ''
    const args = Array.isArray(settings.args)
      ? settings.args.map((x) => String(x)).filter(Boolean)
      : []
    return [command, ...args].filter(Boolean).join(' ')
  }
  return typeof settings.url === 'string' ? maskUrlEndpoint(settings.url) : ''
}

function validateEntryBounds(rawEntry: Record<string, unknown>): string | null {
  const checkStrLen = (val: unknown, label: string): string | null => {
    if (typeof val === 'string' && val.length > MAX_MCP_IMPORT_STRING_LEN) {
      return `${label} exceeds maximum length of ${MAX_MCP_IMPORT_STRING_LEN} characters`
    }
    return null
  }

  for (const field of ['name', 'command', 'url'] as const) {
    if (Object.hasOwn(rawEntry, field)) {
      const err = checkStrLen(rawEntry[field], field)
      if (err) return err
    }
  }

  if (Object.hasOwn(rawEntry, 'args') && Array.isArray(rawEntry.args)) {
    if (rawEntry.args.length > MAX_MCP_IMPORT_ARGS) {
      return `args exceeds maximum count of ${MAX_MCP_IMPORT_ARGS}`
    }
    for (let i = 0; i < rawEntry.args.length; i++) {
      const err = checkStrLen(rawEntry.args[i], `args[${i}]`)
      if (err) return err
    }
  }

  for (const [field, maxEntries] of [
    ['env', MAX_MCP_IMPORT_ENV_ENTRIES],
    ['headers', MAX_MCP_IMPORT_HEADER_ENTRIES],
  ] as const) {
    if (Object.hasOwn(rawEntry, field) && isPlainObject(rawEntry[field])) {
      const mapEntries = Object.entries(rawEntry[field] as Record<string, unknown>)
      if (mapEntries.length > maxEntries) {
        return `${field} exceeds maximum count of ${maxEntries} entries`
      }
      for (const [k, v] of mapEntries) {
        if (k.length > MAX_MCP_IMPORT_KEY_LEN) {
          return `${field} key exceeds maximum length of ${MAX_MCP_IMPORT_KEY_LEN} characters`
        }
        const err = checkStrLen(v, `${field}.${k}`)
        if (err) return err
      }
    }
  }

  for (const field of ['allowedTools', 'blockedTools'] as const) {
    if (Object.hasOwn(rawEntry, field) && Array.isArray(rawEntry[field])) {
      if (rawEntry[field].length > MAX_MCP_IMPORT_TOOL_RULES) {
        return `${field} exceeds maximum count of ${MAX_MCP_IMPORT_TOOL_RULES}`
      }
      for (let i = 0; i < rawEntry[field].length; i++) {
        const err = checkStrLen(rawEntry[field][i], `${field}[${i}]`)
        if (err) return err
      }
    }
  }

  return null
}

function looksLikeSseUrl(rawUrl: unknown): boolean {
  if (typeof rawUrl !== 'string' || !rawUrl.trim()) return false
  try {
    const parsed = new URL(rawUrl.trim())
    const path = parsed.pathname.toLowerCase().replace(/\/+$/, '')
    return path.endsWith('/sse')
  } catch {
    return false
  }
}

function resolveTransport(raw: Record<string, unknown>): {
  transport: 'stdio' | 'http' | null
  normalizedFrom?: 'sse'
  error?: string
} {
  const rawTypeVal = Object.hasOwn(raw, 'type')
    ? raw.type
    : Object.hasOwn(raw, 'transport')
      ? raw.transport
      : undefined
  const rawType = typeof rawTypeVal === 'string' ? rawTypeVal.trim().toLowerCase() : ''

  if (rawType === 'stdio') {
    return { transport: 'stdio' }
  }
  if (rawType === 'http' || rawType === 'streamable-http' || rawType === 'streamablehttp') {
    return { transport: 'http' }
  }
  if (rawType === 'sse') {
    return { transport: 'http', normalizedFrom: 'sse' }
  }
  if (rawType) {
    return {
      transport: null,
      error: `unsupported transport "${rawType}" (expected "stdio", "http", or "sse")`,
    }
  }

  const hasCommand =
    Object.hasOwn(raw, 'command') &&
    typeof raw.command === 'string' &&
    raw.command.trim().length > 0
  const hasUrl =
    Object.hasOwn(raw, 'url') && typeof raw.url === 'string' && raw.url.trim().length > 0
  if (hasCommand) return { transport: 'stdio' }
  if (hasUrl) {
    return looksLikeSseUrl(raw.url)
      ? { transport: 'http', normalizedFrom: 'sse' }
      : { transport: 'http' }
  }
  return {
    transport: null,
    error: 'server entry requires "command" (stdio) or "url" (http/sse)',
  }
}

function extractRawServerMap(input: {
  json?: unknown
  mcpServers?: unknown
  servers?: unknown
}): { ok: true; map: Record<string, unknown> } | { ok: false; error: string } {
  let root: unknown

  if (typeof input.json === 'string') {
    if (Buffer.byteLength(input.json, 'utf8') > MAX_MCP_IMPORT_JSON_BYTES) {
      return {
        ok: false,
        error: `JSON payload exceeds maximum size of ${MAX_MCP_IMPORT_JSON_BYTES} bytes (256 KiB)`,
      }
    }
    const trimmed = input.json.trim()
    if (!trimmed) {
      return { ok: false, error: 'json is required' }
    }
    try {
      root = JSON.parse(trimmed)
    } catch (e) {
      return {
        ok: false,
        error: `Invalid JSON: ${e instanceof Error ? e.message : String(e)}`,
      }
    }
  } else if (input.mcpServers !== undefined) {
    if (!isPlainObject(input.mcpServers)) {
      return { ok: false, error: 'mcpServers must be an object' }
    }
    root = { mcpServers: input.mcpServers }
  } else if (input.servers !== undefined) {
    if (!isPlainObject(input.servers)) {
      return { ok: false, error: 'servers must be an object' }
    }
    root = { servers: input.servers }
  } else {
    return { ok: false, error: 'json or mcpServers object is required' }
  }

  if (!isPlainObject(root)) {
    return { ok: false, error: 'JSON root must be an object' }
  }

  let serverMap: Record<string, unknown>
  if (Object.hasOwn(root, 'mcpServers')) {
    if (!isPlainObject(root.mcpServers)) {
      return { ok: false, error: 'mcpServers must be an object' }
    }
    serverMap = root.mcpServers
  } else if (Object.hasOwn(root, 'servers')) {
    if (!isPlainObject(root.servers)) {
      return { ok: false, error: 'servers must be an object' }
    }
    serverMap = root.servers
  } else {
    serverMap = root
  }

  const serverKeys = Object.keys(serverMap)
  if (serverKeys.length === 0) {
    return { ok: false, error: 'No MCP servers found in JSON' }
  }
  if (serverKeys.length > MAX_MCP_IMPORT_SERVERS) {
    return {
      ok: false,
      error: `Too many MCP servers in import payload (${serverKeys.length}, max ${MAX_MCP_IMPORT_SERVERS})`,
    }
  }

  return { ok: true, map: serverMap }
}

export function parseMcpJsonImport(
  input: {
    json?: unknown
    mcpServers?: unknown
    servers?: unknown
  },
  existingIntegrations: readonly Pick<RedactedIntegrationView, 'id' | 'kind'>[],
  conflictMode: McpJsonImportConflictMode = 'skip',
): ParsedMcpImportBatch {
  const emptySummary: McpJsonImportSummary = {
    total: 0,
    valid: 0,
    invalid: 0,
    conflicts: 0,
    toCreate: 0,
    toOverwrite: 0,
    toSkip: 0,
    imported: 0,
    overwritten: 0,
    skipped: 0,
    failed: 0,
  }

  const extracted = extractRawServerMap(input)
  if (!extracted.ok) {
    return {
      ok: false,
      error: extracted.error,
      conflictMode,
      valid: false,
      summary: emptySummary,
      entries: [],
    }
  }

  const existingById = new Map<string, Pick<RedactedIntegrationView, 'id' | 'kind'>>()
  for (const item of existingIntegrations) {
    existingById.set(item.id.trim().toLowerCase(), item)
  }

  const seenIds = new Set<string>()
  const entries: ParsedMcpImportEntry[] = []

  for (const [sourceKey, rawEntry] of Object.entries(extracted.map)) {
    const notices: string[] = []

    if (sourceKey.length > MAX_MCP_IMPORT_KEY_LEN) {
      const truncated = `${sourceKey.slice(0, MAX_MCP_IMPORT_KEY_LEN)}…`
      entries.push({
        view: {
          sourceKey: truncated,
          id: '',
          name: truncated,
          transport: null,
          endpoint: '',
          envKeys: [],
          headerKeys: [],
          conflict: false,
          action: 'error',
          status: 'error',
          notices,
          error: `server key exceeds max length of ${MAX_MCP_IMPORT_KEY_LEN} characters`,
        },
      })
      continue
    }

    if (isForbiddenObjectKey(sourceKey)) {
      entries.push({
        view: {
          sourceKey,
          id: '',
          name: sourceKey.trim() || sourceKey,
          transport: null,
          endpoint: '',
          envKeys: [],
          headerKeys: [],
          conflict: false,
          action: 'error',
          status: 'error',
          notices,
          error: `forbidden server ID "${sourceKey}"`,
        },
      })
      continue
    }

    const normalizedId = normalizeIntegrationId(sourceKey)

    if (!isValidIntegrationId(normalizedId)) {
      entries.push({
        view: {
          sourceKey,
          id: normalizedId,
          name: sourceKey.trim() || sourceKey,
          transport: null,
          endpoint: '',
          envKeys: [],
          headerKeys: [],
          conflict: false,
          action: 'error',
          status: 'error',
          notices,
          error: `invalid server ID "${sourceKey}": cannot normalize to [a-z0-9][a-z0-9._-]{0,47}`,
        },
      })
      continue
    }

    if (normalizedId !== sourceKey) {
      notices.push(`Normalized ID from "${sourceKey}" to "${normalizedId}"`)
    }

    if (seenIds.has(normalizedId)) {
      entries.push({
        view: {
          sourceKey,
          id: normalizedId,
          name: sourceKey.trim() || normalizedId,
          transport: null,
          endpoint: '',
          envKeys: [],
          headerKeys: [],
          conflict: false,
          action: 'error',
          status: 'error',
          notices,
          error: `duplicate server ID "${normalizedId}" in import payload`,
        },
      })
      continue
    }
    seenIds.add(normalizedId)

    const existing = existingById.get(normalizedId)
    const conflict = Boolean(existing)
    const existingKind = existing?.kind

    if (!isPlainObject(rawEntry)) {
      entries.push({
        view: {
          sourceKey,
          id: normalizedId,
          name: sourceKey.trim() || normalizedId,
          transport: null,
          endpoint: '',
          envKeys: [],
          headerKeys: [],
          conflict,
          ...(existingKind ? { existingKind } : {}),
          action: 'error',
          status: 'error',
          notices,
          error: `server "${sourceKey}" must be a JSON object`,
        },
      })
      continue
    }

    const displayName =
      Object.hasOwn(rawEntry, 'name') && typeof rawEntry.name === 'string' && rawEntry.name.trim()
        ? rawEntry.name.trim()
        : sourceKey.trim() || normalizedId

    const boundsError = validateEntryBounds(rawEntry)
    if (boundsError) {
      entries.push({
        view: {
          sourceKey,
          id: normalizedId,
          name: displayName.slice(0, 128),
          transport: null,
          endpoint: '',
          envKeys: [],
          headerKeys: [],
          conflict,
          ...(existingKind ? { existingKind } : {}),
          action: 'error',
          status: 'error',
          notices,
          error: boundsError,
        },
      })
      continue
    }

    const resolvedTransport = resolveTransport(rawEntry)
    if (!resolvedTransport.transport) {
      entries.push({
        view: {
          sourceKey,
          id: normalizedId,
          name: displayName,
          transport: null,
          endpoint: '',
          envKeys: [],
          headerKeys: [],
          conflict,
          ...(existingKind ? { existingKind } : {}),
          action: 'error',
          status: 'error',
          notices,
          error: resolvedTransport.error ?? 'unable to determine MCP transport',
        },
      })
      continue
    }

    if (resolvedTransport.normalizedFrom === 'sse') {
      notices.push('SSE transport mapped to HTTP')
    }

    const rawEnabled = Object.hasOwn(rawEntry, 'enabled') ? rawEntry.enabled : undefined
    const rawDisabled = Object.hasOwn(rawEntry, 'disabled') ? rawEntry.disabled : undefined
    let entryValidationError: string | undefined

    if (rawEnabled !== undefined && typeof rawEnabled !== 'boolean') {
      entryValidationError = `integration "${normalizedId}": enabled must be a boolean`
    } else if (rawDisabled !== undefined && typeof rawDisabled !== 'boolean') {
      entryValidationError = `integration "${normalizedId}": disabled must be a boolean`
    }

    const enabled =
      typeof rawEnabled === 'boolean'
        ? rawEnabled
        : typeof rawDisabled === 'boolean'
          ? !rawDisabled
          : true

    // Bulk JSON import always enforces read_only access mode to prevent silent privilege escalation
    // from pasted third-party snippets; admins can edit individual servers afterward if needed.
    const rawAccessMode = Object.hasOwn(rawEntry, 'accessMode') ? rawEntry.accessMode : undefined
    if (
      !entryValidationError &&
      rawAccessMode !== undefined &&
      rawAccessMode !== null &&
      rawAccessMode !== ''
    ) {
      if (rawAccessMode === 'read_write') {
        notices.push('accessMode "read_write" is downgraded to "read_only" on bulk import')
      } else if (rawAccessMode !== 'read_only') {
        entryValidationError = `integration "${normalizedId}": mcp.accessMode must be "read_only" or "read_write"`
      }
    }
    const accessMode = 'read_only' as const

    // Both `timeoutMs` and `timeout` are validated in milliseconds (1000..300000).
    const rawTimeout = Object.hasOwn(rawEntry, 'timeoutMs')
      ? rawEntry.timeoutMs
      : Object.hasOwn(rawEntry, 'timeout')
        ? rawEntry.timeout
        : undefined
    let timeoutMs: number | undefined
    if (!entryValidationError && rawTimeout !== undefined && rawTimeout !== null) {
      if (typeof rawTimeout !== 'number' || !Number.isFinite(rawTimeout)) {
        entryValidationError = `integration "${normalizedId}": timeout/timeoutMs must be a finite number in milliseconds (1000-300000)`
      } else {
        timeoutMs = rawTimeout
      }
    }

    const rawSettings: Record<string, unknown> = {
      transport: resolvedTransport.transport,
      accessMode,
      ...(timeoutMs !== undefined ? { timeoutMs } : {}),
      ...(Object.hasOwn(rawEntry, 'allowedTools') && rawEntry.allowedTools !== undefined
        ? { allowedTools: rawEntry.allowedTools }
        : {}),
      ...(Object.hasOwn(rawEntry, 'blockedTools') && rawEntry.blockedTools !== undefined
        ? { blockedTools: rawEntry.blockedTools }
        : {}),
    }

    if (resolvedTransport.transport === 'stdio') {
      rawSettings.command = rawEntry.command
      if (Object.hasOwn(rawEntry, 'args') && rawEntry.args !== undefined) {
        rawSettings.args = rawEntry.args
      }
      if (Object.hasOwn(rawEntry, 'env') && rawEntry.env !== undefined) {
        rawSettings.env = rawEntry.env
      }
    } else {
      rawSettings.url = rawEntry.url
      if (Object.hasOwn(rawEntry, 'headers') && rawEntry.headers !== undefined) {
        rawSettings.headers = rawEntry.headers
      }
    }

    let validated: IntegrationConfig
    try {
      if (entryValidationError) {
        throw new Error(entryValidationError)
      }
      validated = validateIntegrationConfig({
        id: normalizedId,
        kind: 'mcp',
        name: displayName,
        enabled,
        settings: rawSettings,
      })
    } catch (e) {
      entries.push({
        view: {
          sourceKey,
          id: normalizedId,
          name: displayName,
          transport: resolvedTransport.transport,
          ...(resolvedTransport.normalizedFrom
            ? { normalizedFrom: resolvedTransport.normalizedFrom }
            : {}),
          endpoint: formatEndpoint(rawSettings, resolvedTransport.transport),
          envKeys:
            Object.hasOwn(rawEntry, 'env') && isPlainObject(rawEntry.env)
              ? Object.keys(rawEntry.env)
                  .map((k) => k.trim())
                  .filter(Boolean)
              : [],
          headerKeys:
            Object.hasOwn(rawEntry, 'headers') && isPlainObject(rawEntry.headers)
              ? Object.keys(rawEntry.headers)
                  .map((k) => k.trim())
                  .filter(Boolean)
              : [],
          conflict,
          ...(existingKind ? { existingKind } : {}),
          action: 'error',
          status: 'error',
          notices,
          error: e instanceof Error ? e.message : String(e),
        },
      })
      continue
    }

    const redacted = redactIntegrationConfig(validated)
    const envKeys = Array.isArray(redacted.settings.envKeys)
      ? (redacted.settings.envKeys as string[])
      : []
    const headerKeys = Array.isArray(redacted.settings.headerKeys)
      ? (redacted.settings.headerKeys as string[])
      : []
    const endpoint = formatEndpoint(redacted.settings, resolvedTransport.transport)

    if (existing && existing.kind !== 'mcp') {
      entries.push({
        view: {
          sourceKey,
          id: validated.id,
          name: validated.name,
          transport: resolvedTransport.transport,
          ...(resolvedTransport.normalizedFrom
            ? { normalizedFrom: resolvedTransport.normalizedFrom }
            : {}),
          endpoint,
          envKeys,
          headerKeys,
          conflict: true,
          existingKind: existing.kind,
          action: 'error',
          status: 'error',
          notices,
          error: `integration ID "${validated.id}" is already used by a ${existing.kind} integration`,
        },
      })
      continue
    }

    const action: McpJsonImportEntryAction = conflict
      ? conflictMode === 'overwrite'
        ? 'overwrite'
        : 'skip'
      : 'create'

    entries.push({
      config: validated,
      view: {
        sourceKey,
        id: validated.id,
        name: validated.name,
        transport: resolvedTransport.transport,
        ...(resolvedTransport.normalizedFrom
          ? { normalizedFrom: resolvedTransport.normalizedFrom }
          : {}),
        endpoint,
        envKeys,
        headerKeys,
        conflict,
        ...(existingKind ? { existingKind } : {}),
        action,
        status: 'preview',
        notices,
      },
    })
  }

  const summary: McpJsonImportSummary = {
    total: entries.length,
    valid: 0,
    invalid: 0,
    conflicts: 0,
    toCreate: 0,
    toOverwrite: 0,
    toSkip: 0,
    imported: 0,
    overwritten: 0,
    skipped: 0,
    failed: 0,
  }

  for (const entry of entries) {
    if (entry.view.conflict) summary.conflicts++
    if (entry.view.action === 'error') {
      summary.invalid++
    } else {
      summary.valid++
      if (entry.view.action === 'create') summary.toCreate++
      else if (entry.view.action === 'overwrite') summary.toOverwrite++
      else if (entry.view.action === 'skip') summary.toSkip++
    }
  }

  return {
    ok: true,
    conflictMode,
    valid: summary.invalid === 0,
    summary,
    entries,
  }
}
