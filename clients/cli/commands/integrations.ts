// `superagent integrations [list|save|delete|test|sync|auth]`:
// manages Hub integrations (plugins and external MCP servers) via /api/v1/integrations*.
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { parse as parseYaml } from 'yaml'
import { expandHome } from '../../../src/config/path.ts'
import { type Client, UsageError } from '../client.ts'
import { confirmAction } from '../confirm.ts'
import { line, print } from '../format.ts'
import type { Opts } from '../options.ts'
import { runIntegrationAuth } from './plugin.ts'

interface CliIntegrationView {
  id: string
  kind: string
  name: string
  enabled: boolean
  status: {
    state: string
    detail?: string
    lastError?: string
    pluginMeta?: { sourceName?: string }
  }
}

interface CliIntegrationTestResult {
  ok: boolean
  summary: string
  tools?: unknown[]
  callbackUrl?: string
  details?: Record<string, unknown>
}

function loadObjectFile(rawPath: string, label: string): Record<string, unknown> {
  const filePath = resolve(expandHome(rawPath))
  let content: string
  try {
    content = readFileSync(filePath, 'utf8')
  } catch (e) {
    throw new UsageError(
      `cannot read ${label} file "${rawPath}": ${e instanceof Error ? e.message : String(e)}`,
    )
  }
  let parsed: unknown
  try {
    parsed = parseYaml(content)
  } catch (e) {
    throw new UsageError(
      `invalid YAML/JSON in "${rawPath}": ${e instanceof Error ? e.message : String(e)}`,
    )
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new UsageError(`${label} file "${rawPath}" must contain a YAML/JSON object`)
  }
  return parsed as Record<string, unknown>
}

function parseJsonObjectFlag(raw: string, flagName: string): Record<string, unknown> {
  let parsed: unknown
  try {
    parsed = JSON.parse(raw)
  } catch (e) {
    throw new UsageError(
      `invalid JSON for --${flagName}: ${e instanceof Error ? e.message : String(e)}`,
    )
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new UsageError(`--${flagName} must be a JSON object`)
  }
  return parsed as Record<string, unknown>
}

function parseCsvList(raw: string | undefined): string[] | undefined {
  if (raw === undefined) return undefined
  const out = raw
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean)
  return out.length > 0 ? out : undefined
}

export async function integrations(api: Client, o: Opts, rest: string[] = []): Promise<number> {
  const [sub, arg, ...extra] = rest

  if (!sub || sub === 'list') {
    if (arg !== undefined) throw new UsageError('superagent integrations [list] [--json]')
    const res = await api.call<{
      integrations: CliIntegrationView[]
      drivers: unknown[]
      plugins: unknown[]
      configurable: boolean
    }>('integrations')
    if (o.json) return print(res)
    const items = res.integrations ?? []
    if (items.length === 0) {
      console.log(`No integrations configured on ${api.c.hub}.`)
      return 0
    }
    for (const item of items) {
      console.log(
        line([item.id, item.kind, item.enabled ? item.status.state : 'disabled'], {
          name: item.name && item.name !== item.id ? item.name : undefined,
          source: item.status.pluginMeta?.sourceName,
          detail: item.status.detail,
          error: item.status.lastError,
        }),
      )
    }
    return 0
  }

  if (sub === 'save') {
    if (extra.length > 0) {
      throw new UsageError(
        'superagent integrations save [<id>] [--file <path>] [--kind <plugin|mcp>] [--name <name>] [--settings <json>] [--enabled|--disabled] [--rename-from <id>] [--clear-secrets <k1,k2>] [--json]',
      )
    }
    if (o.enabled && o.disabled) {
      throw new UsageError('--enabled and --disabled cannot be used together')
    }
    const filePath = o.file?.[0]
    const base = filePath ? loadObjectFile(filePath, 'integration') : {}
    const id = arg?.trim() || (typeof base.id === 'string' ? base.id.trim() : '')
    if (!id) {
      throw new UsageError('integrations save requires an integration <id> (or id in --file)')
    }
    const kind = o.kind?.trim() || (typeof base.kind === 'string' ? base.kind.trim() : '')
    if (!kind) {
      throw new UsageError('integrations save requires --kind <plugin|mcp> (or kind in --file)')
    }
    const name =
      o.name?.trim() || (typeof base.name === 'string' && base.name.trim() ? base.name.trim() : id)
    const enabled = o.enabled
      ? true
      : o.disabled
        ? false
        : typeof base.enabled === 'boolean'
          ? base.enabled
          : true
    const settings =
      o.settings !== undefined
        ? parseJsonObjectFlag(o.settings, 'settings')
        : base.settings && typeof base.settings === 'object' && !Array.isArray(base.settings)
          ? (base.settings as Record<string, unknown>)
          : {}
    const clearSecrets = parseCsvList(o['clear-secrets'])
    const renameFrom = o['rename-from']?.trim() || undefined

    const res = await api.call<{
      integration: CliIntegrationView
      integrations: CliIntegrationView[]
    }>('integrations/save', {
      integration: { id, kind, name, enabled, settings },
      ...(renameFrom ? { renameFrom } : {}),
      ...(clearSecrets ? { clearSecrets } : {}),
    })
    if (o.json) return print(res)
    console.log(
      `saved integration ${res.integration.id} (${res.integration.kind}, ${res.integration.enabled ? 'enabled' : 'disabled'}) on ${api.c.hub}`,
    )
    return 0
  }

  if (sub === 'delete') {
    if (!arg || extra.length > 0) {
      throw new UsageError('superagent integrations delete <id> [--force] [--yes] [--json]')
    }
    const confirmed = await confirmAction({
      yes: o.yes,
      json: o.json,
      prompt: o.force
        ? `Force-delete integration "${arg}" permanently (even if active watches reference it)?`
        : `Delete integration "${arg}" permanently?`,
      nonInteractiveMessage: `Refusing to delete integration "${arg}" without confirmation; re-run with --yes to proceed.`,
      jsonData: {
        integration: arg,
        ...(o.force ? { force: true } : {}),
      },
    })
    if (!confirmed) return 1
    const res = await api.call<{
      ok: boolean
      deleted: string
      integrations: CliIntegrationView[]
    }>('integrations/delete', {
      id: arg,
      ...(o.force ? { force: true } : {}),
    })
    if (o.json) return print(res)
    console.log(`deleted integration ${res.deleted} on ${api.c.hub}`)
    return 0
  }

  if (sub === 'test') {
    if (extra.length > 0) {
      throw new UsageError(
        'superagent integrations test [<id>] [--file <path>] [--clear-secrets <k1,k2>] [--json]',
      )
    }
    const filePath = o.file?.[0]
    const config = filePath ? loadObjectFile(filePath, 'integration') : undefined
    const id = arg?.trim() || undefined
    if (!id && !config) {
      throw new UsageError('integrations test requires <id> or --file <path>')
    }
    const clearSecrets = parseCsvList(o['clear-secrets'])
    const res = await api.call<CliIntegrationTestResult>('integrations/test', {
      ...(id ? { id } : {}),
      ...(config ? { integration: config } : {}),
      ...(clearSecrets ? { clearSecrets } : {}),
    })
    if (o.json) {
      print(res)
      return res.ok ? 0 : 1
    }
    const label = id ?? (typeof config?.id === 'string' ? config.id : 'integration')
    const out = res.ok ? console.log : console.error
    out(`${res.ok ? 'PASS' : 'FAIL'} ${label} on ${api.c.hub}: ${res.summary}`)
    return res.ok ? 0 : 1
  }

  if (sub === 'sync') {
    if (extra.length > 0) {
      throw new UsageError('superagent integrations sync [<id>] [--json]')
    }
    const id = arg?.trim() || undefined
    const res = await api.call<{
      ok: boolean
      refreshed: string[]
      errors: Record<string, string>
      watches: { checked: number; triggered: number; errors: number }
    }>('integrations/sync', id ? { id } : {})
    if (o.json) {
      print(res)
      return res.ok ? 0 : 1
    }
    console.log(
      `synced integrations on ${api.c.hub} (refreshed=${res.refreshed.length}, watches=${res.watches.checked} checked / ${res.watches.triggered} triggered / ${res.watches.errors} errors)`,
    )
    for (const [k, v] of Object.entries(res.errors ?? {})) {
      console.error(`  ${k}: ${v}`)
    }
    return res.ok ? 0 : 1
  }

  if (sub === 'auth') {
    if (!arg || extra.length > 0) {
      throw new UsageError(
        'superagent integrations auth <integrationId> [--mode <device_code|browser_redirect|external_cli>] [--session <sessionId>] [--logout] [--wait] [--timeout <dur>] [--json]',
      )
    }
    return runIntegrationAuth(api, arg, o, 'integrations auth')
  }

  throw new UsageError('superagent integrations <list|save|delete|test|sync|auth> [options]')
}
