// PiRoleSessions: per-(role, Ticket) durable conversations on pi-durable (§8.2).
// Each (role, Ticket) gets its own SQLite storage under `<dir>/<role>-<ticketId>/session.sqlite`
// so untrusted text from one Ticket never leaks into another Ticket's role context.
import { existsSync, mkdirSync, readdirSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import type { Models } from '@earendil-works/pi-ai/models'
import type { Conversation, Harness, HarnessSettings, Registry } from '@earendil-works/pi-durable'
import type { RoleConfig, ThinkingLevel } from '../../../config/defaults.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../../hub/orchestration/roles.ts'
import type { LiveSessionContextMetrics } from '../../../protocol/context.ts'
import {
  createMcpCodemodeBundle,
  createMcpToolsRefresher,
  type McpCodemodeBundle,
  type McpRefreshTarget,
} from '../shared/mcp-codemode.ts'
import { PrefixWindowFreezer } from '../shared/prefix-freeze.ts'
import {
  PI_BACKGROUND_CTX,
  SubmissionWatcher,
  inspectConversationContext,
  openPiConversation,
  syncModelConfig,
  type PiModelTarget,
} from '../shared/pi-host.ts'
import { roleExtension } from './role-tools.ts'

const ctx = PI_BACKGROUND_CTX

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
  private models: Models
  private cwd: string
  private workRoot: string | undefined
  private reviewRole: string
  private settings: HarnessSettings
  private onReport: (report: unknown) => void
  private engine: RoleEngine | undefined
  private opened = false
  private sessions = new Map<
    string,
    {
      roleName: string
      harness: Harness
      root: Conversation
      registry: Registry
      mcpBundle?: McpCodemodeBundle
      prefixFreezer: PrefixWindowFreezer
      thinkingLevel?: ThinkingLevel
    }
  >()
  private watcher = new SubmissionWatcher()
  private cancelledTickets = new Set<string>()
  private sessionGeneration = new Map<string, number>()
  private unsubMcp: (() => void) | undefined
  private readonly mcpRefresher: () => Promise<void>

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
    this.models = opts.models
    this.cwd = opts.cwd
    this.workRoot = opts.workRoot
    this.reviewRole = opts.reviewRole ?? 'reviewer'
    this.settings = opts.settings ?? {}
    this.onReport = opts.onReport ?? (() => {})
    this.mcpRefresher = createMcpToolsRefresher({
      getBridge: () => this.engine?.mcpBridge?.(),
      collectTargets: () => {
        const targets: McpRefreshTarget[] = []
        for (const [key, entry] of this.sessions.entries()) {
          const bundle = entry.mcpBundle
          if (!bundle) continue
          const role = this.roles.get(entry.roleName)
          targets.push({
            serverIds: role?.mcpServers ?? [],
            isActive: () => this.sessions.get(key) === entry,
            install: (toolSets) => {
              entry.registry.install(bundle.buildToolsExtension(toolSets))
            },
          })
        }
        return targets
      },
    })
  }

  bind(engine: RoleEngine) {
    this.engine = engine
    this.unsubMcp?.()
    const bridge = engine.mcpBridge?.()
    this.unsubMcp = bridge?.subscribeChanged?.(() => {
      void this.refreshAllMcpTools()
    })
  }

  private refreshAllMcpTools(): Promise<void> {
    return this.mcpRefresher()
  }

  updateRoles(roles: RoleConfig[]) {
    this.roles = new Map(roles.map((r) => [r.name, r]))
    for (const [key, entry] of this.sessions.entries()) {
      const role = this.roles.get(entry.roleName)
      if (!role) continue
      void syncModelConfig(entry, roleModelTarget(role)).catch((error) => {
        this.onReport({
          kind: 'role_session_reconfigure_error',
          sessionKey: key,
          role: entry.roleName,
          error,
        })
      })
    }
    void this.refreshAllMcpTools()
  }

  async open(): Promise<void> {
    mkdirSync(this.dir, { recursive: true })
    this.watcher.open()
    this.opened = true
  }

  private async ensureSession(roleName: string, ticketId: string) {
    if (!this.opened) throw new Error('role sessions not open')
    if (!this.engine) throw new Error('role sessions not bound to an engine')
    const key = `${roleName}-${ticketId}`
    const role = this.roles.get(roleName)
    const existing = this.sessions.get(key)
    if (existing) {
      if (role) await syncModelConfig(existing, roleModelTarget(role))
      return existing
    }

    if (!role) throw new Error(`unknown role ${roleName}`)
    const isReviewer = roleName === this.reviewRole
    const ticketMode = this.engine.ticketMode?.(ticketId) ?? 'work'
    let sessionCwd = this.cwd
    if ((role.collaboration === 'solo' && !isReviewer) || ticketMode === 'plan') {
      const ws = this.engine.ticketWorkspace?.(ticketId)
      if (ws?.localPath) {
        sessionCwd = ws.localPath
      } else {
        sessionCwd = join(this.workRoot ?? join(this.dir, 'workspaces'), ws?.shortName || ticketId)
        mkdirSync(sessionCwd, { recursive: true })
      }
    }
    const prefixFreezer = new PrefixWindowFreezer()
    const bridge = this.engine.mcpBridge?.()
    let mcpBundle: McpCodemodeBundle | undefined
    if (bridge) {
      const serverIds = role.mcpServers ?? []
      const initialToolSets = serverIds.length ? await bridge.toolsForServers(serverIds) : []
      const eng = this.engine
      mcpBundle = createMcpCodemodeBundle({
        bridge,
        isReadOnly: () => isReviewer || eng.ticketMode?.(ticketId) === 'plan',
        initialToolSets,
        prefixFreezer,
      })
    }
    const opened = await openPiConversation({
      dbPath: join(this.dir, key, 'session.sqlite'),
      cwd: sessionCwd,
      models: this.models,
      model: roleModelTarget(role),
      extension: roleExtension(() => this.roles.get(roleName) ?? role, ticketId, this.engine, {
        isReviewer,
        mode: ticketMode,
        prefixFreezer,
      }),
      extraExtensions: mcpBundle
        ? [mcpBundle.toolsExtension, mcpBundle.guardExtension, mcpBundle.codemodeExtension]
        : undefined,
      settings: this.settings,
      onReport: this.onReport,
    })
    const entry = {
      roleName,
      harness: opened.harness,
      root: opened.root,
      registry: opened.registry,
      ...(mcpBundle ? { mcpBundle } : {}),
      prefixFreezer,
      thinkingLevel: opened.thinkingLevel,
    }
    this.sessions.set(key, entry)
    return entry
  }

  async submitCard(card: RoleCard): Promise<string> {
    this.cancelledTickets.delete(card.ticketId)
    const entry = await this.ensureSession(card.role, card.ticketId)
    const { root } = entry
    try {
      await entry.prefixFreezer.syncBeforeTurn(
        root,
        [
          {
            key: 'adaptive_memories',
            label: 'Confirmed Memories',
            readLive: () => this.engine?.confirmedMemorySection?.(card.ticketId, card.role),
          },
          ...(entry.mcpBundle
            ? [
                {
                  key: 'codemode',
                  label: 'MCP Tools',
                  compareToRawSection: false,
                  readLive: () => entry.mcpBundle!.describeLiveState(),
                },
              ]
            : []),
        ],
        ctx,
      )
    } catch {
      // Prefix sync must never block card delivery.
    }
    const sub = await root.submit(
      {
        type: 'input',
        content: JSON.stringify(card),
        requestId: cardRequestId(card),
        whenBusy: 'steer',
        entry: { kind: `sa.${card.kind}`, data: card as never },
      },
      ctx,
    )
    const sessionKey = `${card.role}-${card.ticketId}`
    const gen = this.sessionGeneration.get(sessionKey) ?? 0
    this.watcher.watch(sessionKey, sub, {
      isCancelled: () =>
        !this.opened ||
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
    return inspectConversationContext(this.sessions.get(`${roleName}-${ticketId}`)?.root)
  }

  async cancel(ticketId: string): Promise<void> {
    this.cancelledTickets.add(ticketId)
    const suffix = `-${ticketId}`
    const closing: Promise<void>[] = []
    for (const [key, entry] of [...this.sessions.entries()]) {
      if (!key.endsWith(suffix)) continue
      this.sessionGeneration.set(key, (this.sessionGeneration.get(key) ?? 0) + 1)
      this.sessions.delete(key)
      this.watcher.clearKey(key)
      closing.push(
        Promise.resolve(entry.harness.close(ctx))
          .finally(() => entry.mcpBundle?.dispose())
          .catch((error) => {
            this.onReport({ kind: 'role_session_cancel_error', ticketId, sessionKey: key, error })
          }),
      )
    }
    await Promise.all(closing)
  }

  async reset(ticketId: string, roleName?: string): Promise<void> {
    const suffix = `-${ticketId}`
    const keys = new Set<string>()
    if (roleName) {
      keys.add(`${roleName}-${ticketId}`)
    } else {
      for (const key of this.sessions.keys()) {
        if (key.endsWith(suffix)) keys.add(key)
      }
      if (existsSync(this.dir)) {
        for (const name of readdirSync(this.dir)) {
          if (name.endsWith(suffix)) keys.add(name)
        }
      }
    }
    const closing: Promise<void>[] = []
    for (const key of keys) {
      this.sessionGeneration.set(key, (this.sessionGeneration.get(key) ?? 0) + 1)
      this.watcher.clearKey(key)
      const entry = this.sessions.get(key)
      if (!entry) continue
      this.sessions.delete(key)
      closing.push(
        Promise.resolve(entry.harness.close(ctx))
          .finally(() => entry.mcpBundle?.dispose())
          .catch((error) => {
            this.onReport({ kind: 'role_session_reset_error', ticketId, sessionKey: key, error })
          }),
      )
    }
    await Promise.all(closing)
    for (const key of keys) {
      rmSync(join(this.dir, key), { recursive: true, force: true })
    }
  }

  async close(): Promise<void> {
    this.opened = false
    this.unsubMcp?.()
    this.unsubMcp = undefined
    this.watcher.close()
    this.cancelledTickets.clear()
    await Promise.all(
      [...this.sessions.values()].map(async (s) => {
        await s.harness.close(ctx)
        await s.mcpBundle?.dispose()
      }),
    )
    this.sessions.clear()
  }
}
