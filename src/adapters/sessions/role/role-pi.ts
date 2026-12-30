// PiRoleSessions: per-(role, Ticket) durable conversations on pi-durable (§8.2).
// Each (role, Ticket) gets its own SQLite storage under `<dir>/<role>-<ticketId>/session.sqlite`
// so untrusted text from one Ticket never leaks into another Ticket's role context.
import { existsSync, mkdirSync, readdirSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import type { Models } from '@earendil-works/pi-ai/models'
import type { HarnessSettings } from '@earendil-works/pi-durable'
import type { RoleConfig } from '../../../config/defaults.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../../hub/orchestration/roles.ts'
import type { LiveSessionContextMetrics } from '../../../protocol/context.ts'
import { PiSessionPool, type PiModelTarget } from '../shared/pi-host.ts'
import { roleExtension } from './role-tools.ts'

export function cardRequestId(card: RoleCard): string {
  switch (card.kind) {
    case 'dispatch':
      return `dispatch:${card.ticketId}:${card.role}`
    case 'recovery':
      return `recovery:${card.ticketId}:${card.role}:${card.recoveredAt}`
    case 'followup':
      return `followup:${card.ticketId}:${card.inputIds.join(',')}`
    case 'worker_report':
      return `worker_report:${card.role}:${card.reportId}:${card.review?.status ?? ''}`
    case 'review_request':
      return `review_request:${card.ticketId}:${card.authorReportId}:${card.round}`
  }
}

function roleModelTarget(role: RoleConfig): PiModelTarget {
  return {
    provider: role.model.provider.name,
    modelId: role.model.modelId,
    ...(role.thinkingLevel ? { thinkingLevel: role.thinkingLevel } : {}),
  }
}

export class PiRoleSessions implements RoleSessions {
  private dir: string
  private roles: Map<string, RoleConfig>
  private cwd: string
  private workRoot: string | undefined
  private reviewRole: string
  private onReport: (report: unknown) => void
  private engine: RoleEngine | undefined
  private cancelledTickets = new Set<string>()
  private sessionGeneration = new Map<string, number>()
  private readonly pool: PiSessionPool<{ roleName: string }>

  constructor(opts: {
    dir: string
    roles: RoleConfig[]
    models: Models
    cwd: string
    workRoot?: string
    reviewRole?: string
    settings?: HarnessSettings
    onReport?: (report: unknown) => void
  }) {
    this.dir = opts.dir
    this.roles = new Map(opts.roles.map((r) => [r.name, r]))
    this.cwd = opts.cwd
    this.workRoot = opts.workRoot
    this.reviewRole = opts.reviewRole ?? 'reviewer'
    this.onReport = opts.onReport ?? (() => {})
    this.pool = new PiSessionPool({
      dir: opts.dir,
      models: opts.models,
      settings: opts.settings,
      onReport: this.onReport,
      notOpenError: 'role sessions not open',
      getMcpServerIds: (entry) => this.roles.get(entry.meta.roleName)?.mcpServers ?? [],
    })
  }

  bind(engine: RoleEngine) {
    this.engine = engine
    this.pool.bindMcpBridge(() => engine.mcpBridge?.())
  }

  updateRoles(roles: RoleConfig[]) {
    this.roles = new Map(roles.map((r) => [r.name, r]))
    this.pool.syncAllModels(
      (entry) => {
        const role = this.roles.get(entry.meta.roleName)
        return role ? roleModelTarget(role) : undefined
      },
      (entry, error) => {
        this.onReport({
          kind: 'role_session_reconfigure_error',
          sessionKey: entry.key,
          role: entry.meta.roleName,
          error,
        })
      },
    )
    void this.pool.refreshAllMcpTools()
  }

  async open(): Promise<void> {
    await this.pool.open()
  }

  private async ensureSession(roleName: string, ticketId: string) {
    this.pool.assertOpen()
    if (!this.engine) throw new Error('role sessions not bound to an engine')
    const engine = this.engine
    const key = `${roleName}-${ticketId}`
    const role = this.roles.get(roleName)

    return this.pool.ensureSession({
      key,
      cachedModel: role ? roleModelTarget(role) : undefined,
      create: (prefixFreezer) => {
        if (!role) throw new Error(`unknown role ${roleName}`)
        const isReviewer = roleName === this.reviewRole
        const ticketMode = engine.ticketMode?.(ticketId) ?? 'work'
        let sessionCwd = this.cwd
        if ((role.collaboration === 'solo' && !isReviewer) || ticketMode === 'plan') {
          const ws = engine.ticketWorkspace?.(ticketId)
          if (ws?.localPath) {
            sessionCwd = ws.localPath
          } else {
            sessionCwd = join(
              this.workRoot ?? join(this.dir, 'workspaces'),
              ws?.shortName || ticketId,
            )
            mkdirSync(sessionCwd, { recursive: true })
          }
        }
        return {
          meta: { roleName },
          cwd: sessionCwd,
          model: roleModelTarget(role),
          extension: roleExtension(() => this.roles.get(roleName) ?? role, ticketId, engine, {
            isReviewer,
            mode: ticketMode,
            prefixFreezer,
          }),
          mcp: {
            serverIds: role.mcpServers ?? [],
            isReadOnly: () => isReviewer || engine.ticketMode?.(ticketId) === 'plan',
          },
        }
      },
    })
  }

  async submitCard(card: RoleCard): Promise<string> {
    this.cancelledTickets.delete(card.ticketId)
    const entry = await this.ensureSession(card.role, card.ticketId)
    const sessionKey = entry.key
    const gen = this.sessionGeneration.get(sessionKey) ?? 0
    const sub = await this.pool.submitTurn(entry, {
      content: JSON.stringify(card),
      requestId: cardRequestId(card),
      entry: { kind: `sa.${card.kind}`, data: card },
      readConfirmedMemories: () => this.engine?.confirmedMemorySection?.(card.ticketId, card.role),
      watch: {
        isCancelled: () =>
          this.cancelledTickets.has(card.ticketId) ||
          (this.sessionGeneration.get(sessionKey) ?? 0) !== gen,
        onStart: () => this.engine?.sessionStarted?.(card.ticketId, card.role, card),
        onFailed: (reason, detail) =>
          this.engine?.sessionFailed?.(card.ticketId, card.role, {
            card,
            reason,
            ...(detail ? { detail } : {}),
          }),
        onIdle: () => this.engine?.sessionEnded?.(card.ticketId, card.role, card),
        onCallbackError: (error) =>
          this.onReport({
            kind: 'role_session_callback_error',
            ticketId: card.ticketId,
            role: card.role,
            error,
          }),
      },
    })
    return String(sub.id)
  }

  async send(card: RoleCard): Promise<void> {
    await this.submitCard(card)
  }

  async inspectContext(
    roleName: string,
    ticketId: string,
  ): Promise<LiveSessionContextMetrics | undefined> {
    return this.pool.inspectContext(`${roleName}-${ticketId}`)
  }

  async cancel(ticketId: string): Promise<void> {
    this.cancelledTickets.add(ticketId)
    const suffix = `-${ticketId}`
    await this.pool.evictMatching((entry) => entry.key.endsWith(suffix), {
      onEvict: (entry) => {
        this.sessionGeneration.set(entry.key, (this.sessionGeneration.get(entry.key) ?? 0) + 1)
      },
      onError: (entry, error) => {
        this.onReport({ kind: 'role_session_cancel_error', ticketId, sessionKey: entry.key, error })
      },
    })
  }

  async reset(ticketId: string, roleName?: string): Promise<void> {
    const suffix = `-${ticketId}`
    const keys = new Set<string>()
    if (roleName) {
      keys.add(`${roleName}-${ticketId}`)
    } else {
      for (const key of this.pool.keys()) {
        if (key.endsWith(suffix)) keys.add(key)
      }
      if (existsSync(this.dir)) {
        for (const name of readdirSync(this.dir)) {
          if (name.endsWith(suffix)) keys.add(name)
        }
      }
    }
    for (const key of keys) {
      this.sessionGeneration.set(key, (this.sessionGeneration.get(key) ?? 0) + 1)
      this.pool.clearWatcherKey(key)
    }
    await this.pool.evictMatching((entry) => keys.has(entry.key), {
      onError: (entry, error) => {
        this.onReport({ kind: 'role_session_reset_error', ticketId, sessionKey: entry.key, error })
      },
    })
    for (const key of keys) {
      rmSync(join(this.dir, key), { recursive: true, force: true })
    }
  }

  async close(): Promise<void> {
    this.cancelledTickets.clear()
    await this.pool.close()
  }
}
