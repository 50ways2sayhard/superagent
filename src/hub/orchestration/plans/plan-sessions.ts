// PlanSession domain coordination layer: per-Plan persistent orchestrator session
// bound 1:1 to `plan.session_id`. Enforces phase-gated dispatch/approval rules,
// Plan-level Lead-First anti-loop caps, explicit `notify(target)` ACL, and non-silent fallbacks.
import type {
  McpAccessMode,
  McpSessionBridge,
  McpSessionServerSummary,
  SessionTarget,
} from '../../../domain/integration.ts'
import { validateCronJob, type CronJob } from '../../../config/cron.ts'
import {
  deliverSessionNotice,
  getSessionNoticeById,
  settleNotice,
  type WatchCondition,
  type WatchTriggerMode,
} from '../notices.ts'
import {
  cancelSessionWakeup,
  createMcpSessionBridge,
  listSessionWatches,
  requestSessionMcpAccess,
  scheduleSessionWakeup,
  unwatchSessionExternal,
  watchSessionExternal,
  type SessionBridgeOwner,
} from '../session-bridge.ts'
import { resetAutoWakeupChain } from '../../services/wakeups.ts'
import type { Ctx } from '../../engine/context.ts'
import { enqueueEffect } from '../../engine/context.ts'
import type { Trigger } from '../../../domain/trigger.ts'
import type {
  HookEvent,
  HookVisibility,
  PlanTargetBaseline,
  PlanTargetKind,
  PlanTargetRecord,
} from '../../../protocol/hooks.ts'
import type { PlanUpdateChangeKind } from '../../../protocol/plans.ts'
import {
  registerPlanTarget as registerPlanTargetService,
  removePlanTarget as removePlanTargetService,
  savePlanHook as savePlanHookService,
  setPlanHookContextVars,
} from '../../services/hooks.ts'
import { journal } from '../../store/journal.ts'
import type { RoleConfig } from '../../../config/defaults.ts'
import { findProjectByRef } from '../../shared/projects.ts'
import {
  closeScopedTicket,
  continueScopedTicket,
  dispatchScopedTicket,
  inspectScopedTicket,
  sendScopedNotification,
  stopScopedTicket,
  type NotifyKind,
  type NotifyTarget,
} from './orchestration.ts'
import {
  appendPlanActivity,
  completePlanForAcceptance,
  executePlan,
  exportPlanToProjectFile,
  getPlanDetail,
  patchPlanStepInExecution,
  planStatusFromCode,
  publishPlanArtifact,
  removePlanArtifact,
  requestPlanReapproval,
  resolveEffectiveOrchestratorRole,
  setPlanSteps,
  startPlanBacklog,
  submitPlanDraft,
  updatePlanInExecution,
  type PlanDetailView,
  type PlanStatus,
  type PlanStepInput,
  type PublishPlanArtifactInput,
} from './plans.ts'
import type { PlanArtifactRecord } from '../../repos/plans.ts'
import {
  appendConversation,
  conversationItemById,
  planConversationScope,
  readConversationPage,
  type ConversationOrigin,
} from '../../store/conversation.ts'
import {
  appendPlanDecisionInTx,
  clearPlanLeadAttempts,
  enqueuePlanCard,
  getPlanLeadAttempts,
  isExternalSourceName,
  MAX_PLAN_LEAD_CONTINUES,
  resolvePlanExternalChannel,
  setPlanLeadAttempts,
  type PlanCardEvent,
  type PlanCardImage,
} from '../../store/plan-state.ts'
import { enqueuePlanExternalReply } from './external-channel.ts'
import { tx } from '../../store/db.ts'
import { getLatestNonProgressReport, getReportWithTicketPlan } from '../../repos/assignments.ts'
import { deleteState, hasState, setState } from '../../repos/kv.ts'
import { getPlanById } from '../../repos/plans.ts'
import { hasPendingHumanQuestionForPlan } from '../../repos/questions.ts'
import { getTicketLifecycle } from '../../repos/tickets.ts'
import { getTriggerRecord, insertTriggerRow } from '../../repos/triggers.ts'
import type { LiveSessionContextMetrics } from '../../session/context-inspect.ts'
import {
  readPlanConversation,
  searchPlanConversation,
  type ConversationReadResult,
  type ConversationSearchResult,
} from '../../inspect/conversation-search.ts'
import {
  deleteMemory,
  formatConfirmedMemoryAdaptiveText,
  formatMemoryNotesPayload,
  listVisibleMemories,
  MEMORY_LONG_TARGET_SCOPES,
  proposeMemoryPromotion,
  readVisibleMemory,
  resolveEffectiveMemories,
  saveMemory,
  type MemoryRecord,
  type MemoryScopeKind,
} from '../../services/memory.ts'
import {
  createUserQuestionInTx,
  dismissPendingHumanQuestionsForPlanInTx,
  formatQuestionPlainText,
  formatQuestionSummaryText,
  hasDeclinedAgentQuestion,
  normalizeQuestionItems,
  readQuestionCard,
  type AskUserQuestionInput,
  type QuestionAnswerItem,
  type QuestionItemPayload,
} from '../questions.ts'

export {
  appendPlanDecisionInTx,
  clearPlanLeadAttempts,
  enqueuePlanCard,
  getPlanLeadAttempts,
  MAX_PLAN_LEAD_CONTINUES,
  setPlanLeadAttempts,
  type PlanCardEvent,
  type PlanCardImage,
}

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

/**
 * `plan_context` output is bounded by the harness (pi-durable keeps the first 50KB of a tool result), so the
 * payload leads with what the waking card points at and keeps the conversation window small: newest
 * `PLAN_CONTEXT_CONVERSATION_LIMIT` entries, each text capped at `PLAN_CONTEXT_CONVERSATION_TEXT_CHARS`.
 */
const PLAN_CONTEXT_CONVERSATION_LIMIT = 12
const PLAN_CONTEXT_CONVERSATION_TEXT_CHARS = 240

export interface PlanContextMemoryNotes {
  revision: string
  count: number
  omittedCount?: number
  unchanged?: boolean
  items?: Array<{
    id: number
    key: string
    abstract: string
    hasDetail: boolean
    scopeKind: MemoryScopeKind
    scopeId: string
  }>
}

export interface PlanContextPayload {
  /** The card that woke this turn; a `human_message` card also carries that message's full text. */
  trigger?: {
    card: PlanCardEvent
    message?: {
      id: number
      speaker: string
      author: string
      text: string
      at: number
      replyToId?: number
      replyTo?: { id: number; author: string; preview: string }
    }
    questionAnswer?: {
      questionId: string
      title?: string
      questions: QuestionItemPayload[]
      answers: QuestionAnswerItem[]
      answeredBy?: string
      answeredAt?: number
      /** The Router declined instead of answering; `reason` says why. */
      declined?: boolean
      reason?: string
    }
    sessionNotice?: {
      id: string
      sourceKind: string
      sourceRef?: string
      sender: string
      topic: string
      title: string
      body: string
      depth: number
      status: string
      meta: Record<string, unknown>
    }
  }
  availableMcps?: McpSessionServerSummary[]
  /** Compact low-trust agent notes visible to this Plan (revision-deduped across repeated calls). */
  memoryNotes?: PlanContextMemoryNotes
  /** Oldest → newest, so the last entry is the most recent; `text` is capped, `chars` is the full length. */
  recentConversation: {
    id: number
    speaker: string
    author: string
    origin?: ConversationOrigin
    stepKey?: string
    role?: string
    ticketId?: string
    text: string
    chars: number
    truncated?: boolean
    at: number
    imageCount?: number
  }[]
  childTickets: {
    id: string
    title: string
    phase: string
    role?: string
    stepKey?: string
    waitingAttempts: number
    lastReportId?: number
  }[]
  /** Plan snapshot without the UI-oriented artifacts / stepReports / timeline / roleDetails / hookRuns blocks. */
  plan: Omit<
    PlanDetailView,
    | 'artifacts'
    | 'stepReports'
    | 'timeline'
    | 'roleDetails'
    | 'hooks'
    | 'hookRuns'
    | 'targets'
    | 'hookVars'
  >
  targets?: Array<{
    key: string
    path: string
    kind: PlanTargetKind
    note?: string
    baseline?: PlanTargetBaseline
  }>
  hookVars?: Record<string, string>
  sessionId: string
  orchestratorRole?: string
  allowedNotifyTargets: NotifyTarget[]
  isReadOnly: boolean
}

export interface PlanEngine {
  planSessionMeta(planId: number): {
    planId: number
    sessionId: string
    orchestratorRole?: RoleConfig
    workspaceDir?: string
  } | null
  allowedNotifyTargets(planId: number): NotifyTarget[]
  isReadOnly(planId: number): boolean
  planContext(planId: number): PlanContextPayload | { error: string }
  readReport(planId: number, reportId: number): Record<string, unknown> | { error: string }
  inspectTask(planId: number, ticketId: string): ReturnType<typeof inspectScopedTicket>
  dispatchTask(
    planId: number,
    args: {
      role?: string
      title: string
      instructions: string
      stepKey?: string
      dependsOn?: string[]
      startMode?: 'auto' | 'backlog'
    },
  ): { ok: true; ticketId: string } | { ok: false; error: string }
  continueTask(
    planId: number,
    args: { ticketId: string; instructions: string; reopen?: boolean },
  ): { ok: true; ticketId: string; reopened: boolean } | { ok: false; error: string }
  executeSteps(
    planId: number,
    args: {
      stepKeys?: string[]
      mode?: 'auto' | 'backlog'
      roleOverrides?: Record<string, string>
    },
  ):
    | {
        ok: true
        createdTicketIds: string[]
        startedTicketIds: string[]
        backlogTicketIds: string[]
      }
    | { ok: false; error: string }
  startBacklog(
    planId: number,
    args: { ticketIds?: string[] },
  ): { ok: true; startedTicketIds: string[] } | { ok: false; error: string }
  stopTask(
    planId: number,
    args: { ticketId: string; reason: string },
  ): { ok: true; ticketId: string } | { ok: false; error: string }
  closeTask(
    planId: number,
    args: { ticketId: string; reason: string },
  ):
    | { ok: true; ticketId: string; unlockedTicketIds: string[]; planStatus?: PlanStatus }
    | { ok: false; error: string }
  updatePlan(
    planId: number,
    args: {
      title?: string
      slug?: string
      summary?: string
      bodyMarkdown?: string
      changeKind?: PlanUpdateChangeKind
      changeSummary?: string
      replaceBody?: boolean
    },
  ):
    | { ok: true; planId: number; version: number; hostNotifiedChannels?: string[]; hint?: string }
    | { ok: false; error: string }
  setPlanSteps(
    planId: number,
    args: { steps: PlanStepInput[]; changeSummary?: string },
  ):
    | {
        ok: true
        planId: number
        stepCount: number
        hostNotifiedChannels?: string[]
        hint?: string
      }
    | { ok: false; error: string }
  patchPlanStep(
    planId: number,
    args: {
      stepKey: string
      title?: string
      description?: string
      role?: string | null
      dependsOn?: string[]
      changeSummary?: string
    },
  ):
    | { ok: true; planId: number; version: number; hostNotifiedChannels?: string[]; hint?: string }
    | { ok: false; error: string }
  submitPlan(
    planId: number,
    args?: { summary?: string; bodyMarkdown?: string },
  ):
    | { ok: true; planId: number; hostNotifiedChannels?: string[]; hint?: string }
    | { ok: false; error: string }
  requestPlanReapproval(
    planId: number,
    args: { reason: string; changeSummary?: string },
  ):
    | { ok: true; planId: number; version: number; hostNotifiedChannels?: string[]; hint?: string }
    | { ok: false; error: string }
  completePlanForAcceptance(
    planId: number,
    args: { completionSummary: string },
  ):
    | { ok: true; planId: number; hostNotifiedChannels?: string[]; hint?: string }
    | { ok: false; error: string }
  publishArtifact(
    planId: number,
    args: PublishPlanArtifactInput,
  ): { ok: true; artifact: PlanArtifactRecord } | { ok: false; error: string }
  removeArtifact(
    planId: number,
    args: { key: string },
  ): { ok: true; planId: number; key: string } | { ok: false; error: string }
  notify(
    planId: number,
    args: {
      target: NotifyTarget | undefined | null
      kind: NotifyKind
      text: string
      needsPerson?: boolean
      ticketId?: string
    },
  ): { ok: true; channel: string; conversationId?: number } | { ok: false; error: string }
  askUserQuestion?(
    planId: number,
    args: { target?: 'plan' | 'main' } & AskUserQuestionInput,
  ):
    | { ok: true; questionId: string; status: 'pending'; channels: string[] }
    | { ok: false; error: string }
  askAgentQuestion?(
    planId: number,
    args: AskUserQuestionInput,
  ):
    | { ok: true; questionId: string; status: 'pending'; channel: string }
    | { ok: false; error: string }
  appendPlanDecision?(
    planId: number,
    args: { question: string; answer: string; source?: 'router' | 'person' },
  ): { ok: true; planId: number } | { ok: false; error: string }
  confirmedMemorySection?(planId: number): string | undefined
  saveMemory?(
    planId: number,
    args: {
      scopeKind: 'plan' | 'role' | 'project'
      key: string
      abstract: string
      content?: string
    },
  ): { ok: true; memory: MemoryRecord } | { ok: false; error: string }
  readMemory?(
    planId: number,
    args: { id?: number; key?: string },
  ): { ok: true; memory: MemoryRecord } | { ok: false; error: string }
  listMemories?(
    planId: number,
    args?: {
      scopeKind?: MemoryScopeKind
      keyPrefix?: string
      query?: string
      includeArchived?: boolean
    },
  ): { items: MemoryRecord[] } | { error: string }
  forgetMemory?(
    planId: number,
    args: { id: number },
  ): { ok: true; id: number } | { ok: false; error: string }
  proposeMemoryPromotion?(
    planId: number,
    args: {
      sourceMemoryId?: number
      targetScopeKind: Exclude<MemoryScopeKind, 'plan'>
      targetScopeId?: string
      key: string
      abstract: string
      content?: string
      reason?: string
    },
  ): { ok: true; memory: MemoryRecord } | { ok: false; error: string }
  hasPendingQuestion?(planId: number): boolean
  mcpBridge?(): McpSessionBridge | undefined
  requestMcpAccess?(
    planId: number,
    args: {
      integrationId: string
      reason: string
      enableServer?: boolean
      accessMode?: McpAccessMode
      grantToRole?: string
    },
  ): { ok: true; proposalId: string; status: 'pending' } | { ok: false; error: string }
  watchExternal?(
    planId: number,
    args: {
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
    },
  ): { ok: true; watchId: string; mode: string } | { ok: false; error: string }
  unwatchExternal?(
    planId: number,
    args: { watchId: string },
  ): { ok: true; cancelled: boolean } | { ok: false; error: string }
  listWatches?(planId: number): { watches: unknown[]; wakeups: unknown[] }
  scheduleWakeup?(
    planId: number,
    args: { key: string; about: string; afterSeconds?: number; at?: string },
  ): { ok: true; wakeupId: string; wakeAt: number } | { ok: false; error: string }
  cancelWakeup?(
    planId: number,
    args: { key: string },
  ): { ok: true; cancelled: boolean } | { ok: false; error: string }
  proposeCron?(
    planId: number,
    args: {
      job: string
      prompt?: string
      cron?: string
      at?: string[]
      everyMs?: number
      weekdays?: number[]
      timezone?: string
      targetPlan?: boolean
      reason?: string
    },
  ): { ok: true; proposalId: string; status: 'pending' } | { ok: false; error: string }
  settleNotice?(
    planId: number,
    args: { noticeId: string; status: 'handled' | 'ignored' | 'escalated'; note?: string },
  ): { ok: true; status: string } | { ok: false; error: string }
  notifySession?(
    planId: number,
    args: { target: SessionTarget; topic: string; title: string; body: string; dedupeKey?: string },
  ): { ok: true; noticeId: string; deduped: boolean } | { ok: false; error: string }
  registerPlanTarget?(
    planId: number,
    args: {
      key: string
      path: string
      kind?: PlanTargetKind
      note?: string
      baseline?: PlanTargetBaseline
    },
  ): { ok: true; target: PlanTargetRecord } | { ok: false; error: string }
  removePlanTarget?(
    planId: number,
    args: { key: string },
  ): { ok: true; removed: boolean } | { ok: false; error: string }
  setPlanHookContext?(
    planId: number,
    args: { vars: Record<string, string>; merge?: boolean },
  ): { ok: true; vars: Record<string, string> } | { ok: false; error: string }
  proposePlanHook?(
    planId: number,
    args: {
      id: string
      name: string
      command: string
      cwd?: string
      timeoutMs?: number
      on?: HookEvent[]
      visibility?: HookVisibility
      priority?: number
      vars?: Record<string, string>
    },
  ): { ok: true; hookId: string; requiresApproval: true } | { ok: false; error: string }
  recordGuardEvent?(
    kind:
      | 'guard.prose_question_blocked'
      | 'guard.prose_question_nudged'
      | 'guard.prose_question_bypassed'
      | 'guard.question_missing_context',
    meta: { planId: number; reason: string },
  ): void
  recordActivity(planId: number, turnId: string, kind: string, text: string): void
  searchConversation?(
    planId: number,
    args: {
      query: string
      since?: string | number
      until?: string | number
      speaker?: 'person' | 'role' | 'router'
      limit?: number
      offset?: number
      relaxed?: boolean
    },
  ): ConversationSearchResult
  readConversation?(
    planId: number,
    args: { id: number; around?: number; offset?: number; maxChars?: number },
  ): ConversationReadResult
  sessionStarted?(planId: number, card: PlanCardEvent): void
  sessionEnded?(planId: number, card: PlanCardEvent): void
  sessionFailed?(
    planId: number,
    info: { card: PlanCardEvent; reason: string; detail?: string },
  ): void
}

export interface PlanSessions {
  bind(engine: PlanEngine): void
  send(card: PlanCardEvent): Promise<void>
  updateRoles?(roles: RoleConfig[]): void
  inspectContext?(planId: number): Promise<LiveSessionContextMetrics | undefined>
  cancel?(planId: number): Promise<void>
  close?(): Promise<void>
}

export class ScriptedPlanSessions implements PlanSessions {
  private engine: PlanEngine | undefined
  readonly received: PlanCardEvent[] = []
  updateRoles?: (roles: RoleConfig[]) => void
  private handler: (engine: PlanEngine, card: PlanCardEvent) => Promise<void> | void

  constructor(handler: (engine: PlanEngine, card: PlanCardEvent) => Promise<void> | void) {
    this.handler = handler
  }

  bind(engine: PlanEngine): void {
    this.engine = engine
  }

  async send(card: PlanCardEvent): Promise<void> {
    this.received.push(card)
    if (!this.engine) throw new Error('ScriptedPlanSessions not bound')
    this.engine.sessionStarted?.(card.planId, card)
    try {
      await this.handler(this.engine, card)
      this.engine.sessionEnded?.(card.planId, card)
    } catch (err) {
      this.engine.sessionFailed?.(card.planId, {
        card,
        reason: 'script_error',
        detail: err instanceof Error ? err.message : String(err),
      })
      throw err
    }
  }
}

export async function runPlanCard(c: Ctx, payload: PlanCardEvent): Promise<void> {
  if (!c.planSessions) return
  await c.planSessions.send(payload)
}

export function failPlanCard(c: Ctx, payload: PlanCardEvent, err: unknown): void {
  const detail = err instanceof Error ? err.message : String(err)
  emitPlanSessionFallback(c, payload, `PlanSession 执行失败：${detail}`)
}

function isPlanDispatchAllowed(statusCode: number): boolean {
  const st = planStatusFromCode(statusCode)
  return st === 'executing' || st === 'needs_attention' || st === 'pending_acceptance'
}

/** Re-exports a Plan whose document is mirrored into its project, after the DB commit. */
export function exportSyncedPlanDoc(c: Ctx, planId: number): void {
  const row = getPlanById(c.db, planId)
  if (!row?.syncToProjectFile) return
  try {
    exportPlanToProjectFile(
      c,
      planId,
      { login: row.initiator, admin: true },
      { writeToProject: true },
    )
  } catch {
    // Non-fatal post-commit export; the DB stays the source of truth.
  }
}

function markPlanTurnActed(c: Ctx, planId: number): void {
  setState(c.db, `plan_turn_acted:${planId}`, '1')
}

function emitPlanSessionFallback(c: Ctx, card: PlanCardEvent, message: string): void {
  const planId = card.planId
  const row = getPlanById(c.db, planId)
  if (!row) return
  const speakerRole =
    resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? undefined
  appendConversation(
    c.db,
    c.now,
    {
      speaker: 'router',
      author: speakerRole ?? 'superagent',
      ...(speakerRole ? { role: speakerRole } : {}),
      planId,
      to: planConversationScope(planId),
      origin: 'system',
      originMeta: { sourceKind: 'system', planId },
      status: 'failed',
      text: message,
    },
    c.notifyChange,
  )
  const isBlockingChild =
    card.kind === 'child_report' && (card.status !== 'ready' || card.needsPerson)
  if (isBlockingChild || card.kind === 'human_message' || card.kind === 'question_answered') {
    sendScopedNotification(c, {
      target: { kind: 'main' },
      allowedTargets: [{ kind: 'main' }],
      kind: 'attention',
      text: message,
      speaker: 'router',
      author: speakerRole ?? 'superagent',
      role: speakerRole,
      planId,
      ...(card.kind === 'child_report' ? { ticketId: card.ticketId } : {}),
      needsPerson: true,
    })
  }
}

function planSessionBridgeOwner(planId: number): SessionBridgeOwner {
  return {
    ownerKind: 'plan',
    ownerId: String(planId),
    target: { kind: 'plan', planId },
    createdBy: `plan:${planId}`,
    notFoundTarget: `plan #${planId}`,
    notifyChange: { kind: 'watches', planId },
  }
}

export function planEngine(c: Ctx, onStateChanged?: () => void): PlanEngine {
  const kickAsync = onStateChanged ? () => queueMicrotask(onStateChanged) : undefined
  /** The card each Plan's current turn was woken by, so `plan_context` can point at it explicitly. */
  const activeCards = new Map<number, PlanCardEvent>()
  const noteSeenState = new Map<number, { revision: string; turnsSinceEmit: number }>()
  const scopeForPlan = (planId: number) => {
    const row = getPlanById(c.db, planId)
    if (!row) return null
    const effRole = resolveEffectiveOrchestratorRole(c, row)
    const proj = findProjectByRef(c.projects, { id: row.projectId, name: row.projectName })
    return {
      row,
      roleName: effRole?.name ?? row.orchestratorRole ?? undefined,
      projectName: proj?.name ?? row.projectName ?? undefined,
    }
  }
  return {
    planSessionMeta(planId: number) {
      const row = getPlanById(c.db, planId)
      if (!row) return null
      const role = resolveEffectiveOrchestratorRole(c, row)
      const proj = findProjectByRef(c.projects, { id: row.projectId, name: row.projectName })
      return {
        planId: row.id,
        sessionId: row.sessionId ?? `plan_sess_${row.id}`,
        ...(role ? { orchestratorRole: role } : {}),
        ...(proj?.kind === 'local' && proj.path ? { workspaceDir: proj.path } : {}),
      }
    },

    allowedNotifyTargets(planId: number): NotifyTarget[] {
      return [{ kind: 'plan', planId }, { kind: 'main' }]
    },

    isReadOnly(planId: number): boolean {
      const row = getPlanById(c.db, planId)
      if (!row) return true
      const status = planStatusFromCode(row.status)
      return !(
        status === 'executing' ||
        status === 'needs_attention' ||
        status === 'pending_acceptance'
      )
    },

    planContext(planId: number): PlanContextPayload | { error: string } {
      const detail = getPlanDetail(c, planId)
      if (!detail) return { error: `no such plan ${planId}` }
      const row = getPlanById(c.db, planId)!
      const effRole = resolveEffectiveOrchestratorRole(c, row)
      const convPage = readConversationPage(c.db, {
        to: planConversationScope(planId),
        limit: PLAN_CONTEXT_CONVERSATION_LIMIT,
        projects: c.projects,
      })
      const childTickets = detail.tasks.map((t) => {
        const step = detail.steps.find((s) => s.ticketId === t.id)
        const latestRep = getLatestNonProgressReport(c.db, t.id)
        return {
          id: t.id,
          title: t.title ?? t.shortName,
          phase: t.phase,
          ...(t.role ? { role: t.role } : {}),
          ...(step ? { stepKey: step.stepKey } : {}),
          waitingAttempts: getPlanLeadAttempts(c, t.id),
          ...(latestRep ? { lastReportId: latestRep.id } : {}),
        }
      })
      const {
        artifacts: _artifacts,
        stepReports: _stepReports,
        timeline: _timeline,
        roleDetails: _roleDetails,
        hooks: _hooks,
        hookRuns: _hookRuns,
        targets: rawTargets,
        hookVars: rawHookVars,
        ...plan
      } = detail
      const card = activeCards.get(planId)
      const message =
        card?.kind === 'human_message' ? conversationItemById(c.db, card.messageId) : undefined
      const answeredCard =
        card?.kind === 'question_answered' ? readQuestionCard(c.db, card.questionId) : undefined
      const noticeRec =
        card?.kind === 'session_notice' ? getSessionNoticeById(c.db, card.noticeId) : null
      const sessionNotice = noticeRec
        ? {
            id: noticeRec.id,
            sourceKind: noticeRec.sourceKind,
            ...(noticeRec.sourceRef ? { sourceRef: noticeRec.sourceRef } : {}),
            sender: noticeRec.sender,
            topic: noticeRec.topic,
            title: noticeRec.title,
            body: noticeRec.body,
            depth: noticeRec.depth,
            status: noticeRec.status,
            meta: noticeRec.meta,
          }
        : undefined
      const availableMcps = c.integrations
        ? c.integrations
            .list()
            .filter((i) => i.kind === 'mcp')
            .map((i) => ({
              id: i.id,
              name: i.name,
              enabled: i.enabled,
              accessMode: (i.settings.accessMode === 'read_write'
                ? 'read_write'
                : 'read_only') as McpAccessMode,
              granted: Boolean(effRole?.mcpServers?.includes(i.id)),
              toolCount: i.status.discoveredTools?.length ?? 0,
              state: i.status.state,
            }))
        : undefined
      const declined = answeredCard?.status === 'declined'
      const questionAnswer =
        answeredCard && (answeredCard.answers?.length || declined)
          ? {
              questionId: answeredCard.questionId,
              ...(answeredCard.title ? { title: answeredCard.title } : {}),
              questions: answeredCard.questions,
              answers: answeredCard.answers ?? [],
              ...(answeredCard.answeredBy ? { answeredBy: answeredCard.answeredBy } : {}),
              ...(typeof answeredCard.answeredAt === 'number'
                ? { answeredAt: answeredCard.answeredAt }
                : {}),
              ...(declined
                ? {
                    declined: true,
                    ...(answeredCard.declineReason ? { reason: answeredCard.declineReason } : {}),
                  }
                : {}),
            }
          : undefined
      const projMatch = findProjectByRef(c.projects, { id: row.projectId, name: row.projectName })
      const resolvedMem = resolveEffectiveMemories(
        c.db,
        {
          planId,
          project: projMatch?.name ?? row.projectName ?? undefined,
          role: effRole?.name ?? row.orchestratorRole ?? undefined,
        },
        c.now(),
      )
      const fullNotes = formatMemoryNotesPayload(resolvedMem)
      const seenNotes = noteSeenState.get(planId)
      let memoryNotes: PlanContextMemoryNotes | undefined
      if (fullNotes.count === 0) {
        noteSeenState.delete(planId)
      } else if (
        seenNotes &&
        seenNotes.revision === fullNotes.revision &&
        seenNotes.turnsSinceEmit < 8
      ) {
        noteSeenState.set(planId, {
          revision: fullNotes.revision,
          turnsSinceEmit: seenNotes.turnsSinceEmit + 1,
        })
        memoryNotes = { revision: fullNotes.revision, count: fullNotes.count, unchanged: true }
      } else {
        noteSeenState.set(planId, { revision: fullNotes.revision, turnsSinceEmit: 0 })
        memoryNotes = fullNotes
      }
      return {
        ...(card
          ? {
              trigger: {
                card,
                ...(message
                  ? {
                      message: {
                        id: message.id,
                        speaker: message.speaker,
                        author: message.author,
                        text: message.text,
                        at: message.at,
                        ...(typeof message.replyToId === 'number'
                          ? { replyToId: message.replyToId }
                          : {}),
                        ...(message.replyTo ? { replyTo: message.replyTo } : {}),
                      },
                    }
                  : {}),
                ...(questionAnswer ? { questionAnswer } : {}),
                ...(sessionNotice ? { sessionNotice } : {}),
              },
            }
          : {}),
        ...(availableMcps?.length ? { availableMcps } : {}),
        recentConversation: convPage.items.map((i) => {
          const truncated = i.text.length > PLAN_CONTEXT_CONVERSATION_TEXT_CHARS
          return {
            id: i.id,
            speaker: i.speaker,
            author: i.author,
            ...(i.origin ? { origin: i.origin } : {}),
            ...(i.originMeta?.stepKey ? { stepKey: i.originMeta.stepKey } : {}),
            ...(i.role ? { role: i.role } : {}),
            ...(i.ticketId ? { ticketId: i.ticketId } : {}),
            text: truncated ? `${i.text.slice(0, PLAN_CONTEXT_CONVERSATION_TEXT_CHARS)}…` : i.text,
            chars: i.text.length,
            ...(truncated ? { truncated: true } : {}),
            at: i.at,
            ...(i.images?.length ? { imageCount: i.images.length } : {}),
          }
        }),
        childTickets,
        plan,
        ...(rawTargets?.length
          ? {
              targets: rawTargets.map((t) => ({
                key: t.key,
                path: t.path,
                kind: t.kind,
                ...(t.note ? { note: t.note } : {}),
                ...(t.baseline ? { baseline: t.baseline } : {}),
              })),
            }
          : {}),
        ...(rawHookVars && Object.keys(rawHookVars).length > 0 ? { hookVars: rawHookVars } : {}),
        ...(memoryNotes ? { memoryNotes } : {}),
        sessionId: detail.sessionId,
        ...((effRole?.name ?? detail.orchestratorRole)
          ? { orchestratorRole: effRole?.name ?? detail.orchestratorRole }
          : {}),
        allowedNotifyTargets: [{ kind: 'plan', planId }, { kind: 'main' }],
        isReadOnly: this.isReadOnly(planId),
      }
    },

    readReport(planId: number, reportId: number) {
      const row = getReportWithTicketPlan(c.db, reportId)
      if (!row) return { error: `no such report ${reportId}` }
      if (row.planId !== planId)
        return { error: `report ${reportId} does not belong to plan ${planId}` }
      return {
        reportId: row.id,
        ticketId: row.ticketId,
        status: row.status,
        at: row.at,
        data: JSON.parse(row.data),
      }
    },

    inspectTask(planId: number, ticketId: string) {
      return inspectScopedTicket(c, { kind: 'plan', planId }, ticketId)
    },

    dispatchTask(planId: number, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      if (!isPlanDispatchAllowed(row.status)) {
        return {
          ok: false,
          error: `cannot dispatch_task while plan is in ${planStatusFromCode(row.status)} status; human approval is required first`,
        }
      }
      const res = dispatchScopedTicket(
        c,
        { kind: 'plan', planId },
        { ...args, initiator: row.initiator },
      )
      if (res.ok) {
        markPlanTurnActed(c, planId)
        kickAsync?.()
      }
      return res
    },

    continueTask(planId: number, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      if (!isPlanDispatchAllowed(row.status)) {
        return {
          ok: false,
          error: `cannot continue_task while plan is in ${planStatusFromCode(row.status)} status; human approval is required first`,
        }
      }
      const ticketRow = getTicketLifecycle(c.db, args.ticketId)
      if (!ticketRow) return { ok: false, error: `no such ticket ${args.ticketId}` }
      if (ticketRow.planId !== planId)
        return { ok: false, error: `ticket ${args.ticketId} does not belong to plan ${planId}` }

      const isWaiting = ticketRow.phase === 'person/answer'
      if (isWaiting) {
        const attempts = getPlanLeadAttempts(c, args.ticketId)
        if (attempts >= MAX_PLAN_LEAD_CONTINUES) {
          return {
            ok: false,
            error: `Lead-First auto-continue cap (${MAX_PLAN_LEAD_CONTINUES}) reached for waiting ticket ${args.ticketId}; escalate to the human via notify({ target: { kind: "main" }, kind: "attention", needsPerson: true, ticketId: "${args.ticketId}", text: "..." })`,
          }
        }
        setPlanLeadAttempts(c, args.ticketId, attempts + 1)
      }

      const effRole =
        resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? `plan:${planId}`
      const res = continueScopedTicket(c, { kind: 'plan', planId }, { ...args, actor: effRole })
      if (res.ok) {
        markPlanTurnActed(c, planId)
        kickAsync?.()
      }
      return res
    },

    executeSteps(planId: number, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      if (!isPlanDispatchAllowed(row.status)) {
        return {
          ok: false,
          error: `cannot execute_steps while plan is in ${planStatusFromCode(row.status)} status; human approval is required first`,
        }
      }
      const res = executePlan(c, planId, {
        mode: args.mode ?? 'auto',
        stepKeys: args.stepKeys,
        roleOverrides: args.roleOverrides,
        by: { login: row.initiator, admin: true },
        notifyPlanSession: false,
      })
      if (!res.ok) return { ok: false, error: res.error }
      markPlanTurnActed(c, planId)
      kickAsync?.()
      return {
        ok: true,
        createdTicketIds: res.result.createdTicketIds,
        startedTicketIds: res.result.startedTicketIds,
        backlogTicketIds: res.result.backlogTicketIds,
      }
    },

    startBacklog(planId: number, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      if (!isPlanDispatchAllowed(row.status)) {
        return {
          ok: false,
          error: `cannot start_backlog while plan is in ${planStatusFromCode(row.status)} status`,
        }
      }
      const res = startPlanBacklog(c, planId, {
        ticketIds: args.ticketIds,
        by: { login: row.initiator, admin: true },
      })
      if (!res.ok) return { ok: false, error: res.error }
      markPlanTurnActed(c, planId)
      kickAsync?.()
      return { ok: true, startedTicketIds: res.startedTicketIds }
    },

    stopTask(planId: number, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      const res = stopScopedTicket(c, { kind: 'plan', planId }, { ...args, actor: row.initiator })
      if (res.ok) {
        markPlanTurnActed(c, planId)
        kickAsync?.()
      }
      return res
    },

    closeTask(planId: number, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      if (!isPlanDispatchAllowed(row.status)) {
        return {
          ok: false,
          error: `cannot close_task while plan is in ${planStatusFromCode(row.status)} status; human approval is required first`,
        }
      }
      const effRole =
        resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? `plan:${planId}`
      const res = closeScopedTicket(
        c,
        { kind: 'plan', planId },
        {
          ticketId: String(args.ticketId ?? '').trim(),
          reason: args.reason,
          actor: effRole,
        },
      )
      if (res.ok) {
        markPlanTurnActed(c, planId)
        kickAsync?.()
      }
      return res
    },

    updatePlan(planId: number, args) {
      const row = getPlanById(c.db, planId)
      const status = row ? planStatusFromCode(row.status) : undefined
      const isLive = status === 'executing' || status === 'needs_attention'
      const byRole = row
        ? (resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? undefined)
        : undefined
      const res = updatePlanInExecution(c, planId, args, byRole)
      if (!res.ok) return res
      markPlanTurnActed(c, planId)
      kickAsync?.()
      if (isLive && args.changeSummary?.trim()) {
        return {
          ...res,
          hostNotifiedChannels: [planConversationScope(planId)],
          hint: 'Host already emitted a planChangeReceipt in plan channel; do not call notify() just to repeat the change summary.',
        }
      }
      return res
    },

    setPlanSteps(planId: number, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      const status = planStatusFromCode(row.status)
      const isLive =
        status === 'executing' || status === 'needs_attention' || status === 'pending_acceptance'
      const cleanSummary = args.changeSummary?.trim()
      if (isLive && !cleanSummary) {
        return {
          ok: false,
          error: 'changeSummary is required when calling set_plan_steps during execution',
        }
      }
      const byRole =
        resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? undefined
      const res = setPlanSteps(c, planId, args.steps, {
        requireDrafting: false,
        ...(isLive && cleanSummary ? { changeSummary: cleanSummary, byRole } : {}),
      })
      if (!res.ok) return res
      markPlanTurnActed(c, planId)
      kickAsync?.()
      return {
        ok: true,
        planId,
        stepCount: res.stepCount,
        ...(res.emittedReceipt
          ? {
              hostNotifiedChannels: [planConversationScope(planId)],
              hint: 'Host already emitted a planChangeReceipt in plan channel; do not call notify() just to repeat the change summary.',
            }
          : {}),
      }
    },

    patchPlanStep(planId: number, args) {
      const row = getPlanById(c.db, planId)
      const status = row ? planStatusFromCode(row.status) : undefined
      const isLive =
        status === 'executing' || status === 'needs_attention' || status === 'pending_acceptance'
      const byRole = row
        ? (resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? undefined)
        : undefined
      const res = patchPlanStepInExecution(
        c,
        planId,
        args.stepKey,
        {
          ...(args.title !== undefined ? { title: args.title } : {}),
          ...(args.description !== undefined ? { description: args.description } : {}),
          ...(args.role !== undefined ? { role: args.role } : {}),
          ...(args.dependsOn !== undefined ? { dependsOn: args.dependsOn } : {}),
        },
        args.changeSummary,
        byRole,
      )
      if (!res.ok) return res
      markPlanTurnActed(c, planId)
      kickAsync?.()
      if (isLive && args.changeSummary?.trim()) {
        return {
          ...res,
          hostNotifiedChannels: [planConversationScope(planId)],
          hint: 'Host already emitted a planChangeReceipt in plan channel; do not call notify() just to repeat the change summary.',
        }
      }
      return res
    },

    submitPlan(planId: number, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      const byRole =
        resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? 'orchestrator'
      const res = submitPlanDraft(c, planId, byRole, args)
      if (!res.ok) return { ok: false, error: res.error }
      const submitText =
        args?.summary?.trim() || `计划「${row.title}」（@plan:${row.slug}）已起草完成并提交审批。`
      appendConversation(
        c.db,
        c.now,
        {
          speaker: 'role',
          author: byRole,
          role: byRole,
          planId,
          to: 'main',
          origin: 'forwarded',
          originMeta: {
            sourceKind: 'plan',
            planId,
            planSlug: row.slug,
            role: byRole,
          },
          planCard: res.card,
          text: submitText,
        },
        c.notifyChange,
      )
      enqueuePlanExternalReply(
        c,
        planId,
        `${submitText}\n\n请回复「批准执行」以启动，或直接回复修改意见。`,
      )
      markPlanTurnActed(c, planId)
      kickAsync?.()
      return {
        ok: true,
        planId,
        hostNotifiedChannels: ['main'],
        hint: 'Host already posted the plan approval card to main; do not call notify(main) to repeat it.',
      }
    },

    requestPlanReapproval(planId: number, args) {
      const row = getPlanById(c.db, planId)
      const byRole = row
        ? (resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? undefined)
        : undefined
      const res = requestPlanReapproval(c, planId, { ...args, byRole })
      if (!res.ok) return res
      markPlanTurnActed(c, planId)
      kickAsync?.()
      return {
        ...res,
        hostNotifiedChannels: [planConversationScope(planId), 'main'],
        hint: 'Host already posted the re-approval receipt in plan channel and approval card in main; do not call notify() to repeat the same announcement.',
      }
    },

    completePlanForAcceptance(planId: number, args) {
      const row = getPlanById(c.db, planId)
      const byRole = row
        ? (resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? undefined)
        : undefined
      const res = completePlanForAcceptance(c, planId, { ...args, byRole })
      if (!res.ok) return res
      markPlanTurnActed(c, planId)
      kickAsync?.()
      return {
        ...res,
        hostNotifiedChannels: ['main'],
        hint: 'Host already posted the acceptance card to main; do not call notify(main) to repeat it.',
      }
    },

    publishArtifact(planId: number, args: PublishPlanArtifactInput) {
      const row = getPlanById(c.db, planId)
      const byRole = row
        ? (resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? undefined)
        : undefined
      const res = publishPlanArtifact(c, planId, { ...args, byRole })
      if (res.ok) {
        markPlanTurnActed(c, planId)
        kickAsync?.()
      }
      return res
    },

    removeArtifact(planId: number, args: { key: string }) {
      const res = removePlanArtifact(c, planId, args.key)
      if (res.ok) {
        markPlanTurnActed(c, planId)
        kickAsync?.()
      }
      return res
    },

    notify(planId: number, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      const byRole =
        resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? undefined
      const card = activeCards.get(planId)
      const wokenByExternal =
        card?.kind === 'human_message'
          ? isExternalSourceName(conversationItemById(c.db, card.messageId)?.source)
          : card?.kind === 'start_draft' || card?.kind === 'approval_granted'
            ? isExternalSourceName(
                card.triggerId
                  ? getTriggerRecord(c.db, card.triggerId)?.trigger?.source
                  : undefined,
              )
            : card?.kind === 'plan_submitted'
              ? Boolean(resolvePlanExternalChannel(c, planId))
              : false
      const res = sendScopedNotification(c, {
        target: args.target,
        allowedTargets: [{ kind: 'plan', planId }, { kind: 'main' }],
        kind: args.kind,
        text: args.text,
        speaker: 'role',
        author: byRole ?? 'orchestrator',
        role: byRole,
        planId,
        ...(args.ticketId ? { ticketId: args.ticketId } : {}),
        ...(args.needsPerson !== undefined ? { needsPerson: args.needsPerson } : {}),
        mirrorToExternal: wokenByExternal,
      })
      if (res.ok) {
        markPlanTurnActed(c, planId)
        kickAsync?.()
      }
      return res
    },

    askUserQuestion(
      planId: number,
      args: { target?: 'plan' | 'main' } & AskUserQuestionInput,
    ):
      | { ok: true; questionId: string; status: 'pending'; channels: string[] }
      | { ok: false; error: string } {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      const normalized = normalizeQuestionItems(args.questions)
      if (!normalized.ok) return { ok: false, error: normalized.error }
      const target: 'plan' | 'main' = args.target === 'main' ? 'main' : 'plan'
      const planScope = planConversationScope(planId)
      const channelTo = target === 'main' ? 'main' : planScope
      const byRole =
        resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? 'orchestrator'
      const channels: string[] = [planScope]
      const card = tx(c.db, () => {
        dismissPendingHumanQuestionsForPlanInTx(c, planId, 'superseded')
        const created = createUserQuestionInTx(c, {
          callerKind: 'plan',
          role: byRole,
          planId,
          planSlug: row.slug,
          channelTo,
          initiator: row.initiator,
          title: args.title,
          context: args.context,
          relatedTicketIds: args.relatedTicketIds,
          whyBlocked: args.whyBlocked,
          questions: normalized.items,
        })
        const summaryText = formatQuestionSummaryText(created)
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'role',
            author: byRole,
            role: byRole,
            planId,
            to: planScope,
            origin: 'direct',
            status: 'waiting',
            questionCard: created,
            text: summaryText,
          },
          c.notifyChange,
        )
        enqueuePlanExternalReply(c, planId, formatQuestionPlainText(created))
        if (target === 'main') {
          channels.push('main')
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'role',
              author: byRole,
              role: byRole,
              planId,
              to: 'main',
              origin: 'forwarded',
              originMeta: {
                sourceKind: 'plan',
                planId,
                planSlug: row.slug,
                role: byRole,
              },
              status: 'waiting',
              questionCard: created,
              text: summaryText,
            },
            c.notifyChange,
          )
        }
        journal(
          c,
          'question.asked',
          {},
          {
            questionId: created.questionId,
            callerKind: 'plan',
            planId,
            target,
            count: created.questions.length,
            hasContext: Boolean(created.context),
          },
        )
        c.notifyChange?.({
          kind: 'question',
          questionId: created.questionId,
          planId,
          to: channelTo,
        })
        c.notifyChange?.({ kind: 'plan', planId })
        return created
      })
      markPlanTurnActed(c, planId)
      kickAsync?.()
      return { ok: true, questionId: card.questionId, status: 'pending', channels }
    },

    askAgentQuestion(planId: number, args: AskUserQuestionInput) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      const status = planStatusFromCode(row.status)
      if (
        status !== 'drafting' &&
        status !== 'pending_review' &&
        !isPlanDispatchAllowed(row.status)
      ) {
        return { ok: false, error: `a ${status} Plan has no open questions to ask the Router` }
      }
      const normalized = normalizeQuestionItems(args.questions)
      if (!normalized.ok) return { ok: false, error: normalized.error }
      if (hasDeclinedAgentQuestion(c.db, planId, normalized.items)) {
        return {
          ok: false,
          error:
            'the Router already declined this question for this Plan; proceed with what you have or ask the person with ask_user_question instead of asking again',
        }
      }
      const planScope = planConversationScope(planId)
      const byRole =
        resolveEffectiveOrchestratorRole(c, row)?.name ?? row.orchestratorRole ?? 'orchestrator'
      const threadId = `internal:agent_question:${planId}`
      const card = tx(c.db, () => {
        const created = createUserQuestionInTx(c, {
          callerKind: 'plan',
          role: byRole,
          planId,
          planSlug: row.slug,
          channelTo: planScope,
          initiator: row.initiator,
          title: args.title,
          context: args.context,
          relatedTicketIds: args.relatedTicketIds,
          questions: normalized.items,
          targetKind: 'router',
        })
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'role',
            author: byRole,
            role: byRole,
            planId,
            to: planScope,
            origin: 'direct',
            status: 'waiting',
            questionCard: created,
            text: formatQuestionSummaryText(created),
          },
          c.notifyChange,
        )
        // Queued directly, never through the intake Gate: only this path can create a trigger
        // carrying `agentQuestionId`, so no external source can forge one to skip Policy rules.
        const trigger: Trigger = {
          id: `agent_question:${created.questionId}`,
          source: 'internal',
          kind: 'message',
          threadId,
          threadUrl: `superagent://question/${created.questionId}`,
          guidance:
            'The PlanSession of this Plan asks the Router a question. Read it with eval (agentQuestion), then answer_agent_question or decline_agent_question. Do not reply to the person and do not open a Ticket.',
          actor: { login: `plan:${planId}`, human: false },
          addressed: null,
          text: formatQuestionPlainText(created),
          channel: { source: 'internal', thread: threadId },
          meta: { agentQuestionId: created.questionId, to: planScope },
        }
        insertTriggerRow(c.db, {
          id: trigger.id,
          threadId: trigger.threadId,
          trigger,
          disposition: 'queued',
          reason: null,
          receivedAt: c.now(),
        })
        enqueueEffect(c, 'eval', { triggerId: trigger.id })
        journal(
          c,
          'question.asked',
          {},
          {
            questionId: created.questionId,
            callerKind: 'plan',
            planId,
            target: 'router',
            count: created.questions.length,
            hasContext: Boolean(created.context),
          },
        )
        c.notifyChange?.({
          kind: 'question',
          questionId: created.questionId,
          planId,
          to: planScope,
        })
        c.notifyChange?.({ kind: 'plan', planId })
        return created
      })
      markPlanTurnActed(c, planId)
      kickAsync?.()
      return { ok: true, questionId: card.questionId, status: 'pending', channel: planScope }
    },

    appendPlanDecision(
      planId: number,
      args: { question: string; answer: string; source?: 'router' | 'person' },
    ) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      const question = args.question?.trim()
      const answer = args.answer?.trim()
      if (!question || !answer) return { ok: false, error: 'question and answer are required' }
      tx(c.db, () =>
        appendPlanDecisionInTx(c, planId, {
          question,
          answer,
          source: args.source === 'person' ? '人工' : 'Router',
        }),
      )
      exportSyncedPlanDoc(c, planId)
      return { ok: true, planId }
    },

    confirmedMemorySection(planId: number): string | undefined {
      const meta = scopeForPlan(planId)
      if (!meta) return undefined
      const resolved = resolveEffectiveMemories(
        c.db,
        { planId, project: meta.projectName, role: meta.roleName },
        c.now(),
      )
      const formatted = formatConfirmedMemoryAdaptiveText(resolved)
      return formatted || undefined
    },

    saveMemory(
      planId: number,
      args: {
        scopeKind: 'plan' | 'role' | 'project'
        key: string
        abstract: string
        content?: string
      },
    ) {
      const meta = scopeForPlan(planId)
      if (!meta) return { ok: false as const, error: `no such plan ${planId}` }
      const scopeKind = args.scopeKind
      let scopeId = ''
      if (scopeKind === 'plan') {
        scopeId = String(planId)
      } else if (scopeKind === 'role') {
        scopeId = meta.roleName ?? ''
        if (!scopeId)
          return {
            ok: false as const,
            error: 'this Plan has no orchestrator role to scope memory to',
          }
      } else if (scopeKind === 'project') {
        scopeId = meta.projectName ?? ''
        if (!scopeId) return { ok: false as const, error: 'this Plan is not bound to a project' }
      } else {
        return {
          ok: false as const,
          error: 'PlanSession save_memory scopeKind must be "plan", "role", or "project"',
        }
      }
      const res = saveMemory(c, {
        horizon: scopeKind === 'plan' ? 'short' : 'long',
        scopeKind,
        scopeId,
        trust: 'note',
        key: args.key,
        abstract: args.abstract,
        content: args.content,
        sourceKind: 'agent',
        sourceRef: `plan:${planId}`,
        createdBy: meta.roleName ?? 'orchestrator',
      })
      if (!res.ok) return { ok: false as const, error: res.error }
      kickAsync?.()
      return { ok: true as const, memory: res.memory }
    },

    readMemory(planId: number, args: { id?: number; key?: string }) {
      const meta = scopeForPlan(planId)
      if (!meta) return { ok: false as const, error: `no such plan ${planId}` }
      return readVisibleMemory(
        c.db,
        { planId, project: meta.projectName, role: meta.roleName },
        args,
        c.now(),
      )
    },

    listMemories(
      planId: number,
      args?: {
        scopeKind?: MemoryScopeKind
        keyPrefix?: string
        query?: string
        includeArchived?: boolean
      },
    ) {
      const meta = scopeForPlan(planId)
      if (!meta) return { error: `no such plan ${planId}` }
      return {
        items: listVisibleMemories(
          c.db,
          { planId, project: meta.projectName, role: meta.roleName },
          args,
        ),
      }
    },

    forgetMemory(planId: number, args: { id: number }) {
      const meta = scopeForPlan(planId)
      if (!meta) return { ok: false as const, error: `no such plan ${planId}` }
      const visible = readVisibleMemory(
        c.db,
        { planId, project: meta.projectName, role: meta.roleName },
        { id: args.id },
        c.now(),
      )
      if (!visible.ok) return visible
      const res = deleteMemory(c, args.id, meta.roleName ?? 'orchestrator', {
        forbidConfirmed: true,
      })
      if (!res.ok) return { ok: false as const, error: res.error }
      kickAsync?.()
      return res
    },

    proposeMemoryPromotion(
      planId: number,
      args: {
        sourceMemoryId?: number
        targetScopeKind: Exclude<MemoryScopeKind, 'plan'>
        targetScopeId?: string
        key: string
        abstract: string
        content?: string
        reason?: string
      },
    ) {
      const meta = scopeForPlan(planId)
      if (!meta) return { ok: false as const, error: `no such plan ${planId}` }
      const targetKind = args.targetScopeKind
      if (!MEMORY_LONG_TARGET_SCOPES.includes(targetKind)) {
        return {
          ok: false as const,
          error: `targetScopeKind must be one of: ${MEMORY_LONG_TARGET_SCOPES.join(', ')}`,
        }
      }
      let targetScopeId = args.targetScopeId?.trim()
      if (targetKind === 'global') {
        targetScopeId = ''
      } else if (!targetScopeId) {
        if (targetKind === 'project') targetScopeId = meta.projectName
        else if (targetKind === 'role') targetScopeId = meta.roleName
      }
      const res = proposeMemoryPromotion(c, {
        sourceMemoryId: args.sourceMemoryId,
        planId,
        targetScopeKind: targetKind,
        targetScopeId,
        key: args.key,
        abstract: args.abstract,
        content: args.content,
        reason: args.reason,
        by: meta.roleName ?? 'orchestrator',
      })
      if (!res.ok) return { ok: false as const, error: res.error }
      kickAsync?.()
      return { ok: true as const, memory: res.memory }
    },

    hasPendingQuestion(planId: number): boolean {
      return hasPendingHumanQuestionForPlan(c.db, planId)
    },

    mcpBridge(): McpSessionBridge | undefined {
      return createMcpSessionBridge(c)
    },

    requestMcpAccess(planId, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      const effRole = resolveEffectiveOrchestratorRole(c, row)
      return requestSessionMcpAccess(c, args, {
        triggerId: (id, now) => `plan:${planId}:mcp_req:${id}:${now}`,
        actor: row.initiator,
        summary: (name) => `Plan #${planId} 申请外部接入权限：${name}`,
        grantToRole: effRole?.name,
        payload: { planId },
        planId,
        onMutated() {
          markPlanTurnActed(c, planId)
          kickAsync?.()
        },
      })
    },

    watchExternal(planId, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      return watchSessionExternal(c, planSessionBridgeOwner(planId), args, {
        onMutated: () => markPlanTurnActed(c, planId),
      })
    },

    unwatchExternal(planId, args) {
      return unwatchSessionExternal(c, planSessionBridgeOwner(planId), args)
    },

    listWatches(planId) {
      return listSessionWatches(c, planSessionBridgeOwner(planId))
    },

    scheduleWakeup(planId, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      return scheduleSessionWakeup(c, planSessionBridgeOwner(planId), args, {
        onMutated: () => markPlanTurnActed(c, planId),
      })
    },

    cancelWakeup(planId, args) {
      return cancelSessionWakeup(c, planSessionBridgeOwner(planId), args)
    },

    proposeCron(planId, args) {
      const row = getPlanById(c.db, planId)
      if (!row) return { ok: false, error: `no such plan ${planId}` }
      if (!c.hooks?.createAgentProposal)
        return { ok: false, error: 'proposal gate unavailable on this hub' }
      let validated: CronJob
      try {
        validated = validateCronJob(
          {
            job: args.job,
            enabled: true,
            ...(args.prompt ? { prompt: args.prompt } : {}),
            ...(args.cron ? { cron: args.cron } : {}),
            ...(args.at ? { at: args.at } : {}),
            ...(args.everyMs !== undefined ? { every_ms: args.everyMs } : {}),
            ...(args.weekdays ? { weekdays: args.weekdays } : {}),
            ...(args.timezone ? { timezone: args.timezone } : {}),
            target: args.targetPlan === false ? { kind: 'ticket' } : { kind: 'plan', planId },
          },
          'cron',
        )
      } catch (e) {
        return { ok: false, error: e instanceof Error ? e.message : String(e) }
      }
      const created = c.hooks.createAgentProposal(c, {
        triggerId: `plan:${planId}:cron_prop:${validated.job}:${c.now()}`,
        actor: row.initiator,
        domain: 'cron',
        action: 'upsert',
        riskLevel: 'L2',
        summary: `Plan #${planId} 提议创建定时任务：${validated.job}`,
        diff: {
          items: [
            { field: 'job', after: validated.job },
            {
              field: 'target',
              after:
                validated.target?.kind === 'plan'
                  ? `plan #${planId}`
                  : (validated.target?.kind ?? 'ticket'),
            },
            ...(validated.cron ? [{ field: 'cron', after: validated.cron }] : []),
            ...(validated.at ? [{ field: 'at', after: validated.at.join(', ') }] : []),
            ...(validated.every_ms
              ? [{ field: 'every_ms', after: String(validated.every_ms) }]
              : []),
          ],
          ...(args.reason ? { warnings: [args.reason.trim().slice(0, 300)] } : {}),
        },
        payload: { job: validated, planId },
        planId,
      })
      if (!created) return { ok: false, error: 'failed to create cron proposal' }
      markPlanTurnActed(c, planId)
      kickAsync?.()
      return { ok: true, proposalId: created.proposalId, status: 'pending' }
    },

    settleNotice(planId, args) {
      const rec = getSessionNoticeById(c.db, args.noticeId)
      if (!rec || rec.target.kind !== 'plan' || rec.target.planId !== planId) {
        return { ok: false, error: `notice ${args.noticeId} not found on plan #${planId}` }
      }
      settleNotice(c, args.noticeId, args.status, args.note)
      markPlanTurnActed(c, planId)
      return { ok: true, status: args.status }
    },

    notifySession(planId, args) {
      const card = activeCards.get(planId)
      const incomingNotice =
        card?.kind === 'session_notice' ? getSessionNoticeById(c.db, card.noticeId) : null
      const depth = (incomingNotice?.depth ?? 0) + 1
      const res = deliverSessionNotice(
        c,
        {
          target: args.target,
          sourceKind: 'session',
          sourceRef: `plan:${planId}`,
          sender: `plan:${planId}`,
          senderTarget: { kind: 'plan', planId },
          topic: args.topic,
          title: args.title,
          body: args.body,
          dedupeKey: args.dedupeKey,
          depth,
        },
        kickAsync,
      )
      return res.ok
        ? { ok: true, noticeId: res.notice.id, deduped: res.deduped === true }
        : { ok: false, error: res.error }
    },

    registerPlanTarget(planId, args) {
      const row = getPlanById(c.db, planId)
      const by = row
        ? (resolveEffectiveOrchestratorRole(c, row)?.name ??
          row.orchestratorRole ??
          `plan:${planId}`)
        : `plan:${planId}`
      const res = registerPlanTargetService(c, planId, args, by)
      if (!res.ok) return { ok: false, error: res.error }
      return { ok: true, target: res.target }
    },

    removePlanTarget(planId, args) {
      const row = getPlanById(c.db, planId)
      const by = row
        ? (resolveEffectiveOrchestratorRole(c, row)?.name ??
          row.orchestratorRole ??
          `plan:${planId}`)
        : `plan:${planId}`
      const res = removePlanTargetService(c, planId, args.key, by)
      if (!res.ok) return { ok: false, error: res.error }
      return { ok: true, removed: res.removed }
    },

    setPlanHookContext(planId, args) {
      const row = getPlanById(c.db, planId)
      const by = row
        ? (resolveEffectiveOrchestratorRole(c, row)?.name ??
          row.orchestratorRole ??
          `plan:${planId}`)
        : `plan:${planId}`
      const res = setPlanHookContextVars(c, planId, args.vars, { merge: args.merge, by })
      if (!res.ok) return { ok: false, error: res.error }
      return { ok: true, vars: res.vars }
    },

    proposePlanHook(planId, args) {
      const row = getPlanById(c.db, planId)
      const by = row
        ? (resolveEffectiveOrchestratorRole(c, row)?.name ??
          row.orchestratorRole ??
          `plan:${planId}`)
        : `plan:${planId}`
      const res = savePlanHookService(
        c,
        planId,
        {
          id: args.id,
          kind: 'custom',
          name: args.name,
          enabled: true,
          on: args.on ?? ['plan.completed'],
          priority: args.priority,
          command: args.command,
          cwd: args.cwd ?? 'project',
          timeoutMs: args.timeoutMs,
          visibility: args.visibility ?? 'summary',
          vars: args.vars,
          source: 'agent',
          approved: false,
        },
        by,
      )
      if (!res.ok) return { ok: false, error: res.error }
      return { ok: true, hookId: res.entry.id, requiresApproval: true }
    },

    recordGuardEvent(kind, meta) {
      journal(c, kind, {}, { surface: 'plan', planId: meta.planId, reason: meta.reason })
    },

    recordActivity(planId: number, turnId: string, kind: string, text: string) {
      appendPlanActivity(c, planId, turnId, kind, text)
    },

    searchConversation(planId, args) {
      return searchPlanConversation(c, planId, args)
    },

    readConversation(planId, args) {
      return readPlanConversation(c, planId, args)
    },

    sessionStarted(planId: number, card: PlanCardEvent) {
      activeCards.set(planId, card)
      if (card.kind === 'recovery') noteSeenState.delete(planId)
      tx(c.db, () => {
        if (
          card.kind === 'human_message' ||
          card.kind === 'question_answered' ||
          card.kind === 'approval_granted'
        ) {
          resetAutoWakeupChain(c.db, 'plan', String(planId))
        }
        setState(c.db, `plan_session_active:${planId}`, '1')
        deleteState(c.db, `plan_turn_acted:${planId}`)
        journal(c, 'plan_session.started', {}, { planId, kind: card.kind })
      })
      c.notifyChange?.({ kind: 'plan', planId })
    },

    sessionEnded(planId: number, card: PlanCardEvent) {
      activeCards.delete(planId)
      tx(c.db, () => {
        deleteState(c.db, `plan_session_active:${planId}`)
        const acted = hasState(c.db, `plan_turn_acted:${planId}`)
        deleteState(c.db, `plan_turn_acted:${planId}`)
        if (!acted) {
          const isBlockingChild =
            card.kind === 'child_report' && (card.status !== 'ready' || card.needsPerson)
          if (
            card.kind === 'human_message' ||
            card.kind === 'question_answered' ||
            isBlockingChild
          ) {
            const fallbackMsg =
              card.kind === 'child_report'
                ? `子工单 ${card.ticketId} 回报 ${card.status}（PlanSession 未输出处理动作，已自动兜底通知）。`
                : 'PlanSession 回合结束但未输出回复，请重试或查看计划详情。'
            emitPlanSessionFallback(c, card, fallbackMsg)
          }
        }
      })
      c.notifyChange?.({ kind: 'plan', planId })
      kickAsync?.()
    },

    sessionFailed(planId: number, info) {
      activeCards.delete(planId)
      tx(c.db, () => {
        deleteState(c.db, `plan_session_active:${planId}`)
        deleteState(c.db, `plan_turn_acted:${planId}`)
        journal(
          c,
          'plan_session.failed',
          {},
          {
            planId,
            kind: info.card.kind,
            reason: info.reason,
            ...(info.detail ? { detail: info.detail } : {}),
          },
        )
        emitPlanSessionFallback(
          c,
          info.card,
          `PlanSession 异常（${info.reason}）${info.detail ? `：${info.detail}` : ''}`,
        )
      })
      c.notifyChange?.({ kind: 'plan', planId })
      kickAsync?.()
    },
  }
}
