// PiPlanSessions: per-Plan persistent durable conversations on pi-durable.
// Each Plan gets its own isolated SQLite storage under `<dir>/<sessionId>/session.sqlite`
// bound 1:1 to `plan.session_id`, opened on demand with zero idle overhead.
import { mkdirSync } from 'node:fs'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import type { ImageContent, TextContent } from '@earendil-works/pi-ai'
import type { Models } from '@earendil-works/pi-ai/models'
import type { HarnessSettings } from '@earendil-works/pi-durable'
import { findRoleByRef, type RoleConfig } from '../../../config/defaults.ts'
import type { MainSessionModel } from '../../../hub/session/main-session.ts'
import type { PlanEngine, PlanSessions } from '../../../hub/orchestration/plans/plan-sessions.ts'
import type { LiveSessionContextMetrics } from '../../../protocol/context.ts'
import { planCardRequestId, type PlanCardEvent } from '../../../protocol/plans.ts'
import { PiSessionPool, type PiModelTarget } from '../shared/pi-host.ts'
import { planExtension } from './plan-tools.ts'

export { planCardRequestId }

// The card travels as text; a human message's pasted images also ride as real image content so
// the orchestrator can read a screenshot, while the card's file paths let it hand them to a worker.
export async function planCardInput(
  card: PlanCardEvent,
): Promise<string | (TextContent | ImageContent)[]> {
  const text = JSON.stringify(card)
  const images =
    card.kind === 'human_message' || card.kind === 'start_draft' ? (card.images ?? []) : []
  if (!images.length) return text
  const loaded = await Promise.all(
    images.map(async (img): Promise<ImageContent | undefined> => {
      try {
        const buf = await readFile(img.path)
        return {
          type: 'image',
          data: buf.toString('base64'),
          mimeType: img.mimeType,
        }
      } catch {
        // A missing attachment must not drop the message: the card text still names its file.
        return undefined
      }
    }),
  )
  const imageParts = loaded.filter((part): part is ImageContent => part !== undefined)
  return imageParts.length > 0 ? [{ type: 'text', text }, ...imageParts] : text
}

export class PiPlanSessions implements PlanSessions {
  private dir: string
  private roles: RoleConfig[]
  private defaultModel: MainSessionModel
  private workRoot: string | undefined
  private onReport: (report: unknown) => void
  private engine: PlanEngine | undefined
  private cancelledPlans = new Set<number>()
  private readonly pool: PiSessionPool<{ planId: number }>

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
    this.defaultModel = opts.defaultModel
    this.workRoot = opts.workRoot
    this.onReport = opts.onReport ?? (() => {})
    this.pool = new PiSessionPool({
      dir: opts.dir,
      models: opts.models,
      settings: opts.settings,
      onReport: this.onReport,
      notOpenError: 'plan sessions not open',
      getMcpServerIds: (entry) => {
        const meta = this.engine?.planSessionMeta(entry.meta.planId)
        return this.resolveRole(meta?.orchestratorRole)?.mcpServers ?? []
      },
    })
  }

  bind(engine: PlanEngine): void {
    this.engine = engine
    this.pool.bindMcpBridge(() => engine.mcpBridge?.())
  }

  updateRoles(roles: RoleConfig[]): void {
    this.roles = [...roles]
    this.pool.syncAllModels(
      (entry) =>
        this.resolveModel(this.engine?.planSessionMeta(entry.meta.planId)?.orchestratorRole),
      (entry, error) => {
        this.onReport({ kind: 'plan_session_reconfigure_error', planId: entry.meta.planId, error })
      },
    )
    void this.pool.refreshAllMcpTools()
  }

  async open(): Promise<void> {
    await this.pool.open()
  }

  private resolveRole(role?: RoleConfig): RoleConfig | undefined {
    if (!role) return undefined
    return findRoleByRef(this.roles, { id: role.id, name: role.name }) ?? role
  }

  private resolveModel(role?: RoleConfig): PiModelTarget {
    const latest = this.resolveRole(role)
    if (latest) {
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
    this.pool.assertOpen()
    if (!this.engine) throw new Error('plan sessions not bound to an engine')
    const engine = this.engine
    const meta = engine.planSessionMeta(planId)
    if (!meta) throw new Error(`no such plan ${planId}`)
    const sessionId = meta.sessionId
    const targetModel = this.resolveModel(meta.orchestratorRole)

    return this.pool.ensureSession({
      key: sessionId,
      cachedModel: targetModel,
      create: (prefixFreezer) => {
        const sessionCwd =
          meta.workspaceDir ?? join(this.workRoot ?? join(this.dir, 'workspaces'), sessionId)
        mkdirSync(sessionCwd, { recursive: true })
        const roleRef = this.resolveRole(meta.orchestratorRole)
        return {
          meta: { planId },
          cwd: sessionCwd,
          model: targetModel,
          extension: planExtension(
            () => this.resolveRole(engine.planSessionMeta(planId)?.orchestratorRole),
            planId,
            engine,
            { prefixFreezer },
          ),
          mcp: {
            serverIds: roleRef?.mcpServers ?? [],
            isReadOnly: () => engine.isReadOnly(planId),
          },
        }
      },
    })
  }

  async send(card: PlanCardEvent): Promise<void> {
    this.cancelledPlans.delete(card.planId)
    const entry = await this.ensureSession(card.planId)
    const content = await planCardInput(card)
    await this.pool.submitTurn(entry, {
      content,
      requestId: planCardRequestId(card),
      entry: { kind: `sa.plan.${card.kind}`, data: card },
      readConfirmedMemories: () => this.engine?.confirmedMemorySection?.(card.planId),
      watch: {
        isCancelled: () => this.cancelledPlans.has(card.planId),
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
      },
    })
  }

  async inspectContext(planId: number): Promise<LiveSessionContextMetrics | undefined> {
    return this.pool.inspectContext((entry) => entry.meta.planId === planId)
  }

  async cancel(planId: number): Promise<void> {
    this.cancelledPlans.add(planId)
    await this.pool.evictMatching((entry) => entry.meta.planId === planId, {
      onError: (entry, error) => {
        this.onReport({ kind: 'plan_session_cancel_error', planId, sessionId: entry.key, error })
      },
    })
  }

  async close(): Promise<void> {
    this.cancelledPlans.clear()
    await this.pool.close()
  }
}
