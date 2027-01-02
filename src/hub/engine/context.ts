// Shared state and small helpers for the Engine modules. Everything here runs inside the
// caller's transaction; nothing performs I/O beyond the database.
import type { IntegrationManagerPort } from '../../domain/integration.ts'
import type { Source } from '../../domain/source.ts'
import type { ChannelAddress, Trigger } from '../../domain/trigger.ts'
import type {
  ActivityView,
  AssignmentRole,
  ContextItem,
  DebugMcpConfig,
  Executor,
  Report,
} from '../../protocol/assignment.ts'
import type { HookConfig, HookRunnerPort } from '../../protocol/hooks.ts'
import type { MainSession } from '../session/main-session.ts'
import type { PlanSessions } from '../orchestration/plans/plan-sessions.ts'
import type { Rule } from '../shared/policy.ts'
import { getAssignmentTicketId } from '../repos/assignments.ts'
import { EFFECT_PRIORITY, insertEffect, insertOutbox } from '../repos/effects.ts'
import { setState } from '../repos/kv.ts'
import {
  getTicketChannel,
  getTicketFollows,
  getTicketLifecycle,
  getTicketMeta,
  getTicketPlacementRaw,
  isTicketLive,
  listTicketChannelsByIds,
  markTicketArchived,
  markTicketEnded,
  updateTicketFollows,
  updateTicketPhase,
  type ArchivedInfo,
  type FollowedThread,
  type TicketPlacement,
} from '../repos/tickets.ts'
import { findProjectByRef, projectWorkspaceOf } from '../shared/projects.ts'
import { insertDecisionRow, loadTriggerById } from '../repos/triggers.ts'
import type { RoleCard, RoleSessions } from '../orchestration/roles.ts'
import type { ProjectConfig, RoleConfig, Settings, Timing } from '../../config/defaults.ts'
import { onTxCommit, type Db } from '../store/db.ts'
import type { ReviewCycle } from '../store/ticket-flags.ts'
import { phaseOf } from '../store/ticket-phase.ts'
import { unlockDependentTickets } from './dependencies.ts'
import { journal } from '../store/journal.ts'

export type { ArchivedInfo, FollowedThread, TicketPlacement }

export const BRANCH_SEED_KEY_PREFIX = 'ticket_branch_seed:'

export interface TicketBranchSeed {
  parentTicketId: string
  branchedFromCheckpointId?: string
  historyContext: ContextItem[]
  forkFromSessionRef?: string
  forkFromProfile?: string
}

export interface HubChangeEvent {
  kind: string
  ticketId?: string
  planId?: number
  hookRunId?: string
  proposalId?: string
  questionId?: string
  memoryId?: number
  to?: string
  activity?: ActivityView
}

export type DecisionKind = 'accept' | 'attach' | 'ignore' | 'stop' | 'direct'

export interface CommittedDecision {
  decision: DecisionKind
  note?: string
}

/**
 * Downward-injected lifecycle hooks wired by `openHub()` so `engine/*` and `questions.ts`
 * can notify `plans.ts`, `questions.ts`, `roles.ts`, and `plan-sessions.ts` without forming
 * circular imports.
 */
export interface HubLifecycleHooks {
  notePlanStatus?(c: Ctx, planId: number): void
  dismissPendingQuestionsForTicket?(
    c: Pick<Ctx, 'db' | 'now' | 'log' | 'notifyChange'>,
    ticketId: string,
    reason: string,
  ): number
  enqueueRoleCard?(c: Ctx, card: RoleCard): void
  finishReviewVerdict?(c: Ctx, ticketId: string, cycle: ReviewCycle): void
  handleRoleWorkerReport?(
    c: Ctx,
    ticketId: string,
    assignmentId: string,
    assignmentRole: AssignmentRole,
    reportId: number,
    report: Report,
  ): void
  handleReviewWorkerUnplaced?(
    c: Ctx,
    ticketId: string,
    assignmentId: string,
    reasons: string[],
  ): void
  exportSyncedPlanDoc?(c: Ctx, planId: number): void
  settleNoticeFallback?(c: Ctx, noticeId: string, reason: string): void
  onPlanClosed?(c: Ctx, planId: number): void
  createAgentProposal?(
    c: Ctx,
    input: {
      triggerId: string
      actor: string
      domain: string
      action: string
      riskLevel: 'L1' | 'L2'
      summary: string
      diff: { items: { field: string; before?: string; after?: string }[]; warnings?: string[] }
      payload: Record<string, unknown>
      planId?: number
      sourceTicketId?: string
    },
  ): { proposalId: string; status: 'pending' } | null
}

export interface Ctx {
  db: Db
  now: () => number
  sources: Map<string, Source<any>>
  executor: Executor
  mainSession: MainSession
  roleSessions?: RoleSessions
  planSessions?: PlanSessions
  allowlist: string[]
  settings: Settings
  roles: RoleConfig[]
  projects: ProjectConfig[]
  lifecycleHooks?: HookConfig[]
  hookRunner?: HookRunnerPort
  hubDir?: string
  timing: Timing
  rules: Rule[]
  policyVersion: string
  // Structured log sink mirroring the journal (§17.5); omitted in tests.
  log?: (entry: Record<string, unknown>) => void
  // In-process change notification hook (scheduled post-commit by Hub).
  notifyChange?: (ev: HubChangeEvent) => void
  // In-process post-commit decision notification channel (wired by Hub).
  notifyDecision?: (triggerId: string, decision: CommittedDecision) => void
  subscribeDecision?: (triggerId: string, fn: (decision: CommittedDecision) => void) => () => void
  // Optional read-only debug MCP provider for roles with `debugTools: true` on direct human tickets.
  resolveDebugMcp?: () => DebugMcpConfig | undefined
  // Tracked role session cancellation (wired by Hub so new role_cards wait for cancel completion).
  cancelRoleSession?: (ticketId: string) => void
  // Optional external integration manager (MCP + Webhook registry).
  integrations?: IntegrationManagerPort
  // Optional dynamic external-plugin Source & artifact resolvers (wired by server/serve.ts).
  resolveDynamicSource?: (name: string, integrationId?: string) => Source<any> | undefined
  resolveDynamicArtifact?: (url: string) => { threadId: string; url: string } | null
  // Downward-injected lifecycle hooks wired by `openHub()`.
  hooks?: HubLifecycleHooks
}

export function resolveSource(
  c: Pick<Ctx, 'sources' | 'resolveDynamicSource'>,
  name: string,
  integrationId?: string,
): Source<any> | undefined {
  if (integrationId) {
    return (
      c.resolveDynamicSource?.(name, integrationId) ??
      c.sources.get(name) ??
      c.resolveDynamicSource?.(name)
    )
  }
  return c.sources.get(name) ?? c.resolveDynamicSource?.(name)
}

export function ticketPlacement(c: Pick<Ctx, 'db'>, ticketId: string): TicketPlacement | null {
  return getTicketPlacementRaw<TicketPlacement>(c.db, ticketId)
}

export function enqueueEffect(
  c: Ctx,
  kind: string,
  payload: unknown,
  at = c.now(),
  opts?: { priority?: number },
) {
  insertEffect(c.db, kind, payload, at, opts?.priority ?? EFFECT_PRIORITY.normal)
}

export function enqueueReply(
  c: Ctx,
  ticketId: string | null,
  address: ChannelAddress,
  body: string,
  opts?: { skipConversation?: boolean },
): number {
  const outboxId = insertOutbox(c.db, ticketId, address, body, c.now())
  if (opts?.skipConversation) {
    setState(c.db, `outbox_conv_handled:${outboxId}`, '1')
  }
  return outboxId
}

export function loadTrigger(c: Ctx, id: string): Trigger {
  return loadTriggerById(c.db, id)
}

export function ticketChannel(c: Ctx, ticketId: string): ChannelAddress {
  return getTicketChannel(c.db, ticketId)
}

export function ticketChannels(
  c: Pick<Ctx, 'db'>,
  ticketIds: readonly string[],
): Map<string, ChannelAddress> {
  return listTicketChannelsByIds(c.db, ticketIds)
}

export function ticketFollows(c: Ctx, ticketId: string): FollowedThread[] {
  return getTicketFollows(c.db, ticketId)
}

export function setTicketFollows(c: Ctx, ticketId: string, follows: FollowedThread[]) {
  updateTicketFollows(c.db, ticketId, follows)
}

export function liveTicket(c: Ctx, ticketId: string): boolean {
  return isTicketLive(c.db, ticketId)
}

export function endTicket(c: Ctx, ticketId: string, reason: string): string[] {
  const changed = markTicketEnded(c.db, ticketId, reason)
  if (changed) {
    journal(c, 'ticket.ended', { ticketId }, { reason })
    c.hooks?.dismissPendingQuestionsForTicket?.(c, ticketId, `ticket_ended:${reason}`)
  }
  notePhase(c, ticketId)
  if (!changed) return []
  const unlocked = unlockDependentTickets(c, ticketId)
  for (const unlockedId of unlocked) {
    notePhase(c, unlockedId)
  }
  return unlocked
}

export function archiveTicketRecord(c: Ctx, ticketId: string, info: ArchivedInfo) {
  const changed = markTicketArchived(c.db, ticketId, info)
  if (changed) {
    journal(
      c,
      'ticket.archived',
      { ticketId },
      { by: info.by, ...(info.reason ? { reason: info.reason } : {}) },
    )
    c.hooks?.dismissPendingQuestionsForTicket?.(c, ticketId, 'ticket_archived')
  }
  notePhase(c, ticketId)
  if (changed) {
    for (const unlockedId of unlockDependentTickets(c, ticketId)) {
      notePhase(c, unlockedId)
    }
    if (c.executor.cleanupWorkspace) {
      const meta = getTicketMeta(c.db, ticketId)
      const p = ticketPlacement(c, ticketId)
      if (meta?.shortName) {
        const project =
          p && (p.projectId || p.project)
            ? findProjectByRef(c.projects, { id: p.projectId, name: p.project })
            : undefined
        const workspace = p?.workspace ?? (project ? projectWorkspaceOf(project) : undefined)
        void Promise.resolve(
          c.executor.cleanupWorkspace({
            ticketId,
            shortName: meta.shortName,
            ...(workspace ? { workspace } : {}),
          }),
        ).catch((err) => {
          c.log?.({
            event: 'worktree.cleanup_error',
            ticketId,
            error: err instanceof Error ? err.message : String(err),
          })
        })
      }
    }
  }
}

// Journal the Ticket's phase (§7.1) whenever it differs from the last one recorded.
export function notePhase(c: Ctx, ticketId: string) {
  const row = getTicketLifecycle(c.db, ticketId)
  if (!row) return
  const phase = phaseOf(c, ticketId, row.ended, row.archived)
  if (phase !== row.phase) {
    updateTicketPhase(c.db, ticketId, phase)
    journal(c, 'ticket.phase_changed', { ticketId }, { from: row.phase, to: phase })
  }
  if (typeof row.planId === 'number') {
    c.hooks?.notePlanStatus?.(c, row.planId)
  }
}

export function assignmentTicket(c: Ctx, assignmentId: string): string {
  return getAssignmentTicketId(c.db, assignmentId)
}

export function recordTriggerDecision(
  c: Pick<Ctx, 'db' | 'notifyDecision'>,
  input: Omit<Parameters<typeof insertDecisionRow>[1], 'decision'> & { decision: DecisionKind },
): void {
  insertDecisionRow(c.db, input)
  const committed: CommittedDecision = {
    decision: input.decision,
    ...(input.note ? { note: input.note } : {}),
  }
  onTxCommit(c.db, () => c.notifyDecision?.(input.triggerId, committed))
}
