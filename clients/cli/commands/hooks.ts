// `superagent hooks [list|save|delete|runs|logs|retry]`:
// manages Hub lifecycle hooks and inspects or retries hook runs via /api/v1/hooks*.
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { parse as parseYaml } from 'yaml'
import { expandHome } from '../../../src/config/path.ts'
import type { HookConfig, HookRunView } from '../../../src/protocol/hooks.ts'
import { type Client, UsageError } from '../client.ts'
import { confirmAction } from '../confirm.ts'
import { duration, line, normalizePlanRef, print } from '../format.ts'
import type { Opts } from '../options.ts'
import { parsePluginTimeoutMs } from './plugin.ts'

function loadHookFile(rawPath: string): Record<string, unknown> {
  const filePath = resolve(expandHome(rawPath))
  let content: string
  try {
    content = readFileSync(filePath, 'utf8')
  } catch (e) {
    throw new UsageError(
      `cannot read hook file "${rawPath}": ${e instanceof Error ? e.message : String(e)}`,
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
    throw new UsageError(`hook file "${rawPath}" must contain a YAML/JSON object`)
  }
  return parsed as Record<string, unknown>
}

function parsePositiveInt(raw: string, flagName: string): number {
  const n = Number(raw.trim())
  if (!Number.isInteger(n) || n <= 0) {
    throw new UsageError(`invalid --${flagName} "${raw}" (expected positive integer)`)
  }
  return n
}

export async function hooks(api: Client, o: Opts, rest: string[] = []): Promise<number> {
  const [sub, arg, ...extra] = rest

  if (!sub || sub === 'list') {
    if (arg !== undefined) {
      throw new UsageError('superagent hooks [list] [--project <name>] [--json]')
    }
    const res = await api.call<{ hooks: HookConfig[]; configurable: boolean }>(
      'hooks',
      o.project ? { project: o.project.trim() } : {},
    )
    if (o.json) return print(res)
    const items = res.hooks ?? []
    if (items.length === 0) {
      console.log(`No hooks configured on ${api.c.hub}.`)
      return 0
    }
    for (const h of items) {
      console.log(
        line([h.id, h.enabled ? 'enabled' : 'disabled', h.scope], {
          name: h.name && h.name !== h.id ? h.name : undefined,
          on: h.on.join(','),
          project: h.project,
          priority: h.priority,
          visibility: h.visibility,
          cmd: h.action.command,
        }),
      )
    }
    return 0
  }

  if (sub === 'save') {
    if (extra.length > 0) {
      throw new UsageError(
        'superagent hooks save [<id>] [--file <path>] [--name <name>] [--scope <global|project>] [--project <name>] [--on <events>] [--command <cmd>] [--cwd <dir>] [--timeout <dur>] [--priority <n>] [--visibility <silent|summary|on_failure>] [--enabled|--disabled] [--rename-from <id>] [--json]',
      )
    }
    if (o.enabled && o.disabled) {
      throw new UsageError('--enabled and --disabled cannot be used together')
    }
    const filePath = o.file?.[0]
    const base = filePath ? loadHookFile(filePath) : {}
    const id = arg?.trim() || (typeof base.id === 'string' ? base.id.trim() : '')
    if (!id) {
      throw new UsageError('hooks save requires a hook <id> (or id in --file)')
    }
    const baseAction =
      base.action && typeof base.action === 'object' && !Array.isArray(base.action)
        ? (base.action as Record<string, unknown>)
        : {}

    const name =
      o.name?.trim() || (typeof base.name === 'string' && base.name.trim() ? base.name.trim() : id)
    const scope =
      o.scope?.trim() ||
      (typeof base.scope === 'string' && base.scope.trim()
        ? base.scope.trim()
        : o.project
          ? 'project'
          : 'global')
    const on =
      o.on !== undefined
        ? o.on
            .split(',')
            .map((s) => s.trim())
            .filter(Boolean)
        : Array.isArray(base.on)
          ? base.on
          : []
    const command =
      o.command !== undefined
        ? o.command.trim()
        : typeof baseAction.command === 'string'
          ? baseAction.command.trim()
          : typeof base.command === 'string'
            ? base.command.trim()
            : ''
    if (!command) {
      throw new UsageError('hooks save requires --command <cmd> (or action.command in --file)')
    }

    const action: Record<string, unknown> = {
      ...baseAction,
      type: 'command',
      command,
      ...(o.cwd !== undefined ? { cwd: o.cwd.trim() } : {}),
      ...(o.timeout !== undefined ? { timeoutMs: parsePluginTimeoutMs(o.timeout) } : {}),
    }

    const hookPayload: Record<string, unknown> = {
      ...base,
      id,
      name,
      scope,
      on,
      action,
    }
    if (o.enabled) hookPayload.enabled = true
    else if (o.disabled) hookPayload.enabled = false
    if (o.project !== undefined) hookPayload.project = o.project.trim()
    if (o.priority !== undefined) {
      const p = Number(o.priority.trim())
      if (!Number.isInteger(p)) {
        throw new UsageError(`invalid --priority "${o.priority}" (expected integer)`)
      }
      hookPayload.priority = p
    }
    if (o.visibility !== undefined) hookPayload.visibility = o.visibility.trim()

    const renameFrom = o['rename-from']?.trim() || undefined
    const res = await api.call<{ hooks: HookConfig[]; configurable: boolean }>('hooks/save', {
      hook: hookPayload,
      ...(renameFrom ? { renameFrom } : {}),
    })
    if (o.json) return print(res)
    console.log(`saved hook ${id} on ${api.c.hub} (${res.hooks.length} total)`)
    return 0
  }

  if (sub === 'delete') {
    if (!arg || extra.length > 0) {
      throw new UsageError('superagent hooks delete <id> [--yes] [--json]')
    }
    const confirmed = await confirmAction({
      yes: o.yes,
      json: o.json,
      prompt: `Delete hook "${arg}" permanently?`,
      nonInteractiveMessage: `Refusing to delete hook "${arg}" without confirmation; re-run with --yes to proceed.`,
      jsonData: { hook: arg },
    })
    if (!confirmed) return 1
    const res = await api.call<{ hooks: HookConfig[]; configurable: boolean }>('hooks/delete', {
      id: arg,
    })
    if (o.json) return print(res)
    console.log(`deleted hook ${arg} on ${api.c.hub} (${res.hooks.length} remaining)`)
    return 0
  }

  if (sub === 'runs') {
    if (arg !== undefined) {
      throw new UsageError(
        'superagent hooks runs [--plan <id>] [--hook <id>] [--project <id>] [--status <status>] [--limit <n>] [--json]',
      )
    }
    let planId: number | undefined
    if (o.plan !== undefined) {
      const normalized = normalizePlanRef(o.plan)
      if (typeof normalized !== 'number' || !Number.isInteger(normalized) || normalized <= 0) {
        throw new UsageError(`invalid --plan "${o.plan}" (expected positive plan ID like 1 or P-1)`)
      }
      planId = normalized
    }
    const limit = o.limit !== undefined ? parsePositiveInt(o.limit, 'limit') : undefined
    const res = await api.call<{ runs: HookRunView[] }>('hooks/runs', {
      ...(planId !== undefined ? { planId } : {}),
      ...(o.hook ? { hookId: o.hook.trim() } : {}),
      ...(o.project ? { projectId: o.project.trim() } : {}),
      ...(o.status ? { status: o.status.trim() } : {}),
      ...(limit !== undefined ? { limit } : {}),
    })
    if (o.json) return print(res)
    const runs = res.runs ?? []
    if (runs.length === 0) {
      console.log(`No hook runs found on ${api.c.hub}.`)
      return 0
    }
    for (const r of runs) {
      console.log(
        line([r.id, r.status, r.hookId, r.event], {
          plan: r.planSlug ?? (r.planId !== undefined ? `P-${r.planId}` : undefined),
          exit: r.exitCode,
          duration: r.durationMs !== undefined ? duration(r.durationMs) : undefined,
          summary: r.summary,
          error: r.error,
        }),
      )
    }
    return 0
  }

  if (sub === 'logs') {
    if (!arg || extra.length > 0) {
      throw new UsageError('superagent hooks logs <runId> [--tail <bytes>] [--json]')
    }
    const tailBytes = o.tail !== undefined ? parsePositiveInt(o.tail, 'tail') : undefined
    const res = await api.call<{
      runId: string
      logPath?: string
      content: string
      truncated: boolean
    }>('hooks/run-log', {
      runId: arg,
      ...(tailBytes !== undefined ? { tailBytes } : {}),
    })
    if (o.json) return print(res)
    if (!res.content) {
      console.log(`no logs for hook run ${res.runId} on ${api.c.hub}`)
    } else {
      process.stdout.write(res.content)
    }
    return 0
  }

  if (sub === 'retry') {
    if (!arg || extra.length > 0) {
      throw new UsageError('superagent hooks retry <runId> [--json]')
    }
    const res = await api.call<{ run: HookRunView }>('hooks/retry', { runId: arg })
    if (o.json) return print(res)
    console.log(`retried hook run ${arg} -> ${res.run.id} (${res.run.status}) on ${api.c.hub}`)
    return 0
  }

  throw new UsageError('superagent hooks <list|save|delete|runs|logs|retry> [options]')
}
