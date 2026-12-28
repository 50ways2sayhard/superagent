// Shared MCP session bridge, external watch, scheduled wakeup, and MCP access
// proposal helpers used by both plan sessions and role sessions.
import {
  DEFAULT_MCP_DISCOVERY_CONCURRENCY,
  mapWithConcurrency,
  type McpAccessMode,
  type McpSessionBridge,
  type SessionTarget,
} from '../../domain/integration.ts'
import type { Ctx } from '../engine/context.ts'
import { tx } from '../store/db.ts'
import {
  cancelExternalWatchById,
  cancelPendingWakeupByKey,
  createExternalWatch,
  getExternalWatchById,
  listExternalWatches,
  listScheduledWakeups,
  scheduleWakeupInTx,
  type WatchCondition,
  type WatchTriggerMode,
} from './notices.ts'

export interface SessionBridgeOwner {
  ownerKind: 'plan' | 'ticket'
  ownerId: string
  target: SessionTarget
  createdBy: string
  notFoundTarget: string
  notifyChange: { kind: 'watches'; planId: number } | { kind: 'watches'; ticketId: string }
}

export interface SessionMutationOptions {
  onMutated?: () => void
}

export interface RequestSessionMcpAccessArgs {
  integrationId: string
  reason: string
  enableServer?: boolean
  accessMode?: McpAccessMode
  grantToRole?: string
}

export interface RequestSessionMcpAccessOptions extends SessionMutationOptions {
  triggerId: (integrationId: string, now: number) => string
  actor: string
  summary: (integrationName: string) => string
  grantToRole?: string
  payload?: Record<string, unknown>
  planId?: number
  sourceTicketId?: string
}

export interface WatchSessionExternalArgs {
  integrationId: string
  mode: 'mcp_poll' | 'webhook'
  label: string
  tool?: string
  arguments?: Record<string, unknown>
  extractPath?: string
  condition?: WatchCondition
  expected?: string
  artifactRef?: string
  threadId?: string
  events?: string[]
  triggerMode?: WatchTriggerMode
  intervalSec?: number
}

export interface ScheduleSessionWakeupArgs {
  key: string
  about: string
  afterSeconds?: number
  at?: string
}

export function createMcpSessionBridge(c: Pick<Ctx, 'integrations'>): McpSessionBridge | undefined {
  const mgr = c.integrations
  if (!mgr) return undefined
  return {
    servers(roleMcpIds) {
      const set = new Set(roleMcpIds ?? [])
      return mgr
        .list()
        .filter((i) => i.kind === 'mcp')
        .map((i) => ({
          id: i.id,
          name: i.name,
          enabled: i.enabled,
          accessMode: (i.settings.accessMode === 'read_write'
            ? 'read_write'
            : 'read_only') as McpAccessMode,
          granted: set.has(i.id),
          toolCount: i.status.discoveredTools?.length ?? 0,
          state: i.status.state,
        }))
    },
    async toolsForServers(serverIds) {
      const seen = new Set<string>()
      const targets: Array<{
        serverId: string
        view: NonNullable<ReturnType<typeof mgr.get>>
      }> = []
      for (const sid of serverIds) {
        if (seen.has(sid)) continue
        seen.add(sid)
        const view = mgr.get(sid)
        if (!view || view.kind !== 'mcp' || !view.enabled) continue
        targets.push({ serverId: sid, view })
      }
      if (targets.length === 0) return []
      const settled = await mapWithConcurrency(
        targets,
        DEFAULT_MCP_DISCOVERY_CONCURRENCY,
        async ({ serverId, view }) => {
          try {
            const tools = await mgr.listMcpTools(serverId)
            return {
              serverId,
              serverName: view.name,
              accessMode: (view.settings.accessMode === 'read_write'
                ? 'read_write'
                : 'read_only') as McpAccessMode,
              tools,
            }
          } catch {
            // Skip unreachable MCP servers without breaking session creation.
            return null
          }
        },
      )
      return settled.filter((entry): entry is NonNullable<typeof entry> => entry !== null)
    },
    callTool(serverId, toolName, args, opts) {
      return mgr.callMcpTool(serverId, toolName, args, opts)
    },
    subscribeChanged(fn) {
      return mgr.subscribeChanged(fn)
    },
  }
}

export function requestSessionMcpAccess(
  c: Ctx,
  args: RequestSessionMcpAccessArgs,
  opts: RequestSessionMcpAccessOptions,
): { ok: true; proposalId: string; status: 'pending' } | { ok: false; error: string } {
  const id = args.integrationId.trim().toLowerCase()
  const existing = c.integrations?.get(id)
  if (!existing) {
    return {
      ok: false,
      error: `integration "${id}" not found; ask user to configure it in Settings -> Integrations`,
    }
  }
  if (!c.hooks?.createAgentProposal)
    return { ok: false, error: 'proposal gate unavailable on this hub' }
  const grantToRole = args.grantToRole?.trim() || opts.grantToRole
  const items: { field: string; before?: string; after?: string }[] = [
    { field: 'integration', after: `${existing.name} (${id})` },
  ]
  if (args.enableServer)
    items.push({ field: 'enabled', before: String(existing.enabled), after: 'true' })
  if (args.accessMode) {
    items.push({
      field: 'accessMode',
      before: String(existing.settings.accessMode ?? 'read_only'),
      after: args.accessMode,
    })
  }
  if (grantToRole) items.push({ field: 'grantToRole', after: `@${grantToRole}` })
  const created = c.hooks.createAgentProposal(c, {
    triggerId: opts.triggerId(id, c.now()),
    actor: opts.actor,
    domain: 'integrations',
    action: 'grant_access',
    riskLevel: 'L2',
    summary: opts.summary(existing.name),
    diff: { items, warnings: [args.reason.trim().slice(0, 300)] },
    payload: {
      integrationId: id,
      ...opts.payload,
      ...(args.enableServer ? { enableServer: true } : {}),
      ...(args.accessMode ? { accessMode: args.accessMode } : {}),
      ...(grantToRole ? { grantToRole } : {}),
    },
    ...(opts.planId !== undefined ? { planId: opts.planId } : {}),
    ...(opts.sourceTicketId !== undefined ? { sourceTicketId: opts.sourceTicketId } : {}),
  })
  if (!created) return { ok: false, error: 'failed to create approval proposal' }
  opts.onMutated?.()
  return { ok: true, proposalId: created.proposalId, status: 'pending' }
}

export function watchSessionExternal(
  c: Ctx,
  owner: Pick<SessionBridgeOwner, 'ownerKind' | 'ownerId' | 'target' | 'createdBy'>,
  args: WatchSessionExternalArgs,
  opts?: SessionMutationOptions,
): { ok: true; watchId: string; mode: string } | { ok: false; error: string } {
  const spec =
    args.mode === 'mcp_poll'
      ? {
          tool: String(args.tool ?? '').trim(),
          arguments: args.arguments ?? {},
          ...(args.extractPath?.trim() ? { extractPath: args.extractPath.trim() } : {}),
          condition: (args.condition ?? 'changed') as WatchCondition,
          ...(args.expected !== undefined ? { expected: String(args.expected) } : {}),
        }
      : {
          ...(args.artifactRef?.trim() ? { artifactRef: args.artifactRef.trim() } : {}),
          ...(args.threadId?.trim() ? { threadId: args.threadId.trim() } : {}),
          ...(args.events?.length ? { events: args.events } : {}),
        }
  if (args.mode === 'mcp_poll' && !(spec as { tool?: string }).tool) {
    return { ok: false, error: 'mcp_poll watch requires `tool`' }
  }
  const res = createExternalWatch(c, {
    ownerKind: owner.ownerKind,
    ownerId: owner.ownerId,
    target: owner.target,
    integrationId: args.integrationId,
    mode: args.mode,
    label: args.label,
    spec,
    triggerMode: args.triggerMode ?? 'once',
    intervalSec: args.intervalSec ?? 60,
    createdBy: owner.createdBy,
  })
  if (!res.ok) return res
  opts?.onMutated?.()
  return { ok: true, watchId: res.watch.id, mode: res.watch.mode }
}

export function unwatchSessionExternal(
  c: Ctx,
  owner: Pick<SessionBridgeOwner, 'ownerKind' | 'ownerId' | 'notFoundTarget' | 'notifyChange'>,
  args: { watchId: string },
): { ok: true; cancelled: boolean } | { ok: false; error: string } {
  const existing = getExternalWatchById(c.db, args.watchId)
  if (!existing || existing.ownerKind !== owner.ownerKind || existing.ownerId !== owner.ownerId) {
    return { ok: false, error: `watch ${args.watchId} not found on ${owner.notFoundTarget}` }
  }
  const cancelled = tx(c.db, () => cancelExternalWatchById(c.db, args.watchId))
  c.notifyChange?.(owner.notifyChange)
  return { ok: true, cancelled }
}

export function listSessionWatches(
  c: Ctx,
  owner: Pick<SessionBridgeOwner, 'ownerKind' | 'ownerId'>,
): { watches: unknown[]; wakeups: unknown[] } {
  return {
    watches: listExternalWatches(c.db, {
      ownerKind: owner.ownerKind,
      ownerId: owner.ownerId,
      status: 'active',
    }),
    wakeups: listScheduledWakeups(c.db, {
      ownerKind: owner.ownerKind,
      ownerId: owner.ownerId,
      status: 'pending',
    }),
  }
}

export function scheduleSessionWakeup(
  c: Ctx,
  owner: Pick<SessionBridgeOwner, 'ownerKind' | 'ownerId' | 'notifyChange'>,
  args: ScheduleSessionWakeupArgs,
  opts?: SessionMutationOptions,
): { ok: true; wakeupId: string; wakeAt: number } | { ok: false; error: string } {
  const res = tx(c.db, () =>
    scheduleWakeupInTx(c.db, c.now(), {
      ownerKind: owner.ownerKind,
      ownerId: owner.ownerId,
      key: args.key,
      about: args.about,
      afterSeconds: args.afterSeconds,
      at: args.at,
    }),
  )
  if (!res.ok) return res
  opts?.onMutated?.()
  c.notifyChange?.(owner.notifyChange)
  return { ok: true, wakeupId: res.wakeup.id, wakeAt: res.wakeup.wakeAt }
}

export function cancelSessionWakeup(
  c: Ctx,
  owner: Pick<SessionBridgeOwner, 'ownerKind' | 'ownerId' | 'notifyChange'>,
  args: { key: string },
): { ok: true; cancelled: boolean } | { ok: false; error: string } {
  const count = tx(c.db, () =>
    cancelPendingWakeupByKey(c.db, owner.ownerKind, owner.ownerId, args.key.trim()),
  )
  c.notifyChange?.(owner.notifyChange)
  return { ok: true, cancelled: count > 0 }
}
