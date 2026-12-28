// PiPlanSessions: per-Plan persistent durable conversations on pi-durable.
// Each Plan gets its own isolated SQLite storage under `<dir>/<sessionId>/session.sqlite`
// bound 1:1 to `plan.session_id`, opened on demand with zero idle overhead.
import { mkdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ImageContent, TextContent } from '@earendil-works/pi-ai'
import type { Models } from '@earendil-works/pi-ai/models'
import type { Conversation, Harness, HarnessSettings, Registry } from '@earendil-works/pi-durable'
import { findRoleByRef, type RoleConfig, type ThinkingLevel } from '../../../config/defaults.ts'
import type { MainSessionModel } from '../../../hub/session/main-session.ts'
import type {
  PlanCardEvent,
  PlanEngine,
  PlanSessions,
} from '../../../hub/orchestration/plans/plan-sessions.ts'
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
import { planExtension } from './plan-tools.ts'

const ctx = PI_BACKGROUND_CTX

export function planCardRequestId(card: PlanCardEvent): string {
  switch (card.kind) {
    case 'start_draft':
      return `start_draft:${card.planId}:${card.triggerId}`
    case 'human_message':
      return `human_message:${card.planId}:${card.messageId}`
    case 'approval_granted':
      return `approval:${card.planId}:${card.approvalKind}:${card.version ?? 0}:${card.triggerId ?? card.at ?? 0}`
    case 'child_report':
      return `child_report:${card.planId}:${card.reportId}`
    case 'question_answered':
      return `question_answered:${card.planId}:${card.questionId}`
    case 'plan_submitted':
      return `plan_submitted:${card.planId}:${card.version}`
    case 'session_notice':
      return `session_notice:${card.planId}:${card.noticeId}`
    case 'recovery':
      return `recovery:${card.planId}:${card.recoveredAt}`
  }
}

// The card travels as text; a human message's pasted images also ride as real image content so
// the orchestrator can read a screenshot, while the card's file paths let it hand them to a worker.
export function planCardInput(card: PlanCardEvent): string | (TextContent | ImageContent)[] {
  const text = JSON.stringify(card)
  const images =
    card.kind === 'human_message' || card.kind === 'start_draft' ? (card.images ?? []) : []
  if (!images.length) return text
  const parts: (TextContent | ImageContent)[] = [{ type: 'text', text }]
  for (const img of images) {
    try {
      parts.push({
        type: 'image',
        data: readFileSync(img.path).toString('base64'),
        mimeType: img.mimeType,
      })
    } catch {
      // A missing attachment must not drop the message: the card text still names its file.
    }
  }
  return parts.length > 1 ? parts : text
}

export class PiPlanSessions implements PlanSessions {
  private dir: string
  private roles: RoleConfig[]
  private models: Models
  private defaultModel: MainSessionModel
  private workRoot: string | undefined
  private settings: HarnessSettings
  private onReport: (report: unknown) => void
  private engine: PlanEngine | undefined
  private opened = false
  private sessions = new Map<
    string,
    {
      planId: number
      harness: Harness
      root: Conversation
      registry: Registry
      mcpBundle?: McpCodemodeBundle
      prefixFreezer: PrefixWindowFreezer
      thinkingLevel?: ThinkingLevel
    }
  >()
  private watcher = new SubmissionWatcher()
  private cancelledPlans = new Set<number>()
  private unsubMcp: (() => void) | undefined
  private readonly mcpRefresher: () => Promise<void>

  constructor(opts: {
    dir: string
    roles: RoleConfig[]
    models: Models
    defaultModel: MainSessionModel
    cwd: string
    workRoot?: string
    settings?: HarnessSettings
    onReport?: (report: unknown) => void
  }) {
    this.dir = opts.dir
    this.roles = [...opts.roles]
    this.models = opts.models
    this.defaultModel = opts.defaultModel
    this.workRoot = opts.workRoot
    this.settings = opts.settings ?? {}
    this.onReport = opts.onReport ?? (() => {})
    this.mcpRefresher = createMcpToolsRefresher({
      getBridge: () => this.engine?.mcpBridge?.(),
      collectTargets: () => {
        const targets: McpRefreshTarget[] = []
        for (const [key, entry] of this.sessions.entries()) {
          const bundle = entry.mcpBundle
          if (!bundle) continue
          const meta = this.engine?.planSessionMeta(entry.planId)
          const role = meta?.orchestratorRole
            ? (findRoleByRef(this.roles, {
                id: meta.orchestratorRole.id,
                name: meta.orchestratorRole.name,
              }) ?? meta.orchestratorRole)
            : undefined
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

  bind(engine: PlanEngine): void {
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

  updateRoles(roles: RoleConfig[]): void {
    this.roles = [...roles]
    for (const entry of this.sessions.values()) {
      const meta = this.engine?.planSessionMeta(entry.planId)
      const target = this.resolveModel(meta?.orchestratorRole)
      void syncModelConfig(entry, target).catch((error) => {
        this.onReport({ kind: 'plan_session_reconfigure_error', planId: entry.planId, error })
      })
    }
    void this.refreshAllMcpTools()
  }

  async open(): Promise<void> {
    mkdirSync(this.dir, { recursive: true })
    this.watcher.open()
    this.opened = true
  }

  private resolveModel(role?: RoleConfig): PiModelTarget {
    if (role) {
      const latest = findRoleByRef(this.roles, { id: role.id, name: role.name }) ?? role
      return {
        provider: latest.model.provider.name,
        modelId: latest.model.modelId,
        ...(latest.thinkingLevel ? { thinkingLevel: latest.thinkingLevel } : {}),
      }
    }
    return {
      provider: this.defaultModel.provider,
      modelId: this.defaultModel.modelId,
      ...(this.defaultModel.thinkingLevel
        ? { thinkingLevel: this.defaultModel.thinkingLevel }
        : {}),
    }
  }

  private async ensureSession(planId: number) {
    if (!this.opened) throw new Error('plan sessions not open')
    if (!this.engine) throw new Error('plan sessions not bound to an engine')
    const meta = this.engine.planSessionMeta(planId)
    if (!meta) throw new Error(`no such plan ${planId}`)
    const sessionId = meta.sessionId
    const targetModel = this.resolveModel(meta.orchestratorRole)

    const existing = this.sessions.get(sessionId)
    if (existing) {
      await syncModelConfig(existing, targetModel)
      return { sessionId, ...existing }
    }

    const prefixFreezer = new PrefixWindowFreezer()
    const sessionCwd =
      meta.workspaceDir ?? join(this.workRoot ?? join(this.dir, 'workspaces'), sessionId)
    mkdirSync(sessionCwd, { recursive: true })
    const engine = this.engine
    const bridge = engine.mcpBridge?.()
    let mcpBundle: McpCodemodeBundle | undefined
    if (bridge) {
      const roleRef = meta.orchestratorRole
        ? (findRoleByRef(this.roles, {
            id: meta.orchestratorRole.id,
            name: meta.orchestratorRole.name,
          }) ?? meta.orchestratorRole)
        : undefined
      const serverIds = roleRef?.mcpServers ?? []
      const initialToolSets = serverIds.length ? await bridge.toolsForServers(serverIds) : []
      mcpBundle = createMcpCodemodeBundle({
        bridge,
        isReadOnly: () => engine.isReadOnly(planId),
        initialToolSets,
        prefixFreezer,
      })
    }
    const opened = await openPiConversation({
      dbPath: join(this.dir, sessionId, 'session.sqlite'),
      cwd: sessionCwd,
      models: this.models,
      model: targetModel,
      extension: planExtension(
        () => {
          const latestMeta = engine.planSessionMeta(planId)
          if (!latestMeta?.orchestratorRole) return undefined
          return (
            findRoleByRef(this.roles, {
              id: latestMeta.orchestratorRole.id,
              name: latestMeta.orchestratorRole.name,
            }) ?? latestMeta.orchestratorRole
          )
        },
        planId,
        engine,
        { prefixFreezer },
      ),
      extraExtensions: mcpBundle
        ? [mcpBundle.toolsExtension, mcpBundle.guardExtension, mcpBundle.codemodeExtension]
        : undefined,
      settings: this.settings,
      onReport: this.onReport,
    })
    const entry = {
      planId,
      harness: opened.harness,
      root: opened.root,
      registry: opened.registry,
      ...(mcpBundle ? { mcpBundle } : {}),
      prefixFreezer,
      thinkingLevel: opened.thinkingLevel,
    }
    this.sessions.set(sessionId, entry)
    return { sessionId, ...entry }
  }

  async send(card: PlanCardEvent): Promise<void> {
    this.cancelledPlans.delete(card.planId)
    const entry = await this.ensureSession(card.planId)
    const { sessionId, root } = entry
    try {
      await entry.prefixFreezer.syncBeforeTurn(
        root,
        [
          {
            key: 'adaptive_memories',
            label: 'Confirmed Memories',
            readLive: () => this.engine?.confirmedMemorySection?.(card.planId),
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
        content: planCardInput(card),
        requestId: planCardRequestId(card),
        whenBusy: 'steer',
        entry: { kind: `sa.plan.${card.kind}`, data: card as never },
      },
      ctx,
    )
    this.watcher.watch(sessionId, sub, {
      isCancelled: () => !this.opened || this.cancelledPlans.has(card.planId),
      onStart: () => this.engine?.sessionStarted?.(card.planId, card),
      onFailed: (reason, detail) =>
        this.engine?.sessionFailed?.(card.planId, {
          card,
          reason,
          ...(detail ? { detail } : {}),
        }),
      onIdle: () => this.engine?.sessionEnded?.(card.planId, card),
      onCallbackError: (error) =>
        this.onReport({ kind: 'plan_session_callback_error', planId: card.planId, error }),
    })
  }

  async inspectContext(planId: number): Promise<LiveSessionContextMetrics | undefined> {
    for (const entry of this.sessions.values()) {
      if (entry.planId === planId) return inspectConversationContext(entry.root)
    }
    return undefined
  }

  async cancel(planId: number): Promise<void> {
    this.cancelledPlans.add(planId)
    const closing: Promise<void>[] = []
    for (const [key, entry] of [...this.sessions.entries()]) {
      if (entry.planId !== planId) continue
      this.sessions.delete(key)
      this.watcher.clearKey(key)
      closing.push(
        Promise.resolve(entry.harness.close(ctx))
          .finally(() => entry.mcpBundle?.dispose())
          .catch((error) => {
            this.onReport({ kind: 'plan_session_cancel_error', planId, sessionId: key, error })
          }),
      )
    }
    await Promise.all(closing)
  }

  async close(): Promise<void> {
    this.opened = false
    this.unsubMcp?.()
    this.unsubMcp = undefined
    this.watcher.close()
    this.cancelledPlans.clear()
    await Promise.all(
      [...this.sessions.values()].map(async (s) => {
        await s.harness.close(ctx)
        await s.mcpBundle?.dispose()
      }),
    )
    this.sessions.clear()
  }
}
