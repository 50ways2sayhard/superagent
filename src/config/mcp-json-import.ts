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
  isValidIntegrationId,
  normalizeIntegrationId,
  redactIntegrationConfig,
  validateIntegrationConfig,
} from './integrations.ts'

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

function formatEndpoint(settings: Record<string, unknown>, transport: 'stdio' | 'http'): string {
  if (transport === 'stdio') {
    const command = typeof settings.command === 'string' ? settings.command.trim() : ''
    const args = Array.isArray(settings.args)
      ? settings.args.map((x) => String(x)).filter(Boolean)
      : []
    return [command, ...args].filter(Boolean).join(' ')
  }
  return typeof settings.url === 'string' ? settings.url.trim() : ''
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
  const rawType =
    typeof raw.type === 'string'
      ? raw.type.trim().toLowerCase()
      : typeof raw.transport === 'string'
        ? raw.transport.trim().toLowerCase()
        : ''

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

  const hasCommand = typeof raw.command === 'string' && raw.command.trim().length > 0
  const hasUrl = typeof raw.url === 'string' && raw.url.trim().length > 0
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
    root = { mcpServers: input.servers }
  } else {
    return { ok: false, error: 'json or mcpServers object is required' }
  }

  if (!isPlainObject(root)) {
    return { ok: false, error: 'JSON root must be an object' }
  }

  let serverMap: Record<string, unknown>
  if ('mcpServers' in root) {
    if (!isPlainObject(root.mcpServers)) {
      return { ok: false, error: 'mcpServers must be an object' }
    }
    serverMap = root.mcpServers
  } else {
    serverMap = root
  }

  if (Object.keys(serverMap).length === 0) {
    return { ok: false, error: 'No MCP servers found in JSON' }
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
    const normalizedId = normalizeIntegrationId(sourceKey)
    const notices: string[] = []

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
      typeof rawEntry.name === 'string' && rawEntry.name.trim()
        ? rawEntry.name.trim()
        : sourceKey.trim() || normalizedId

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

    const enabled =
      rawEntry.enabled !== undefined
        ? Boolean(rawEntry.enabled)
        : rawEntry.disabled === true
          ? false
          : true

    const accessMode =
      rawEntry.accessMode === undefined ||
      rawEntry.accessMode === null ||
      rawEntry.accessMode === ''
        ? 'read_only'
        : rawEntry.accessMode

    const timeoutMs =
      rawEntry.timeoutMs !== undefined
        ? rawEntry.timeoutMs
        : rawEntry.timeout !== undefined
          ? rawEntry.timeout
          : undefined

    const rawSettings: Record<string, unknown> = {
      transport: resolvedTransport.transport,
      accessMode,
      ...(timeoutMs !== undefined ? { timeoutMs } : {}),
      ...(rawEntry.allowedTools !== undefined ? { allowedTools: rawEntry.allowedTools } : {}),
      ...(rawEntry.blockedTools !== undefined ? { blockedTools: rawEntry.blockedTools } : {}),
    }

    if (resolvedTransport.transport === 'stdio') {
      rawSettings.command = rawEntry.command
      if (rawEntry.args !== undefined) rawSettings.args = rawEntry.args
      if (rawEntry.env !== undefined) rawSettings.env = rawEntry.env
    } else {
      rawSettings.url = rawEntry.url
      if (rawEntry.headers !== undefined) rawSettings.headers = rawEntry.headers
    }

    let validated: IntegrationConfig
    try {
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
          envKeys: isPlainObject(rawEntry.env)
            ? Object.keys(rawEntry.env)
                .map((k) => k.trim())
                .filter(Boolean)
            : [],
          headerKeys: isPlainObject(rawEntry.headers)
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
