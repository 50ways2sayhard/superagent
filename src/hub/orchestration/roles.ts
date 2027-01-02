import type { LiveSessionContextMetrics } from '../session/context-inspect.ts'

function isLocalGuiChannel(
  c: Pick<Ctx, 'sources' | 'resolveDynamicSource'>,
  channel: { source: string },
): boolean {
  return (
    channel.source === 'gui' || Boolean(resolveSource(c, channel.source)?.capabilities?.isLocalGui)
  )
}
// Role layer (§8, §10, §15.3): per-(role, Ticket) sessions between Router and Workers.
// Only IDs, statuses, and code-built metadata travel in RoleCards; untrusted message text
// reaches roles via read-tools (`ticketContext`, `readReport`) and workers via `context.json`.
import type {
  McpAccessMode,
  McpSessionBridge,
  McpSessionServerSummary,
  SessionTarget,
} from '../../domain/integration.ts'
import { deliverSessionNotice, type WatchCondition, type WatchTriggerMode } from './notices.ts'
import {
  cancelSessionWakeup,
  createMcpSessionBridge,
  listSessionWatches,
  requestSessionMcpAccess,
  scheduleSessionWakeup,
  unwatchSessionExternal,
  watchSessionExternal,
  type SessionBridgeOwner,
} from './session-bridge.ts'
import { formatReviewUnplacedNotice } from '../engine/copy.ts'
import { resetAutoWakeupChain } from '../services/wakeups.ts'
import { randomUUID } from 'node:crypto'
import { existsSync, realpathSync, statSync } from 'node:fs'
import { realpath, stat } from 'node:fs/promises'
import { basename, resolve, sep } from 'node:path'
import type { GitDiffTarget } from '../../protocol/git-diff.ts'
import { verifyGitDiffTargets } from '../shared/git-diff.ts'
import { expandHome } from '../../config/path.ts'
import type { Trigger } from '../../domain/trigger.ts'
import {
  isSecretDataClass,
  type ActivityMeta,
  type ContextItem,
  type Deliverable,
} from '../../protocol/assignment.ts'
import { tx } from '../store/db.ts'
import {
  appendTicketActivityIfChanged,
  findActiveAssignmentId,
  getAssignmentForReviewFollowUp,
  getAssignmentForSteer,
  getAssignmentStatusAndRole,
  getLatestWorkAssignmentId,
  getReportStatusAndData,
  getReportWithContext,
  hasActiveWorkAssignment,
  hasAnyWorkAssignment,
  hasSoloBlockingWorkAssignment,
  hasUnreportedActiveWorkAssignment,
  hasWorkerReadyReport,
  insertActivity,
  insertEndedDirectAssignmentWithDepth,
  insertReport,
  listAssignmentsDetailedForTicket,
  listNonProgressReportsForTicket,
  recordAssignmentActivity,
  settleRunningActivities,
} from '../repos/assignments.ts'
import { hasPendingRoleCardEffect } from '../repos/effects.ts'
import { reconcileAgentTodos } from '../repos/todos.ts'
import {
  deleteState,
  getState,
  getStateJson,
  hasState,
  setState,
  setStateJson,
} from '../repos/kv.ts'
import {
  getPlanById,
  getPlanSlug,
  getPlanStepSummary,
  listDraftingPlanIdsByPlanningTicket,
} from '../repos/plans.ts'
import {
  bindInputsToAssignment,
  claimPendingRoleInputs,
  getLatestTicketInput,
  getTicketForRoleContext,
  getTicketMandateRaw,
  getTicketScopeRow,
  hasAnyTicketInputs,
  insertTicketInput,
  listAllTicketInputs,
  listUnboundWorkTicketInputs,
  updateTicketPlanAndPlacement,
} from '../repos/tickets.ts'
import {
  getLatestDecisionNoteForTicket,
  hasQueuedHandbackTrigger,
  insertTriggerRow,
} from '../repos/triggers.ts'
import { clearSnoozeInTx } from '../services/snooze.ts'
import {
  roleLeadFirstEnabled,
  roleMaxLeadAnswers,
  type CollaborationMode,
  type ProjectConfig,
  type ProjectKind,
  type RoleConfig,
} from '../../config/defaults.ts'
import {
  BRANCH_SEED_KEY_PREFIX,
  archiveTicketRecord,
  endTicket,
  enqueueEffect,
  enqueueReply,
  liveTicket,
  loadTrigger,
  notePhase,
  resolveSource,
  ticketChannel,
  ticketFollows,
  ticketPlacement,
  type Ctx,
  type TicketBranchSeed,
  type TicketPlacement,
} from '../engine/context.ts'
import { journal } from '../store/journal.ts'
import { contextItem, contextItemsForTrigger } from '../engine/intake.ts'
import { createAssignment, runDepth } from '../engine/assignments.ts'
import { place, providerAllowed } from '../engine/placement.ts'
import {
  hasConcurrentRelayWork,
  openPr,
  personWaiting,
  renderDeliverable,
  speak,
  startWrapUp,
  supersedePendingRelays,
  type RelayDeliveryMeta,
} from '../engine/reports.ts'
import {
  appendConversation,
  buildTaskCard,
  oneLineReceiptSummary,
  personMessageAnswered,
  planConversationScope,
  summarizeForMainCard,
  type PlanCardPayload,
  type TaskCardPayload,
} from '../store/conversation.ts'
import {
  createUserQuestionInTx,
  dismissPendingQuestionsForTicket,
  formatQuestionPlainText,
  formatQuestionSummaryText,
  hasPendingQuestionForTicket,
  normalizeQuestionItems,
  type AskUserQuestionInput,
} from './questions.ts'
import type { UiActionLink } from '../control/ui-actions.ts'
import { fileContextItems, type AttachedFile } from '../shared/files.ts'
import {
  formatConfirmedMemoryAdaptiveText,
  formatMemoryNotesPayload,
  listVisibleMemories,
  readVisibleMemory,
  resolveEffectiveMemories,
  saveMemory,
  type MemoryRecord,
  type MemoryScopeKind,
} from '../services/memory.ts'
import {
  buildRoleSkillCatalogInputs,
  listSkillUsageScores,
  readSkillContentOnDemand,
  type OnDemandSkillReadResult,
} from '../services/skill-budget.ts'
import type { SkillCatalogEntryInput } from '../../protocol/skills.ts'
import { findProjectByRef, projectLocation, projectSummaryLine } from '../shared/projects.ts'
import {
  clearPlanLeadAttempts,
  enqueuePlanCard,
  getPlanLeadAttempts,
  MAX_PLAN_LEAD_CONTINUES,
} from '../store/plan-state.ts'
import { getReviewCycleState, type ReviewCycle } from '../store/ticket-flags.ts'
import {
  PLAN_STATUS_CODE,
  buildPlanCard,
  createPlanRecordInTx,
  exportPlanToProjectFile,
  getPlanDetail,
  patchPlanStep,
  planContextItemsForTicket,
  planConversationContextItem,
  replacePlanDraftInTx,
  setPlanSteps,
  submitPlanDraftInTx,
  updatePlanMetaAndBody,
  type PlanDetailView,
  type PlanStepInput,
} from './plans/plans.ts'

export type RoleCard =
  | { kind: 'dispatch'; ticketId: string; role: string }
  | {
      kind: 'recovery'
      ticketId: string
      role: string
      planId?: number
      recoveredAt: number
      reason: 'host_restarted'
    }
  | { kind: 'followup'; ticketId: string; role: string; inputIds: number[] }
  | {
      kind: 'worker_report'
      ticketId: string
      role: string
      assignmentId: string
      reportId: number
      status: string
      workerWaiting?: { attempt: number; maxAttempts: number }
      review?: {
        status: 'approved' | 'changes_exhausted' | 'unplaced'
        reviewReportId?: number
        rounds: number
        reasons?: string[]
      }
    }
  | {
      kind: 'review_request'
      ticketId: string
      role: string
      round: number
      maxRounds: number
      pr?: string
      authorReportId: number
    }

export interface RoleTicketContext {
  ticketId: string
  shortName: string
  /** What the Router said this ticket covers (its latest routing note for the ticket). */
  routerNote?: string
  role: string
  collaboration: CollaborationMode
  dataClass: string
  capability: string
  initiator: string
  source: string
  scope?: string
  project?: {
    name: string
    kind: ProjectKind
    location: string
    branch?: string
    ownerRole?: string
    description?: string
  }
  workspaceDir?: string
  inPlace?: boolean
  mode?: 'work' | 'plan'
  planId?: number
  parentTicketId?: string
  branchedFromCheckpointId?: string
  availableMcps?: McpSessionServerSummary[]
  follows: { url: string; closed: boolean }[]
  prompt: string
  memoryNotes?: ReturnType<typeof formatMemoryNotesPayload>
  inputs: {
    id: number
    source: string
    author: string
    url: string
    title?: string
    text: string
  }[]
  files?: AttachedFile[]
  assignments: {
    id: string
    kind: string
    status: string
    accepted: boolean
    endedReason?: string
    reworkCount: number
  }[]
}

export interface RoleReportContext {
  reportId: number
  ticketId: string
  assignmentId: string
  kind: 'work' | 'review'
  status: string
  summary?: string
  deliverable?: Deliverable
  needsDecision?: boolean
  pr?: string
  verdict?: 'approve' | 'changes'
}

export type RoleToolResult =
  | { ok: true; assignmentId?: string; reportId?: number; ticketId?: string }
  | { ok: false; error: string }

export interface RoleEngine {
  ticketContext(ticketId: string): RoleTicketContext | { error: string }
  ticketWorkspace?(ticketId: string): { shortName: string; localPath?: string } | undefined
  ticketMode?(ticketId: string): 'work' | 'plan'
  readPlan?(ticketId: string, planRef?: number | string): PlanDetailView | { error: string }
  createPlan?(
    ticketId: string,
    role: string,
    args: {
      title: string
      slug?: string
      summary?: string
      bodyMarkdown?: string
      project?: string
      steps?: PlanStepInput[]
    },
  ): { ok: true; planId: number; slug: string } | { ok: false; error: string }
  updatePlan?(
    ticketId: string,
    role: string,
    args: {
      planRef?: number | string
      title?: string
      slug?: string
      summary?: string
      bodyMarkdown?: string
    },
  ): { ok: true; planId: number; slug: string; version: number } | { ok: false; error: string }
  setPlanSteps?(
    ticketId: string,
    role: string,
    args: { planRef?: number | string; steps: PlanStepInput[] },
  ): { ok: true; stepCount: number } | { ok: false; error: string }
  patchPlanStep?(
    ticketId: string,
    role: string,
    args: {
      planRef?: number | string
      action: 'upsert' | 'remove'
      step?: PlanStepInput
      stepKey?: string
    },
  ): { ok: true; stepCount: number } | { ok: false; error: string }
  submitPlan?(
    ticketId: string,
    role: string,
    args?: { planRef?: number | string },
  ):
    | { ok: true; card: PlanCardPayload; handedOverToPlanSession?: boolean; hint?: string }
    | { ok: false; error: string }
  readReport(reportId: number): RoleReportContext | { error: string }
  readRoles?(args?: { name?: string }):
    | {
        roles: Array<{
          name: string
          collaboration: CollaborationMode
          prompt: string
          model: { provider: string; modelId: string }
          thinkingLevel?: string
          workers: string[]
          skills?: string[]
          maxRework?: number
          leadFirstAnswer?: boolean
          maxLeadAnswers?: number
          debugTools?: boolean
          avatar?: string
        }>
      }
    | {
        role: {
          name: string
          collaboration: CollaborationMode
          prompt: string
          model: { provider: string; modelId: string }
          thinkingLevel?: string
          workers: string[]
          skills?: string[]
          maxRework?: number
          leadFirstAnswer?: boolean
          maxLeadAnswers?: number
          debugTools?: boolean
          avatar?: string
        }
      }
    | { error: string }
  readExecutors?(): {
    profiles: Array<{
      id: string
      agent: string
      provider: { name: string; kind: string }
      satisfies: string[]
      capabilities: string[]
    }>
    capabilityClasses: string[]
  }
  readProjects?(args?: { name?: string }):
    | {
        projects: Array<{
          id?: string
          name: string
          kind: ProjectKind
          location: string
          branch?: string
          ownerRole?: string
          description?: string
        }>
      }
    | {
        project: {
          id?: string
          name: string
          kind: ProjectKind
          location: string
          branch?: string
          ownerRole?: string
          description?: string
        }
      }
    | { error: string }
  readSkills?(args?: { name?: string; path?: string; offset?: number; limit?: number }): Promise<
    | {
        skills: Array<{ name: string; description?: string; files?: string[]; usageScore?: number }>
      }
    | OnDemandSkillReadResult
  >
  boundSkillCatalog?(roleName: string): SkillCatalogEntryInput[]
  spawn(
    ticketId: string,
    role: string,
    args: { prompt: string; capability?: string; context?: ContextItem[] },
  ): RoleToolResult
  // Capability classes spawn accepts, surfaced into tool descriptions so roles never guess.
  capabilityClasses?(): string[]
  steer(
    ticketId: string,
    role: string,
    args: { assignmentId: string; text: string },
  ): RoleToolResult
  report(
    ticketId: string,
    role: string,
    args: {
      status: 'ready' | 'waiting' | 'blocked' | 'failed' | 'dropped'
      summary?: string
      deliverable?: Deliverable
      needsDecision?: boolean
      pr?: string
      diffTargets?: GitDiffTarget[]
      verdict?: 'approve' | 'changes'
    },
  ): Promise<RoleToolResult>
  handback(
    ticketId: string,
    role: string,
    args: { reason: string; deliverable?: Deliverable; endTicket?: boolean },
  ): RoleToolResult
  askUserQuestion?(
    ticketId: string,
    role: string,
    args: AskUserQuestionInput,
  ): { ok: true; questionId: string; status: 'pending' } | { ok: false; error: string }
  canAskStructuredQuestion?(ticketId: string): {
    allowed: boolean
    isPlanStep: boolean
    hasPending: boolean
  }
  confirmedMemorySection?(ticketId: string, role: string): string | undefined
  saveMemory?(
    ticketId: string,
    role: string,
    args: {
      scopeKind: 'plan' | 'role' | 'project'
      key: string
      abstract: string
      content?: string
    },
  ): { ok: true; memory: MemoryRecord } | { ok: false; error: string }
  readMemory?(
    ticketId: string,
    role: string,
    args: { id?: number; key?: string },
  ): { ok: true; memory: MemoryRecord } | { ok: false; error: string }
  listMemories?(
    ticketId: string,
    role: string,
    args?: { scopeKind?: MemoryScopeKind; keyPrefix?: string; query?: string },
  ): { items: MemoryRecord[] } | { error: string }
  recordGuardEvent?(
    kind:
      | 'guard.prose_question_nudged'
      | 'guard.prose_question_bypassed'
      | 'guard.question_missing_context',
    meta: { ticketId: string; reason: string },
  ): void
  activity?(
    ticketId: string,
    role: string,
    item: { kind: 'text' | 'tool' | 'thinking'; text: string; meta?: ActivityMeta },
  ): void
  readBoundSkill?(
    skillName: string,
  ): Promise<{ name: string; description?: string; content: string } | null>
  mcpBridge?(): McpSessionBridge | undefined
  requestMcpAccess?(
    ticketId: string,
    role: string,
    args: {
      integrationId: string
      reason: string
      enableServer?: boolean
      accessMode?: McpAccessMode
      grantToRole?: string
    },
  ): { ok: true; proposalId: string; status: 'pending' } | { ok: false; error: string }
  watchExternal?(
    ticketId: string,
    role: string,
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
    ticketId: string,
    args: { watchId: string },
  ): { ok: true; cancelled: boolean } | { ok: false; error: string }
  listWatches?(ticketId: string): { watches: unknown[]; wakeups: unknown[] }
  scheduleWakeup?(
    ticketId: string,
    args: { key: string; about: string; afterSeconds?: number; at?: string },
  ): { ok: true; wakeupId: string; wakeAt: number } | { ok: false; error: string }
  cancelWakeup?(
    ticketId: string,
    args: { key: string },
  ): { ok: true; cancelled: boolean } | { ok: false; error: string }
  notifySession?(
    ticketId: string,
    role: string,
    args: { target: SessionTarget; topic: string; title: string; body: string; dedupeKey?: string },
  ): { ok: true; noticeId: string; deduped: boolean } | { ok: false; error: string }
  sessionStarted?(ticketId: string, role: string, card: RoleCard): void
  sessionEnded?(ticketId: string, role: string, card: RoleCard): void
  sessionFailed?(
    ticketId: string,
    role: string,
    args: { card: RoleCard; reason: string; detail?: string },
  ): void
}

export interface RoleSessions {
  bind?(engine: RoleEngine): void
  updateRoles?(roles: RoleConfig[]): void
  send(card: RoleCard): Promise<void>
  inspectContext?(
    roleName: string,
    ticketId: string,
  ): Promise<LiveSessionContextMetrics | undefined>
  cancel?(ticketId: string): Promise<void> | void
  reset?(ticketId: string, roleName?: string): Promise<void> | void
  close?(): Promise<void>
}

export type { ReviewCycle }

const DEFAULT_MAX_REWORK = 3

const stateKey = (prefix: string, ticketId: string) => `${prefix}:${ticketId}`
const sessionResetKey = (ticketId: string, role: string) => `role_session_reset:${ticketId}:${role}`
const modelErrorCountKey = (ticketId: string, role: string) =>
  `role_session_model_errors:${ticketId}:${role}`

const POISONED_HISTORY_PATTERNS: readonly RegExp[] = [
  /grammar tool call\b.+\brequires argument\b/i,
  /grammar tool input\b/i,
  /must be followed by tool messages/i,
  /(?:unexpected|missing|mismatch(?:ed)?)\b.*\b(?:tool_use(?:_id)?s?|tool_result|function_call(?:_output)?|custom_tool_call(?:_output)?)\b/i,
  /\b(?:tool_use(?:_id)?s?|tool_result|function_call(?:_output)?|custom_tool_call(?:_output)?)\b.*(?:without|unexpected|mismatch(?:ed)?|missing)\b/i,
]

export function isPoisonedRoleSessionError(reason: string, detail?: string): boolean {
  if (reason !== 'model_error' || !detail) return false
  return POISONED_HISTORY_PATTERNS.some((re) => re.test(detail))
}

function markRoleSessionResetIfNeeded(
  c: Ctx,
  ticketId: string,
  role: string,
  reason: string,
  detail?: string,
): void {
  if (reason !== 'model_error') return
  const countKey = modelErrorCountKey(ticketId, role)
  const nextCount = (getStateJson<number>(c.db, countKey) ?? 0) + 1
  setStateJson(c.db, countKey, nextCount)
  const poisoned = isPoisonedRoleSessionError(reason, detail)
  if (poisoned || nextCount >= 2) {
    setStateJson(c.db, sessionResetKey(ticketId, role), {
      reason,
      trigger: poisoned ? 'poisoned_history' : 'consecutive_model_errors',
      at: c.now(),
    })
  }
}

export function reviewRoleName(c: Pick<Ctx, 'settings'>): string {
  return c.settings.review?.role ?? 'reviewer'
}

export function getReviewCycle(c: Pick<Ctx, 'db'>, ticketId: string): ReviewCycle | undefined {
  return getReviewCycleState(c.db, ticketId)
}

// Every capability class the system knows about: classes declared in capabilities.yaml, the
// configured defaults, and whatever the loaded Profiles claim to satisfy. A spawn capability
// outside this set is always a mistake (typically a worker/profile name) — reject it at the
// tool boundary instead of letting it die later inside Placement with an opaque reason.
export function knownCapabilityClasses(c: Pick<Ctx, 'settings' | 'executor'>): string[] {
  const known = new Set<string>(Object.keys(c.settings.placement.classes))
  known.add(c.settings.defaultClass)
  if (c.settings.review?.capability) known.add(c.settings.review.capability)
  for (const prof of c.executor.profiles ?? []) {
    for (const s of prof.satisfies) known.add(s)
  }
  return [...known].sort()
}

export function enqueueRoleCard(c: Ctx, card: RoleCard) {
  deleteState(c.db, stateKey('role_session_failed', card.ticketId))
  deleteState(c.db, stateKey('ticket_stopped', card.ticketId))
  enqueueEffect(c, 'role_card', card)
  journal(c, 'role.dispatched', { ticketId: card.ticketId }, { role: card.role, kind: card.kind })
  if (card.kind === 'dispatch') announceDispatch(c, card)
}

// The Router's dispatch bubble carries no ticketId, so nothing in the main conversation points at
// the run until the role reports minutes later: the person sees no in-progress card and no live
// activity in the meantime. Announce the dispatch as its own card at the moment the role card is
// enqueued — it carries ticketId, so any client follows the run from its first second.
function announceDispatch(c: Ctx, card: Extract<RoleCard, { kind: 'dispatch' }>) {
  const key = stateKey('dispatch_announced', card.ticketId)
  if (hasState(c.db, key)) return
  const row = getTicketScopeRow(c.db, card.ticketId)
  if (!row) return
  const planId = typeof row.planId === 'number' ? row.planId : undefined
  const taskCard = buildTaskCard(c.db, card.ticketId, {
    event: 'dispatched',
    role: card.role,
    rawText: row.shortName,
    projects: c.projects,
  })
  appendConversation(
    c.db,
    c.now,
    {
      speaker: 'router',
      author: 'router',
      ticketId: card.ticketId,
      role: card.role,
      ...(planId !== undefined ? { planId, to: planConversationScope(planId) } : { to: 'main' }),
      origin: 'system',
      originMeta: {
        sourceKind: 'system',
        ticketId: card.ticketId,
        role: card.role,
        ...(planId !== undefined ? { planId } : {}),
      },
      status: 'working',
      taskCard,
      text: taskCard.summary,
    },
    c.notifyChange,
  )
  setStateJson(c.db, key, c.now())
}

export async function runRoleCard(c: Ctx, payload: RoleCard) {
  if (!liveTicket(c, payload.ticketId) || !c.roleSessions) return
  const resetKey = sessionResetKey(payload.ticketId, payload.role)
  const pendingReset = getStateJson<{ reason?: string; trigger?: string }>(c.db, resetKey)
  if (pendingReset && c.roleSessions.reset) {
    await c.roleSessions.reset(payload.ticketId, payload.role)
    tx(c.db, () => {
      deleteState(c.db, resetKey)
      deleteState(c.db, modelErrorCountKey(payload.ticketId, payload.role))
      journal(
        c,
        'role.session_reset',
        { ticketId: payload.ticketId },
        {
          role: payload.role,
          reason: pendingReset.reason ?? 'model_error',
          trigger: pendingReset.trigger ?? 'poisoned_history',
        },
      )
    })
    if (!liveTicket(c, payload.ticketId)) return
  }
  if (payload.kind === 'followup') {
    const shouldSend = tx(c.db, () => {
      const claimedIds = claimPendingRoleInputs(c.db, payload.ticketId, c.now())
      if (claimedIds.length > 0) {
        c.notifyChange?.({ kind: 'ticket.inputs', ticketId: payload.ticketId })
        return true
      }
      // Retry safety: if inputs were already claimed on an earlier attempt and still exist, send.
      // If all queued inputs were canceled before this followup card ever ran, skip sending.
      return (
        payload.inputIds.length > 0 && hasAnyTicketInputs(c.db, payload.ticketId, payload.inputIds)
      )
    })
    if (!shouldSend) return
  } else if (payload.kind === 'dispatch' || payload.kind === 'recovery') {
    tx(c.db, () => {
      const claimedIds = claimPendingRoleInputs(c.db, payload.ticketId, c.now())
      if (claimedIds.length > 0) {
        c.notifyChange?.({ kind: 'ticket.inputs', ticketId: payload.ticketId })
      }
    })
  }
  await c.roleSessions.send(payload)
}

function resolveLocalWorkspaceDir(
  p: Pick<TicketPlacement, 'workspace'> | undefined,
): string | undefined {
  if (p?.workspace?.kind !== 'local') return undefined
  const dir = resolve(expandHome(p.workspace.path))
  if (!existsSync(dir) || !statSync(dir).isDirectory()) return undefined
  return dir
}

async function resolveLocalWorkspaceDirAsync(
  p: Pick<TicketPlacement, 'workspace'> | undefined,
): Promise<string | undefined> {
  if (p?.workspace?.kind !== 'local') return undefined
  const dir = resolve(expandHome(p.workspace.path))
  try {
    const st = await stat(dir)
    return st.isDirectory() ? dir : undefined
  } catch {
    return undefined
  }
}

const RELATIVE_FILE_TOKEN = /^[\w.@%+-]+(?:\/[\w.@%+-]+)+\.[A-Za-z0-9]{1,8}$/
const MAX_REPORT_FILE_LINKS = 3

function isPathInsideRoot(target: string, root: string): boolean {
  const prefix = root.endsWith(sep) ? root : `${root}${sep}`
  return target.startsWith(prefix)
}

// A report names its deliverable as text ("已落 `plans/T-…-diag.md`"); turn the paths that
// resolve to a real file inside the Ticket's workspace or project root into `open_file` chips
// so the person can open it in the GUI's file browser instead of hunting the directory.
// Only code-built candidates (existing file, realpath-contained in a known root) become links,
// so model text cannot point the GUI at arbitrary host paths or symlink escapes.
export function reportFileLinks(
  c: Pick<Ctx, 'projects'>,
  p: TicketPlacement | null,
  text: string,
): UiActionLink[] {
  if (!p) return []
  const roots: string[] = []
  const workspaceDir = resolveLocalWorkspaceDir(p)
  if (workspaceDir) roots.push(workspaceDir)
  const project = resolveTicketProject(c, p)
  if (project?.kind === 'local' && project.path) {
    const dir = resolve(expandHome(project.path))
    if (existsSync(dir) && statSync(dir).isDirectory()) roots.push(dir)
  }
  const verifiedRoots: { root: string; realRoot: string }[] = []
  for (const root of roots) {
    try {
      const realRoot = realpathSync(root)
      if (statSync(realRoot).isDirectory()) verifiedRoots.push({ root, realRoot })
    } catch {}
  }
  if (verifiedRoots.length === 0) return []

  const links: UiActionLink[] = []
  const seen = new Set<string>()
  for (const raw of text.split(/[\s`"'()[\]<>，。、；：（）]+/)) {
    if (links.length >= MAX_REPORT_FILE_LINKS) break
    const token = raw.replace(/[.,;:!?]+$/, '')
    const absolute = token.startsWith('/')
    if (absolute ? !/\.[A-Za-z0-9]{1,8}$/.test(token) : !RELATIVE_FILE_TOKEN.test(token)) continue
    for (const { root, realRoot } of verifiedRoots) {
      const resolvedToken = absolute ? resolve(token) : undefined
      if (
        absolute &&
        resolvedToken !== undefined &&
        !isPathInsideRoot(resolvedToken, root) &&
        !isPathInsideRoot(resolvedToken, realRoot)
      ) {
        continue
      }
      const target = absolute ? resolvedToken! : resolve(root, token)
      if (!isPathInsideRoot(target, root) && !isPathInsideRoot(target, realRoot)) continue
      let realTarget: string
      let isFile = false
      try {
        realTarget = realpathSync(target)
        if (!isPathInsideRoot(realTarget, realRoot)) continue
        isFile = statSync(realTarget).isFile()
      } catch {
        continue
      }
      if (!isFile || seen.has(realTarget)) continue
      seen.add(realTarget)
      const outPath = isPathInsideRoot(target, root) ? target : realTarget
      let label = token
      if (absolute) {
        const rootPrefix = root.endsWith(sep) ? root : `${root}${sep}`
        const realPrefix = realRoot.endsWith(sep) ? realRoot : `${realRoot}${sep}`
        label = outPath.startsWith(rootPrefix)
          ? outPath.slice(rootPrefix.length)
          : realTarget.slice(realPrefix.length)
      }
      links.push({
        kind: 'open_file',
        label,
        payload: { path: outPath, ...(p.project ? { project: p.project } : {}) },
      })
      break
    }
  }
  return links
}

export async function reportFileLinksAsync(
  c: Pick<Ctx, 'projects'>,
  p: TicketPlacement | null,
  text: string,
): Promise<UiActionLink[]> {
  if (!p) return []
  const roots: string[] = []
  const workspaceDir = await resolveLocalWorkspaceDirAsync(p)
  if (workspaceDir) roots.push(workspaceDir)
  const project = resolveTicketProject(c, p)
  if (project?.kind === 'local' && project.path) {
    const dir = resolve(expandHome(project.path))
    try {
      if ((await stat(dir)).isDirectory()) roots.push(dir)
    } catch {}
  }
  const verifiedRoots: { root: string; realRoot: string }[] = []
  for (const root of roots) {
    try {
      const realRoot = await realpath(root)
      if ((await stat(realRoot)).isDirectory()) verifiedRoots.push({ root, realRoot })
    } catch {}
  }
  if (verifiedRoots.length === 0) return []

  const links: UiActionLink[] = []
  const seen = new Set<string>()
  for (const raw of text.split(/[\s`"'()[\]<>，。、；：（）]+/)) {
    if (links.length >= MAX_REPORT_FILE_LINKS) break
    const token = raw.replace(/[.,;:!?]+$/, '')
    const absolute = token.startsWith('/')
    if (absolute ? !/\.[A-Za-z0-9]{1,8}$/.test(token) : !RELATIVE_FILE_TOKEN.test(token)) continue
    for (const { root, realRoot } of verifiedRoots) {
      const resolvedToken = absolute ? resolve(token) : undefined
      if (
        absolute &&
        resolvedToken !== undefined &&
        !isPathInsideRoot(resolvedToken, root) &&
        !isPathInsideRoot(resolvedToken, realRoot)
      ) {
        continue
      }
      const target = absolute ? resolvedToken! : resolve(root, token)
      if (!isPathInsideRoot(target, root) && !isPathInsideRoot(target, realRoot)) continue
      let realTarget: string
      let isFile = false
      try {
        realTarget = await realpath(target)
        if (!isPathInsideRoot(realTarget, realRoot)) continue
        isFile = (await stat(realTarget)).isFile()
      } catch {
        continue
      }
      if (!isFile || seen.has(realTarget)) continue
      seen.add(realTarget)
      const outPath = isPathInsideRoot(target, root) ? target : realTarget
      let label = token
      if (absolute) {
        const rootPrefix = root.endsWith(sep) ? root : `${root}${sep}`
        const realPrefix = realRoot.endsWith(sep) ? realRoot : `${realRoot}${sep}`
        label = outPath.startsWith(rootPrefix)
          ? outPath.slice(rootPrefix.length)
          : realTarget.slice(realPrefix.length)
      }
      links.push({
        kind: 'open_file',
        label,
        payload: { path: outPath, ...(p.project ? { project: p.project } : {}) },
      })
      break
    }
  }
  return links
}

function reportDiffLinks(
  diffTargets: readonly GitDiffTarget[],
  ticketId: string,
  project?: string,
): UiActionLink[] {
  if (diffTargets.length === 0) return []
  const label =
    diffTargets.length === 1
      ? `查看 Diff · ${diffTargets[0].label || basename(diffTargets[0].repoPath)}`
      : `查看 Diff (${diffTargets.length} 个仓库)`
  return [
    {
      kind: 'open_diff',
      label,
      payload: {
        targets: [...diffTargets],
        rootPath: diffTargets[0].repoPath,
        ticketId,
        ...(project ? { project } : {}),
      },
    },
  ]
}

function resolveTicketProject(
  c: Pick<Ctx, 'projects'>,
  p: Pick<TicketPlacement, 'projectId' | 'project' | 'workspace'>,
): ProjectConfig | undefined {
  if (p.projectId || p.project) {
    const configured = findProjectByRef(c.projects, { id: p.projectId, name: p.project })
    if (configured) return configured
  }
  if (!p.workspace) return undefined
  return p.workspace.kind === 'local'
    ? { name: p.workspace.name, kind: 'local', path: p.workspace.path }
    : {
        name: p.workspace.name,
        kind: 'git',
        gitUrl: p.workspace.gitUrl,
        ...(p.workspace.branch ? { branch: p.workspace.branch } : {}),
      }
}

function rolePromptFor(
  ticketId: string,
  trigger: Trigger | undefined,
  roleCfg: RoleConfig,
  initiator: string,
  project?: ProjectConfig,
): string {
  return [
    `You are role "${roleCfg.name}" working on ticket ${ticketId} for @${initiator}.`,
    roleCfg.prompt.trim(),
    project ? projectSummaryLine(project) : '',
    trigger?.guidance ?? '',
    `If you make git commits, end each commit message (and any pull request description) with the trailer line "SuperAgent-Ticket: ${ticketId}".`,
  ]
    .filter(Boolean)
    .join('\n')
}

function workerPromptFor(
  ticketId: string,
  rolePrompt: string,
  trigger: Trigger | undefined,
  isReview: boolean,
  project?: ProjectConfig,
): string {
  if (isReview) {
    return [
      rolePrompt.trim(),
      project ? projectSummaryLine(project) : '',
      `Review the changes for ticket ${ticketId}. Check the context file for the author's report.`,
      `Only raise problems that would really cause errors or break the request; skip style preferences.`,
    ]
      .filter(Boolean)
      .join('\n')
  }
  return [
    rolePrompt.trim(),
    project ? projectSummaryLine(project) : '',
    trigger?.guidance ?? '',
    `If you make git commits, end each commit message (and any pull request description) with the trailer line "SuperAgent-Ticket: ${ticketId}".`,
  ]
    .filter(Boolean)
    .join('\n')
}

function workInputsPending(c: Ctx, ticketId: string) {
  return listUnboundWorkTicketInputs(c.db, ticketId)
}

function chainKey(ticketId: string, sessionRef: string | null, assignmentId: string): string {
  return `rework_chain:${ticketId}:${sessionRef || assignmentId}`
}

function isPlanScopedPlacement(
  p: TicketPlacement | null | undefined,
): p is TicketPlacement & { planId: number } {
  return !!p && typeof p.planId === 'number' && p.mode !== 'plan'
}

function reportPlacementSnapshotKey(p: TicketPlacement, revName: string): string {
  const ws = p.workspace
  const wsKey = !ws
    ? ''
    : ws.kind === 'local'
      ? `local:${ws.name}:${ws.path}`
      : `git:${ws.name}:${ws.gitUrl}:${ws.branch ?? ''}`
  return JSON.stringify([
    revName,
    p.role ?? '',
    p.projectId ?? '',
    p.project ?? '',
    wsKey,
    p.mode ?? '',
    p.planId ?? null,
  ])
}

function appendRoleOutcomeConversation(
  c: Ctx,
  ticketId: string,
  role: string,
  p: TicketPlacement | null,
  opts: {
    status: string
    event: TaskCardPayload['event']
    fullText: string
    reportId?: number
    verdict?: string
    deliverableTitle?: string
    links?: string[]
    needsPerson?: boolean
    phaseHint?: string
    planCard?: PlanCardPayload
    uiLinks?: UiActionLink[]
    fileLinks?: UiActionLink[]
    notifyMainWhenPlanStep?: boolean
    preserveMainText?: boolean
  },
) {
  const uiLinksField = (() => {
    const fileLinks = opts.fileLinks ?? reportFileLinks(c, p, opts.fullText)
    const uiLinks = [...(opts.uiLinks ?? []), ...fileLinks]
    return uiLinks.length ? { uiLinks } : {}
  })()
  // What this reply answers, resolved from the ticket's inputs: a client cannot derive it.
  const answersTo = personMessageAnswered(c.db, ticketId)
  const answersToField = answersTo ? { answersTo } : {}
  if (isPlanScopedPlacement(p)) {
    const stepRow =
      typeof p.planStepId === 'number' ? getPlanStepSummary(c.db, p.planStepId) : undefined
    const planSlug = getPlanSlug(c.db, p.planId)
    appendConversation(
      c.db,
      c.now,
      {
        speaker: 'role',
        author: role,
        role,
        ticketId,
        planId: p.planId,
        to: planConversationScope(p.planId),
        origin: 'child_report',
        originMeta: {
          sourceKind: 'role',
          ticketId,
          planId: p.planId,
          ...(planSlug ? { planSlug } : {}),
          ...(stepRow?.stepKey ? { stepKey: stepRow.stepKey } : {}),
          ...(stepRow?.title ? { stepTitle: stepRow.title } : {}),
          role,
          ...(opts.reportId ? { reportId: opts.reportId } : {}),
          ...answersToField,
          summary: oneLineReceiptSummary(opts.fullText),
        },
        status: opts.status,
        ...(opts.verdict ? { verdict: opts.verdict } : {}),
        ...uiLinksField,
        text: opts.fullText,
      },
      c.notifyChange,
    )
    if (!opts.notifyMainWhenPlanStep) return
    const taskCard = buildTaskCard(c.db, ticketId, {
      event: opts.event,
      role,
      rawText: opts.fullText,
      deliverableTitle: opts.deliverableTitle,
      links: opts.links,
      needsPerson: opts.needsPerson ?? true,
      phaseHint: opts.phaseHint,
      projects: c.projects,
    })
    appendConversation(
      c.db,
      c.now,
      {
        speaker: 'role',
        author: role,
        role,
        ticketId,
        planId: p.planId,
        to: 'main',
        origin: 'forwarded',
        originMeta: {
          sourceKind: 'role',
          ticketId,
          planId: p.planId,
          ...(planSlug ? { planSlug } : {}),
          ...(stepRow?.stepKey ? { stepKey: stepRow.stepKey } : {}),
          role,
          ...(opts.reportId ? { reportId: opts.reportId } : {}),
          ...answersToField,
        },
        status: opts.status,
        ...(opts.verdict ? { verdict: opts.verdict } : {}),
        taskCard,
        ...uiLinksField,
        text: opts.preserveMainText ? opts.fullText : taskCard.summary,
      },
      c.notifyChange,
    )
    return
  }

  if (opts.planCard) {
    const planChannelId = typeof p?.planId === 'number' ? p.planId : opts.planCard.planId
    if (typeof planChannelId === 'number' && planChannelId > 0) {
      appendConversation(
        c.db,
        c.now,
        {
          speaker: 'role',
          author: role,
          role,
          ticketId,
          planId: planChannelId,
          to: planConversationScope(planChannelId),
          origin: 'child_report',
          originMeta: {
            sourceKind: 'role',
            ticketId,
            planId: planChannelId,
            planSlug: opts.planCard.slug,
            role,
            ...(opts.reportId ? { reportId: opts.reportId } : {}),
            ...answersToField,
            summary: oneLineReceiptSummary(opts.fullText),
          },
          status: opts.status,
          ...(opts.verdict ? { verdict: opts.verdict } : {}),
          ...uiLinksField,
          text: opts.fullText,
        },
        c.notifyChange,
      )
    }
    const { summary } = summarizeForMainCard(opts.fullText, {
      title: opts.deliverableTitle,
      links: opts.links,
    })
    appendConversation(
      c.db,
      c.now,
      {
        speaker: 'role',
        author: role,
        role,
        ticketId,
        planId: opts.planCard.planId,
        origin: 'forwarded',
        originMeta: {
          sourceKind: 'plan',
          planId: opts.planCard.planId,
          planSlug: opts.planCard.slug,
          ticketId,
          role,
          ...answersToField,
        },
        status: opts.status,
        ...(opts.verdict ? { verdict: opts.verdict } : {}),
        planCard: opts.planCard,
        ...uiLinksField,
        text: summary || opts.fullText,
      },
      c.notifyChange,
    )
    return
  }

  const taskCard = buildTaskCard(c.db, ticketId, {
    event: opts.event,
    role,
    rawText: opts.fullText,
    deliverableTitle: opts.deliverableTitle,
    links: opts.links,
    needsPerson: opts.needsPerson,
    phaseHint: opts.phaseHint,
    projects: c.projects,
  })
  appendConversation(
    c.db,
    c.now,
    {
      speaker: 'role',
      author: role,
      role,
      ticketId,
      origin: 'forwarded',
      originMeta: {
        sourceKind: 'role',
        ticketId,
        role,
        ...(opts.reportId ? { reportId: opts.reportId } : {}),
        ...answersToField,
      },
      status: opts.status,
      ...(opts.verdict ? { verdict: opts.verdict } : {}),
      taskCard,
      ...uiLinksField,
      text: opts.preserveMainText ? opts.fullText : taskCard.summary,
    },
    c.notifyChange,
  )
}

function ticketSessionBridgeOwner(ticketId: string, role?: string): SessionBridgeOwner {
  return {
    ownerKind: 'ticket',
    ownerId: ticketId,
    target: { kind: 'ticket', ticketId },
    createdBy: `role:${role ?? ''}:${ticketId}`,
    notFoundTarget: `ticket ${ticketId}`,
    notifyChange: { kind: 'watches', ticketId },
  }
}

export function roleEngine(c: Ctx, onStateChanged?: () => void): RoleEngine {
  const resolveMutablePlan = (
    ticketId: string,
    planRef?: number | string,
  ):
    | { ok: true; planId: number; mode: 'work' | 'plan'; isBoundPlanModeTicket: boolean }
    | { ok: false; error: string } => {
    const p = ticketPlacement(c, ticketId)
    if (!p) return { ok: false, error: `no placement for ${ticketId}` }
    const mode: 'work' | 'plan' = p.mode === 'plan' ? 'plan' : 'work'
    let ref: number | string | undefined =
      planRef !== undefined && planRef !== null && planRef !== '' ? planRef : p.planId
    if (ref === undefined && mode !== 'plan') {
      const drafts = listDraftingPlanIdsByPlanningTicket(
        c.db,
        ticketId,
        PLAN_STATUS_CODE.drafting,
        2,
      )
      if (drafts.length === 1) {
        ref = drafts[0]
      } else if (drafts.length > 1) {
        return {
          ok: false,
          error: `ticket ${ticketId} has multiple drafting plans; pass planRef explicitly`,
        }
      }
    }
    if (ref === undefined || ref === null || ref === '') {
      return {
        ok: false,
        error: `ticket ${ticketId} is not linked to a plan; pass planRef or create a plan first`,
      }
    }
    const detail = getPlanDetail(c, ref)
    if (!detail) return { ok: false, error: `no such plan ${ref}` }
    const isBoundPlanModeTicket = mode === 'plan' && p.planId === detail.id
    if (detail.status !== 'drafting' && !isBoundPlanModeTicket) {
      return {
        ok: false,
        error: `plan "${detail.slug}" (id=${detail.id}) is in status "${detail.status}"; only drafting plans can be mutated`,
      }
    }
    return { ok: true, planId: detail.id, mode, isBoundPlanModeTicket }
  }

  return {
    async readBoundSkill(
      skillName: string,
    ): Promise<{ name: string; description?: string; content: string } | null> {
      const summary = c.executor.getSkillSummary
        ? c.executor.getSkillSummary(skillName)
        : c.executor.listSkills?.().find((s) => s.name === skillName)
      const file = await c.executor.readSkillFile?.(skillName, 'SKILL.md')
      if (!file) return null
      return {
        name: skillName,
        ...(summary?.description ? { description: summary.description } : {}),
        content: file.content,
      }
    },

    readRoles(args?: { name?: string }) {
      const formatRole = (r: RoleConfig) => ({
        name: r.name,
        collaboration: r.collaboration,
        prompt: r.prompt,
        model: { provider: r.model.provider.name, modelId: r.model.modelId },
        ...(r.thinkingLevel ? { thinkingLevel: r.thinkingLevel } : {}),
        workers: [...r.workers],
        ...(r.skills?.length ? { skills: [...r.skills] } : {}),
        ...(r.maxRework !== undefined ? { maxRework: r.maxRework } : {}),
        ...(r.leadFirstAnswer !== undefined ? { leadFirstAnswer: r.leadFirstAnswer } : {}),
        ...(r.maxLeadAnswers !== undefined ? { maxLeadAnswers: r.maxLeadAnswers } : {}),
        ...(r.debugTools === true ? { debugTools: true } : {}),
        ...(r.avatar ? { avatar: r.avatar } : {}),
      })
      const rawName = args?.name?.trim().replace(/^@/, '')
      if (rawName) {
        const found = c.roles.find((r) => r.name === rawName)
        if (!found) return { error: `no such role "${rawName}"` }
        return { role: formatRole(found) }
      }
      return { roles: c.roles.map(formatRole) }
    },

    readExecutors() {
      // `model`/`effort` and budget/env metadata are part of a profile's identity: a Role must be
      // able to see the same non-secret profile fields as `sa_executors` without reading workers.yaml.
      const profiles = (c.executor.profiles ?? []).map((p) => {
        const envKeys = p.env ? Object.keys(p.env).sort() : []
        return {
          id: p.id,
          agent: p.agent,
          provider: { name: p.provider.name, kind: p.provider.kind },
          satisfies: [...p.satisfies],
          capabilities: [...(p.capabilities ?? [])],
          ...(p.model ? { model: p.model } : {}),
          ...(p.effort ? { effort: p.effort } : {}),
          ...(p.maxConcurrent !== undefined ? { maxConcurrent: p.maxConcurrent } : {}),
          ...(p.maxCostUsd !== undefined ? { maxCostUsd: p.maxCostUsd } : {}),
          ...(p.maxTurns !== undefined ? { maxTurns: p.maxTurns } : {}),
          ...(envKeys.length > 0 ? { envKeys } : {}),
        }
      })
      const capabilityClasses = Object.keys(c.settings.placement.classes).sort()
      return { profiles, capabilityClasses }
    },

    readProjects(args?: { name?: string }) {
      const formatProject = (p: ProjectConfig) => ({
        ...(p.id ? { id: p.id } : {}),
        name: p.name,
        kind: p.kind,
        location: projectLocation(p),
        ...(p.branch ? { branch: p.branch } : {}),
        ...(p.ownerRole ? { ownerRole: p.ownerRole } : {}),
        ...(p.description ? { description: p.description } : {}),
      })
      const rawName = args?.name?.trim().replace(/^@/, '')
      if (rawName) {
        const found = findProjectByRef(c.projects, { id: rawName, name: rawName })
        if (!found) return { error: `no such project "${rawName}"` }
        return { project: formatProject(found) }
      }
      return { projects: c.projects.map(formatProject) }
    },

    boundSkillCatalog(roleName: string): SkillCatalogEntryInput[] {
      const role = c.roles.find((r) => r.name === roleName)
      if (!role?.skills?.length) return []
      return buildRoleSkillCatalogInputs(
        c.db,
        c.now(),
        role.skills,
        c.executor.listSkills?.() ?? [],
      )
    },

    async readSkills(args?: { name?: string; path?: string; offset?: number; limit?: number }) {
      const requestedName = args?.name?.trim()
      if (requestedName) {
        const getSkillSummary = c.executor.getSkillSummary
        return readSkillContentOnDemand({
          db: c.db,
          now: c.now(),
          readSkillFile: async (name, relPath) =>
            (await c.executor.readSkillFile?.(name, relPath)) ?? null,
          listSkills: () => c.executor.listSkills?.() ?? [],
          ...(getSkillSummary
            ? { getSkillSummary: (name) => getSkillSummary.call(c.executor, name) }
            : {}),
          name: requestedName,
          path: args?.path,
          offset: args?.offset,
          limit: args?.limit,
        })
      }
      const scores = listSkillUsageScores(c.db, c.now())
      const skills = (c.executor.listSkills?.() ?? [])
        .map((s) => {
          const rawScore = scores.get(s.name)
          const usageScore = rawScore !== undefined ? Math.round(rawScore * 1000) / 1000 : undefined
          return {
            name: s.name,
            ...(s.description ? { description: s.description } : {}),
            ...(s.files?.length ? { files: s.files } : {}),
            ...(usageScore !== undefined && usageScore > 0 ? { usageScore } : {}),
          }
        })
        .sort((a, b) => (b.usageScore ?? 0) - (a.usageScore ?? 0) || a.name.localeCompare(b.name))
      return { skills }
    },

    ticketWorkspace(ticketId: string): { shortName: string; localPath?: string } | undefined {
      const t = getTicketScopeRow(c.db, ticketId)
      if (!t) return undefined
      const p = t.placement ? (JSON.parse(t.placement) as TicketPlacement) : undefined
      const localPath = resolveLocalWorkspaceDir(p)
      return {
        shortName: t.shortName,
        ...(localPath ? { localPath } : {}),
      }
    },

    ticketMode(ticketId: string): 'work' | 'plan' {
      const p = ticketPlacement(c, ticketId)
      return p?.mode === 'plan' ? 'plan' : 'work'
    },

    readPlan(ticketId: string, planRef?: number | string): PlanDetailView | { error: string } {
      const p = ticketPlacement(c, ticketId)
      const ref = planRef ?? p?.planId
      if (ref === undefined || ref === null || ref === '') {
        return { error: `ticket ${ticketId} is not linked to a plan` }
      }
      const detail = getPlanDetail(c, ref)
      return detail ?? { error: `no such plan ${ref}` }
    },

    createPlan(ticketId: string, role: string, args) {
      const res = tx(c.db, () => {
        const p = ticketPlacement(c, ticketId)
        if (!p) return { ok: false as const, error: `no placement for ${ticketId}` }
        const isPlanMode = p.mode === 'plan'
        if (isPlanMode && typeof p.planId === 'number') {
          const existing = getPlanById(c.db, p.planId)
          if (existing && existing.status === PLAN_STATUS_CODE.drafting) {
            return replacePlanDraftInTx(c, existing.id, {
              title: args.title,
              slug: args.slug,
              summary: args.summary,
              bodyMarkdown: args.bodyMarkdown,
              projectId: args.project ? undefined : p.projectId,
              project: args.project ?? p.project,
              authorRole: role,
              steps: args.steps,
            })
          }
        }
        const created = createPlanRecordInTx(c, {
          title: args.title,
          slug: args.slug,
          summary: args.summary,
          bodyMarkdown: args.bodyMarkdown,
          projectId: args.project ? undefined : p.projectId,
          project: args.project ?? p.project,
          authorRole: role,
          planningTicketId: ticketId,
          initiator: p.initiator,
          status: 'drafting',
          steps: args.steps,
        })
        if (!created.ok) return created
        if (isPlanMode) {
          const nextPlacement: TicketPlacement = { ...p, planId: created.planId }
          updateTicketPlanAndPlacement(c.db, ticketId, created.planId, nextPlacement)
        }
        return created
      })
      return res
    },

    updatePlan(ticketId: string, _role: string, args) {
      const resolved = resolveMutablePlan(ticketId, args.planRef)
      if (!resolved.ok) return resolved
      return updatePlanMetaAndBody(
        c,
        resolved.planId,
        {
          title: args.title,
          slug: args.slug,
          summary: args.summary,
          bodyMarkdown: args.bodyMarkdown,
        },
        { requireDrafting: !resolved.isBoundPlanModeTicket },
      )
    },

    setPlanSteps(ticketId: string, _role: string, args) {
      const resolved = resolveMutablePlan(ticketId, args.planRef)
      if (!resolved.ok) return resolved
      return setPlanSteps(c, resolved.planId, args.steps, {
        requireDrafting: !resolved.isBoundPlanModeTicket,
      })
    },

    patchPlanStep(ticketId: string, _role: string, args) {
      const resolved = resolveMutablePlan(ticketId, args.planRef)
      if (!resolved.ok) return resolved
      return patchPlanStep(
        c,
        resolved.planId,
        { action: args.action, step: args.step, stepKey: args.stepKey },
        { requireDrafting: !resolved.isBoundPlanModeTicket },
      )
    },

    submitPlan(ticketId: string, role: string, args) {
      const resolved = resolveMutablePlan(ticketId, args?.planRef)
      if (!resolved.ok) return resolved
      const res = tx(c.db, () => {
        const sub = submitPlanDraftInTx(c, resolved.planId, role, undefined, {
          requireDrafting: !resolved.isBoundPlanModeTicket,
        })
        if (!sub.ok) return sub
        if (resolved.mode !== 'plan') {
          const key = stateKey('ticket_submitted_plans', ticketId)
          const prev =
            getStateJson<Array<{ planId: number; slug: string; title: string }>>(c.db, key) ?? []
          const next = [
            ...prev.filter((item) => item.planId !== sub.card.planId),
            { planId: sub.card.planId, slug: sub.card.slug, title: sub.card.title },
          ]
          setStateJson(c.db, key, next)
        }
        // The plan now lives in `plan:<id>` under its own PlanSession, so this ticket has
        // nothing left to do: hand the plan's follow-ups over to the PlanSession. The ticket
        // itself is ended when this role turn finishes (`sessionEnded`), because the role may
        // still report on this turn and `report` requires a live ticket.
        if (c.planSessions) {
          enqueuePlanCard(c, {
            kind: 'plan_submitted',
            planId: resolved.planId,
            ticketId,
            role,
            version: sub.card.version,
          })
          setState(c.db, stateKey('plan_handed_over', ticketId), String(resolved.planId))
        }
        return sub
      })
      if (!res.ok) return res
      if (res.syncToProjectFile) {
        try {
          exportPlanToProjectFile(
            c,
            resolved.planId,
            { login: role, admin: true },
            { writeToProject: true },
          )
        } catch {
          // Non-fatal post-commit sync.
        }
      }
      return {
        ok: true,
        card: res.card,
        ...(c.planSessions
          ? {
              handedOverToPlanSession: true,
              hint: `This plan has been handed over to its PlanSession (plan:${resolved.planId}); do not call ask_user_question on this ticket — finish this turn with report(status: "ready", ...) so PlanSession mediates review and follow-up questions.`,
            }
          : {}),
      }
    },

    ticketContext(ticketId: string): RoleTicketContext | { error: string } {
      const t = getTicketForRoleContext(c.db, ticketId)
      if (!t || !t.placement) return { error: `no such ticket ${ticketId}` }
      const p = JSON.parse(t.placement) as NonNullable<ReturnType<typeof ticketPlacement>>
      const mandate = JSON.parse(t.mandate) as { triggerId?: string }
      const trigger = mandate.triggerId ? loadTrigger(c, mandate.triggerId) : undefined
      const roleCfg = c.roles.find((r) => r.name === p.role)
      if (!roleCfg) return { error: `unknown role ${p.role}` }
      // What the Router said the ticket covers, so the Role does not have to infer it from a
      // bare follow-up message. Router-authored, so it is safe to read here.
      const routerNote = getLatestDecisionNoteForTicket(c.db, ticketId)
      const inputRows = listAllTicketInputs(c.db, ticketId)
      const inputs: RoleTicketContext['inputs'] = []
      const fileMap = new Map<string, AttachedFile>()
      const collectFiles = (t?: Trigger) => {
        if (!t || !Array.isArray(t.meta.files)) return
        for (const f of t.meta.files as AttachedFile[]) {
          if (f && typeof f.path === 'string') {
            fileMap.set(f.resolvedPath ?? f.path, f)
          }
        }
      }
      collectFiles(trigger)
      if (trigger?.text) {
        const initial = contextItem(trigger)
        inputs.push({
          id: 0,
          source: initial.source,
          author: initial.author,
          url: initial.url,
          ...(initial.title ? { title: initial.title } : {}),
          text: initial.text,
        })
      }
      for (const row of inputRows) {
        const item = row.item
        inputs.push({
          id: row.id,
          source: item.source,
          author: item.author,
          url: item.url,
          ...(item.title ? { title: item.title } : {}),
          text: item.text,
        })
        if (row.triggerId) collectFiles(loadTrigger(c, row.triggerId))
      }
      if (p.parentTicketId) {
        const branchSeed = getStateJson<TicketBranchSeed>(
          c.db,
          `${BRANCH_SEED_KEY_PREFIX}${ticketId}`,
        )
        const branchHistoryReports: ContextItem[] = branchSeed
          ? branchSeed.historyContext.filter((item) => item.source === 'branch_history')
          : listNonProgressReportsForTicket(c.db, ticketId)
              .filter((rep) => rep.assignmentId === 'branch-seed')
              .map((rep) => {
                let text = `[${rep.status}]`
                try {
                  const parsed = JSON.parse(rep.data) as {
                    summary?: unknown
                    deliverable?: { title?: unknown; body?: unknown }
                    pr?: unknown
                  }
                  const parts: string[] = []
                  if (typeof parsed.summary === 'string' && parsed.summary.trim()) {
                    parts.push(parsed.summary.trim())
                  }
                  if (parsed.deliverable && typeof parsed.deliverable === 'object') {
                    const title =
                      typeof parsed.deliverable.title === 'string'
                        ? parsed.deliverable.title.trim()
                        : ''
                    const body =
                      typeof parsed.deliverable.body === 'string'
                        ? parsed.deliverable.body.trim()
                        : ''
                    if (title || body) {
                      parts.push([title ? `## ${title}` : '', body].filter(Boolean).join('\n\n'))
                    }
                  }
                  if (typeof parsed.pr === 'string' && parsed.pr.trim()) {
                    parts.push(`PR: ${parsed.pr.trim()}`)
                  }
                  if (parts.length > 0) text = `[${rep.status}] ${parts.join('\n\n')}`
                } catch {
                  // leave status-only summary
                }
                return {
                  source: 'branch_history',
                  author: 'assistant',
                  url: `ticket://${p.parentTicketId}/report/${rep.id}`,
                  text,
                }
              })
        for (const item of branchHistoryReports) {
          inputs.push({
            id: -2,
            source: item.source,
            author: item.author,
            url: item.url,
            ...(item.title ? { title: item.title } : {}),
            text: item.text,
          })
        }
      }
      if (p.mode !== 'plan' && typeof p.planId === 'number') {
        for (const item of planContextItemsForTicket(c, ticketId)) {
          inputs.push({
            id: -1,
            source: item.source,
            author: item.author,
            url: item.url,
            ...(item.title ? { title: item.title } : {}),
            text: item.text,
          })
        }
      } else if (p.mode === 'plan' && typeof p.planId === 'number') {
        const convItem = planConversationContextItem(c, p.planId, ticketId)
        if (convItem) {
          inputs.push({
            id: -1,
            source: convItem.source,
            author: convItem.author,
            url: convItem.url,
            ...(convItem.title ? { title: convItem.title } : {}),
            text: convItem.text,
          })
        }
      }
      const files = [...fileMap.values()]
      const assignments = listAssignmentsDetailedForTicket(c.db, ticketId).map((a) => ({
        id: a.id,
        kind: a.role,
        status: a.status,
        accepted: a.accepted,
        ...(a.endedReason ? { endedReason: a.endedReason } : {}),
        reworkCount: getStateJson<number>(c.db, chainKey(ticketId, a.sessionRef, a.id)) ?? 0,
      }))
      const project = resolveTicketProject(c, p)
      const workspaceDir = resolveLocalWorkspaceDir(p)
      const resolvedMem = resolveEffectiveMemories(
        c.db,
        {
          project: project?.name ?? p.scope ?? undefined,
          role: roleCfg.name,
          ...(typeof p.planId === 'number' ? { planId: p.planId } : {}),
        },
        c.now(),
      )
      const memoryNotes = formatMemoryNotesPayload(resolvedMem)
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
              granted: Boolean(roleCfg.mcpServers?.includes(i.id)),
              toolCount: i.status.discoveredTools?.length ?? 0,
              state: i.status.state,
            }))
        : undefined
      return {
        ticketId: t.id,
        shortName: t.shortName,
        ...(routerNote ? { routerNote } : {}),
        role: roleCfg.name,
        collaboration: roleCfg.collaboration,
        dataClass: p.dataClass,
        capability: p.capability,
        initiator: p.initiator,
        source: p.source,
        ...(p.scope ? { scope: p.scope } : {}),
        ...(project
          ? {
              project: {
                name: project.name,
                kind: project.kind,
                location: projectLocation(project),
                ...(project.branch ? { branch: project.branch } : {}),
                ...(project.ownerRole ? { ownerRole: project.ownerRole } : {}),
                ...(project.description ? { description: project.description } : {}),
              },
            }
          : {}),
        ...(workspaceDir ? { workspaceDir } : {}),
        ...(p.inPlace ? { inPlace: true } : {}),
        ...(p.mode ? { mode: p.mode } : {}),
        ...(typeof p.planId === 'number' ? { planId: p.planId } : {}),
        ...(p.parentTicketId ? { parentTicketId: p.parentTicketId } : {}),
        ...(p.branchedFromCheckpointId
          ? { branchedFromCheckpointId: p.branchedFromCheckpointId }
          : {}),
        ...(availableMcps?.length ? { availableMcps } : {}),
        follows: ticketFollows(c, ticketId).map(({ url, closed }) => ({ url, closed })),
        prompt: rolePromptFor(ticketId, trigger, roleCfg, p.initiator, project),
        ...(memoryNotes.count > 0 ? { memoryNotes } : {}),
        inputs,
        ...(files.length ? { files } : {}),
        assignments,
      }
    },

    readReport(reportId: number): RoleReportContext | { error: string } {
      const r = getReportWithContext(c.db, reportId)
      if (!r) return { error: `no such report ${reportId}` }
      const data = JSON.parse(r.data) as {
        summary?: string
        deliverable?: Deliverable
        needsDecision?: boolean
        pr?: string
        verdict?: 'approve' | 'changes'
      }
      return {
        reportId,
        ticketId: r.ticketId,
        assignmentId: r.assignmentId,
        kind: r.role,
        status: r.status,
        ...(data.summary !== undefined ? { summary: data.summary } : {}),
        ...(data.deliverable ? { deliverable: data.deliverable } : {}),
        ...(data.needsDecision === true ? { needsDecision: true } : {}),
        ...(data.pr ? { pr: data.pr } : {}),
        ...(data.verdict ? { verdict: data.verdict } : {}),
      }
    },

    capabilityClasses(): string[] {
      return knownCapabilityClasses(c)
    },

    spawn(
      ticketId: string,
      role: string,
      args: { prompt: string; capability?: string; context?: ContextItem[] },
    ): RoleToolResult {
      return tx(c.db, () => {
        if (!liveTicket(c, ticketId)) return { ok: false, error: `ticket ${ticketId} is not live` }
        const p = ticketPlacement(c, ticketId)
        if (!p) return { ok: false, error: `no placement for ${ticketId}` }
        const revName = reviewRoleName(c)
        const isReview = role === revName && p.role !== role
        if (!isReview && p.role !== role)
          return { ok: false, error: `role ${role} does not own ${ticketId}` }
        const roleCfg = c.roles.find((r) => r.name === role)
        if (!roleCfg) return { ok: false, error: `unknown role ${role}` }
        if (args.capability) {
          const known = knownCapabilityClasses(c)
          if (!known.includes(args.capability)) {
            const hint = known.length ? ` Valid capability classes: ${known.join(', ')}.` : ''
            return {
              ok: false,
              error: `unknown capability class "${args.capability}": capability is a capability class, not a worker/profile name.${hint} Omit capability to inherit the ticket default (${p.capability ?? c.settings.defaultClass}).`,
            }
          }
        }
        if (!isReview && !roleCfg.workers.length) {
          return {
            ok: false,
            error: `role ${role} has no configured workers; complete the task directly and call report`,
          }
        }
        const project = resolveTicketProject(c, p)

        if (isReview) {
          const cycle = getReviewCycle(c, ticketId)
          if (!cycle || cycle.status !== 'reviewing')
            return { ok: false, error: `no active review_request for ${ticketId}` }
          if (cycle.reviewAssignmentId)
            return {
              ok: false,
              error: `solo reviewer already spawned a review worker for round ${cycle.round}`,
            }
          const authorRep = getReportStatusAndData(c.db, cycle.authorReportId)
          const authorSummary = authorRep
            ? (JSON.parse(authorRep.data) as { summary?: string }).summary
            : undefined
          const ref = cycle.pr || `superagent://${ticketId}`
          const context: ContextItem[] = [
            ...(authorSummary
              ? [
                  {
                    source: 'superagent',
                    author: 'author agent',
                    url: ref,
                    title: 'What the author says it did',
                    text: authorSummary,
                  },
                ]
              : []),
            ...(args.context ?? []),
          ]
          const cap = args.capability ?? c.settings.review?.capability ?? 'reviewer.readonly'
          const assignmentId = createAssignment(
            c,
            ticketId,
            workerPromptFor(ticketId, args.prompt, undefined, true, project),
            context,
            {
              cause: 'review',
              role: 'review',
            },
          )
          setStateJson(c.db, stateKey('assignment_cap', assignmentId), cap)
          setStateJson(c.db, stateKey('review_cycle', ticketId), {
            ...cycle,
            reviewAssignmentId: assignmentId,
          })
          journal(
            c,
            'role.spawned',
            { ticketId, assignmentId },
            { role, kind: 'review', round: cycle.round, capability: cap },
          )
          notePhase(c, ticketId)
          return { ok: true, assignmentId }
        }

        if (p.roleUnplaced)
          return { ok: false, error: `role ${role} is disallowed for data class ${p.dataClass}` }
        if (roleCfg.collaboration === 'solo') {
          if (hasSoloBlockingWorkAssignment(c.db, ticketId)) {
            return { ok: false, error: `solo role ${role} can only spawn one worker per ticket` }
          }
        }

        const mandate = getTicketMandateRaw<{ triggerId?: string }>(c.db, ticketId)!
        const trigger = mandate.triggerId ? loadTrigger(c, mandate.triggerId) : undefined
        const pending = workInputsPending(c, ticketId)
        const pendingItems = pending.flatMap((i) => [
          i.item,
          ...(i.triggerId ? fileContextItems(loadTrigger(c, i.triggerId)) : []),
        ])
        const hadWork = hasAnyWorkAssignment(c.db, ticketId)
        const origItems = !hadWork && trigger ? contextItemsForTrigger(trigger) : []
        const planItems =
          p.mode !== 'plan' && typeof p.planId === 'number'
            ? planContextItemsForTicket(c, ticketId)
            : []
        const context = [...planItems, ...origItems, ...pendingItems, ...(args.context ?? [])]
        const depth = pending.length
          ? Math.max(
              ...pending.map((i) =>
                i.triggerId ? (loadTrigger(c, i.triggerId).origin?.depth ?? 0) : 0,
              ),
            )
          : (trigger?.origin?.depth ?? 0)

        const assignmentId = createAssignment(
          c,
          ticketId,
          workerPromptFor(ticketId, args.prompt, trigger, false, project),
          context,
          {
            cause: 'accept',
            role: 'work',
            depth,
          },
        )
        if (args.capability)
          setStateJson(c.db, stateKey('assignment_cap', assignmentId), args.capability)
        bindInputsToAssignment(
          c.db,
          pending.map((i) => i.id),
          assignmentId,
        )
        deleteState(c.db, stateKey('lead_waiting_target', ticketId))
        deleteState(c.db, stateKey('role_final_report', ticketId))
        deleteState(c.db, stateKey('role_session_failed', ticketId))
        deleteState(c.db, modelErrorCountKey(ticketId, role))
        journal(
          c,
          'role.spawned',
          { ticketId, assignmentId },
          { role, kind: 'work', ...(args.capability ? { capability: args.capability } : {}) },
        )
        notePhase(c, ticketId)
        return { ok: true, assignmentId }
      })
    },

    steer(
      ticketId: string,
      role: string,
      args: { assignmentId: string; text: string },
    ): RoleToolResult {
      return tx(c.db, () => {
        if (!liveTicket(c, ticketId)) return { ok: false, error: `ticket ${ticketId} is not live` }
        const p = ticketPlacement(c, ticketId)
        if (!p || p.role !== role)
          return { ok: false, error: `role ${role} does not own ${ticketId}` }
        if (p.roleUnplaced)
          return { ok: false, error: `role ${role} is disallowed for data class ${p.dataClass}` }
        const roleCfg = c.roles.find((r) => r.name === role)
        if (!roleCfg) return { ok: false, error: `unknown role ${role}` }
        const target = getAssignmentForSteer(c.db, args.assignmentId, ticketId)
        if (!target || target.role !== 'work')
          return { ok: false, error: `unknown work assignment ${args.assignmentId}` }
        if (target.status !== 'ended')
          return { ok: false, error: `assignment ${args.assignmentId} is still ${target.status}` }
        if (!target.accepted || !target.sessionRef)
          return { ok: false, error: `assignment ${args.assignmentId} has no resumable session` }

        const pending = workInputsPending(c, ticketId)
        const waitingTarget = getStateJson<{
          assignmentId: string
          reportId: number
          attempt: number
          maxAttempts: number
        }>(c.db, stateKey('lead_waiting_target', ticketId))
        const isLeadAnswer =
          pending.length === 0 && waitingTarget?.assignmentId === args.assignmentId
        const key = chainKey(ticketId, target.sessionRef, target.id)
        const reworkCount = getStateJson<number>(c.db, key) ?? 0
        const maxRework = roleCfg.maxRework ?? DEFAULT_MAX_REWORK
        let leadAttempt = 0
        let leadMaxAttempts = 0
        if (isLeadAnswer) {
          const usedAnswers =
            getStateJson<number>(c.db, stateKey('lead_answer_count', ticketId)) ?? 0
          leadMaxAttempts = roleMaxLeadAnswers(roleCfg)
          if (!roleLeadFirstEnabled(roleCfg) || usedAnswers >= leadMaxAttempts) {
            return {
              ok: false,
              error: `lead_answer_limit (${leadMaxAttempts}) exceeded for ticket ${ticketId}; escalate to person via report(status: "waiting")`,
            }
          }
          leadAttempt = usedAnswers + 1
          setStateJson(c.db, stateKey('lead_answer_count', ticketId), leadAttempt)
          deleteState(c.db, stateKey('lead_waiting_target', ticketId))
        } else {
          deleteState(c.db, stateKey('lead_waiting_target', ticketId))
          if (pending.length === 0) {
            if (reworkCount >= maxRework) {
              return {
                ok: false,
                error: `max_rework (${maxRework}) exceeded for assignment ${args.assignmentId}`,
              }
            }
            setStateJson(c.db, key, reworkCount + 1)
          }
        }

        const pendingItems = pending.flatMap((i) => [
          i.item,
          ...(i.triggerId ? fileContextItems(loadTrigger(c, i.triggerId)) : []),
        ])
        const steerItem: ContextItem = {
          source: 'superagent',
          author: `role ${role}`,
          url: `superagent://${ticketId}`,
          title: pending.length
            ? 'Follow-up note'
            : isLeadAnswer
              ? 'Lead answer'
              : 'Rework instructions',
          text: args.text,
        }
        const depth = pending.length
          ? Math.max(
              ...pending.map((i) =>
                i.triggerId ? (loadTrigger(c, i.triggerId).origin?.depth ?? 0) : 0,
              ),
            )
          : undefined
        const prompt = `Continue work on ticket ${ticketId}; new instructions and messages are in the context file.`
        const assignmentId = createAssignment(c, ticketId, prompt, [...pendingItems, steerItem], {
          resumeRef: target.sessionRef,
          cause: 'followup',
          role: 'work',
          ...(depth !== undefined ? { depth } : {}),
        })
        bindInputsToAssignment(
          c.db,
          pending.map((i) => i.id),
          assignmentId,
        )
        deleteState(c.db, stateKey('role_final_report', ticketId))
        deleteState(c.db, stateKey('role_session_failed', ticketId))
        deleteState(c.db, modelErrorCountKey(ticketId, role))
        if (isLeadAnswer) {
          journal(
            c,
            'role.lead_answered',
            { ticketId, assignmentId },
            { role, target: args.assignmentId, attempt: leadAttempt, maxAttempts: leadMaxAttempts },
          )
        }
        journal(
          c,
          'role.steered',
          { ticketId, assignmentId },
          {
            role,
            target: args.assignmentId,
            rework: pending.length === 0 && !isLeadAnswer,
            count: pending.length === 0 && !isLeadAnswer ? reworkCount + 1 : reworkCount,
          },
        )
        notePhase(c, ticketId)
        return { ok: true, assignmentId }
      })
    },

    async report(ticketId: string, role: string, args): Promise<RoleToolResult> {
      const STALE_PLACEMENT = Symbol('stale_report_placement')
      const MAX_REPORT_PLACEMENT_ATTEMPTS = 3
      let precomputedDiffCheck: { verified: GitDiffTarget[]; errors: string[] } | undefined

      for (let attempt = 0; attempt < MAX_REPORT_PLACEMENT_ATTEMPTS; attempt++) {
        if (!liveTicket(c, ticketId)) return { ok: false, error: `ticket ${ticketId} is not live` }
        const initialPlacement = ticketPlacement(c, ticketId)
        if (!initialPlacement) return { ok: false, error: `no placement for ${ticketId}` }
        const initialRevName = reviewRoleName(c)
        const initialSnapshot = reportPlacementSnapshotKey(initialPlacement, initialRevName)

        let precomputedReviewFileLinks: UiActionLink[] | undefined
        let precomputedReportFileLinks: UiActionLink[] | undefined

        if (role === initialRevName && initialPlacement.role !== role) {
          const initialCycle = getReviewCycle(c, ticketId)
          if (!initialCycle || initialCycle.status !== 'reviewing') {
            return { ok: false, error: `no active review for ${ticketId}` }
          }
          if (!initialCycle.reviewAssignmentId || !initialCycle.reviewWorkerReportId) {
            return {
              ok: false,
              error: `reviewer must spawn a review worker and receive its ready report first`,
            }
          }
          if (args.status === 'ready') {
            const verdict = args.verdict ?? 'approve'
            const maxRounds = c.settings.review?.maxRounds ?? 2
            if (verdict === 'approve' || initialCycle.round >= maxRounds) {
              const reviewText = args.summary ?? verdict
              precomputedReviewFileLinks = await reportFileLinksAsync(
                c,
                initialPlacement,
                reviewText,
              )
            }
          }
        } else if (initialPlacement.role === role) {
          const initialRoleCfg = c.roles.find((r) => r.name === role)
          if (!initialRoleCfg) return { ok: false, error: `unknown role ${role}` }
          const initialCycle = getReviewCycle(c, ticketId)
          if (hasUnreportedActiveWorkAssignment(c.db, ticketId)) {
            return {
              ok: false,
              error: `cannot report ${args.status} while a worker assignment is pending or running; end your turn and wait for the worker report`,
            }
          }
          const initialHasWorkerReady = hasWorkerReadyReport(c.db, ticketId)
          const initialIsPlanMode = initialPlacement.mode === 'plan'
          const initialCanDirectComplete =
            initialRoleCfg.collaboration === 'solo' || initialIsPlanMode
          if (args.status === 'ready') {
            if (
              initialCycle &&
              ['reviewing', 'verdict_given', 'reworking', 'wrapping_up'].includes(
                initialCycle.status,
              )
            ) {
              return {
                ok: false,
                error: `cannot report ready while review is in ${initialCycle.status}`,
              }
            }
            if (!initialCanDirectComplete && !initialHasWorkerReady) {
              return { ok: false, error: `cannot report ready before a worker reports ready` }
            }
          }
          const initialLatestWorkId = getLatestWorkAssignmentId(c.db, ticketId)
          if (!initialCanDirectComplete && !initialLatestWorkId) {
            return { ok: false, error: `no worker assignment for ${ticketId}` }
          }

          const initialPlanScoped = isPlanScopedPlacement(initialPlacement)
          const initialHasPlanSession = Boolean(
            initialPlanScoped && c.planSessions && typeof initialPlacement.planId === 'number',
          )
          const initialNormalizedDeliverable = args.deliverable
            ? {
                ...args.deliverable,
                ...(initialHasPlanSession && !args.deliverable.kind
                  ? { kind: 'handoff' as const }
                  : {}),
              }
            : undefined
          const initialFullText = initialNormalizedDeliverable
            ? renderDeliverable(initialNormalizedDeliverable)
            : (args.summary ?? `${ticketId} is ${args.status}.`)
          precomputedReportFileLinks =
            (args.status as string) === 'progress'
              ? []
              : await reportFileLinksAsync(c, initialPlacement, initialFullText)
          if (
            Array.isArray(args.diffTargets) &&
            args.diffTargets.length > 0 &&
            precomputedDiffCheck === undefined
          ) {
            precomputedDiffCheck = await verifyGitDiffTargets(args.diffTargets)
          }
        } else {
          return { ok: false, error: `role ${role} does not own ${ticketId}` }
        }

        const txResult = tx(c.db, (): RoleToolResult | typeof STALE_PLACEMENT => {
          if (!liveTicket(c, ticketId))
            return { ok: false, error: `ticket ${ticketId} is not live` }
          const p = ticketPlacement(c, ticketId)
          if (!p) return { ok: false, error: `no placement for ${ticketId}` }
          const revName = reviewRoleName(c)
          if (reportPlacementSnapshotKey(p, revName) !== initialSnapshot) {
            return STALE_PLACEMENT
          }

          if (role === revName && p.role !== role) {
            const cycle = getReviewCycle(c, ticketId)
            if (!cycle || cycle.status !== 'reviewing')
              return { ok: false, error: `no active review for ${ticketId}` }
            if (!cycle.reviewAssignmentId || !cycle.reviewWorkerReportId) {
              return {
                ok: false,
                error: `reviewer must spawn a review worker and receive its ready report first`,
              }
            }
            if (args.status !== 'ready') {
              const reasons = [args.status]
              journal(
                c,
                'review.unplaced',
                { ticketId, assignmentId: cycle.reviewAssignmentId },
                { reasons },
              )
              setStateJson(c.db, stateKey('review_cycle', ticketId), {
                ...cycle,
                status: 'unplaced',
                reasons,
              })
              enqueueRoleCard(c, {
                kind: 'worker_report',
                ticketId,
                role: p.role!,
                assignmentId: cycle.authorAssignmentId,
                reportId: cycle.authorReportId,
                status: 'ready',
                review: { status: 'unplaced', rounds: cycle.round, reasons },
              })
              notePhase(c, ticketId)
              return { ok: true }
            }
            const verdict = args.verdict ?? 'approve'
            const maxRounds = c.settings.review?.maxRounds ?? 2
            if (
              (verdict === 'approve' || cycle.round >= maxRounds) &&
              precomputedReviewFileLinks === undefined
            ) {
              return STALE_PLACEMENT
            }
            const reportId = insertReport(c.db, {
              ticketId,
              assignmentId: cycle.reviewAssignmentId,
              status: 'ready',
              data: { status: 'ready', verdict, summary: args.summary },
              at: c.now(),
              origin: 'review',
            })
            journal(
              c,
              'review.verdict',
              { ticketId, assignmentId: cycle.reviewAssignmentId },
              { round: cycle.round, verdict },
            )
            if (verdict === 'approve' || cycle.round >= maxRounds) {
              const reviewText = args.summary ?? verdict
              const reviewBlocked = verdict === 'changes' && cycle.round >= maxRounds
              appendRoleOutcomeConversation(c, ticketId, role, p, {
                status: 'ready',
                event: reviewBlocked ? 'blocked' : 'ready',
                fullText: reviewText,
                verdict,
                needsPerson: reviewBlocked,
                phaseHint: reviewBlocked ? 'person/review' : undefined,
                notifyMainWhenPlanStep: false,
                fileLinks: precomputedReviewFileLinks,
              })
            } else {
              const text = (args.summary ?? `Round ${cycle.round} review requested changes`)
                .trim()
                .slice(0, 2000)
              if (text) {
                insertActivity(c.db, {
                  ticketId,
                  assignmentId: `role:${role}`,
                  kind: 'text',
                  text,
                  at: c.now(),
                })
              }
            }
            const nextCycle: ReviewCycle = {
              ...cycle,
              status: 'verdict_given',
              reviewReportId: reportId,
              verdict,
              verdictSummary: args.summary,
            }
            setStateJson(c.db, stateKey('review_cycle', ticketId), nextCycle)
            finishReviewVerdict(c, ticketId, nextCycle)
            notePhase(c, ticketId)
            return { ok: true, reportId }
          }

          if (p.role !== role) return { ok: false, error: `role ${role} does not own ${ticketId}` }
          const roleCfg = c.roles.find((r) => r.name === role)
          if (!roleCfg) return { ok: false, error: `unknown role ${role}` }
          const cycle = getReviewCycle(c, ticketId)
          const unreportedActiveWork = hasUnreportedActiveWorkAssignment(c.db, ticketId)
          const hasWorkerReady = hasWorkerReadyReport(c.db, ticketId)
          if (unreportedActiveWork) {
            return {
              ok: false,
              error: `cannot report ${args.status} while a worker assignment is pending or running; end your turn and wait for the worker report`,
            }
          }
          const isPlanMode = p.mode === 'plan'
          const canDirectComplete = roleCfg.collaboration === 'solo' || isPlanMode
          if (args.status === 'ready') {
            if (
              cycle &&
              ['reviewing', 'verdict_given', 'reworking', 'wrapping_up'].includes(cycle.status)
            ) {
              return { ok: false, error: `cannot report ready while review is in ${cycle.status}` }
            }
            if (!canDirectComplete && !hasWorkerReady) {
              return { ok: false, error: `cannot report ready before a worker reports ready` }
            }
          }

          const latestWorkId = getLatestWorkAssignmentId(c.db, ticketId)
          if (!canDirectComplete && !latestWorkId)
            return { ok: false, error: `no worker assignment for ${ticketId}` }

          if ((args.status as string) !== 'progress' && precomputedReportFileLinks === undefined) {
            return STALE_PLACEMENT
          }

          let verifiedDiffTargets: GitDiffTarget[] = []
          if (Array.isArray(args.diffTargets) && args.diffTargets.length > 0) {
            if (precomputedDiffCheck === undefined) {
              return STALE_PLACEMENT
            }
            const diffCheck = precomputedDiffCheck
            if (diffCheck.verified.length === 0) {
              return {
                ok: false,
                error: `invalid diffTargets: ${diffCheck.errors.join('; ') || 'check repoPath and branch refs'}`,
              }
            }
            verifiedDiffTargets = diffCheck.verified
          }

          const pending = workInputsPending(c, ticketId)
          const needsDirectAssignment =
            canDirectComplete &&
            (!latestWorkId || (args.status === 'ready' && !hasWorkerReady) || pending.length > 0)
          let reportAssignmentId: string
          if (needsDirectAssignment) {
            const directId = `A-solo-${randomUUID().slice(0, 8)}`
            const depth = pending.length
              ? Math.max(
                  ...pending.map((i) =>
                    i.triggerId ? (loadTrigger(c, i.triggerId).origin?.depth ?? 0) : 0,
                  ),
                )
              : latestWorkId
                ? runDepth(c, latestWorkId)
                : 0
            insertEndedDirectAssignmentWithDepth(c.db, {
              id: directId,
              ticketId,
              endedReason: 'solo_direct',
              createdAt: c.now(),
              depth,
            })
            bindInputsToAssignment(
              c.db,
              pending.map((i) => i.id),
              directId,
            )
            reportAssignmentId = directId
          } else {
            reportAssignmentId = latestWorkId!
          }

          const isPlanScoped = isPlanScopedPlacement(p)
          const hasPlanSession = Boolean(
            isPlanScoped && c.planSessions && typeof p.planId === 'number',
          )
          const normalizedDeliverable = args.deliverable
            ? {
                ...args.deliverable,
                ...(hasPlanSession && !args.deliverable.kind ? { kind: 'handoff' as const } : {}),
              }
            : undefined
          const fullText = normalizedDeliverable
            ? renderDeliverable(normalizedDeliverable)
            : (args.summary ?? `${ticketId} is ${args.status}.`)
          const reportFileUiLinks =
            (args.status as string) === 'progress' ? [] : (precomputedReportFileLinks ?? [])
          const reportFiles = reportFileUiLinks
            .map((link) => (typeof link.payload.path === 'string' ? link.payload.path : ''))
            .filter(Boolean)
          const reportDiffUiLinks =
            (args.status as string) === 'progress'
              ? []
              : reportDiffLinks(verifiedDiffTargets, ticketId, p.project)
          const reportData = {
            status: args.status,
            ...(args.summary !== undefined ? { summary: args.summary } : {}),
            ...(args.verdict ? { verdict: args.verdict } : {}),
            ...(normalizedDeliverable ? { deliverable: normalizedDeliverable } : {}),
            ...(args.needsDecision === true ? { needsDecision: true } : {}),
            ...(args.pr ? { pr: args.pr } : {}),
            ...(reportFiles.length ? { files: reportFiles } : {}),
            ...(verifiedDiffTargets.length ? { diffTargets: verifiedDiffTargets } : {}),
          }
          const reportId = insertReport(c.db, {
            ticketId,
            assignmentId: reportAssignmentId,
            status: args.status,
            data: reportData,
            at: c.now(),
            origin: 'role',
          })
          if ((args.status as string) !== 'progress') {
            clearSnoozeInTx(c, 'ticket', ticketId, { reason: 'new_report' })
          }
          deleteState(c.db, stateKey('lead_waiting_target', ticketId))
          deleteState(c.db, stateKey('role_session_failed', ticketId))
          deleteState(c.db, stateKey('role_session_active', ticketId))
          if (!findActiveAssignmentId(c.db, ticketId)) {
            deleteState(c.db, stateKey('ticket_profile_override', ticketId))
          }
          deleteState(c.db, modelErrorCountKey(ticketId, role))
          setStateJson(c.db, stateKey('role_final_report', ticketId), reportId)
          journal(
            c,
            'role.reported',
            { ticketId, ...(needsDirectAssignment ? { assignmentId: reportAssignmentId } : {}) },
            {
              role,
              status: args.status,
              reportId,
              ...(args.verdict ? { verdict: args.verdict } : {}),
              ...(needsDirectAssignment ? { direct: true } : {}),
            },
          )
          let planCard: PlanCardPayload | undefined
          if (isPlanMode && args.status === 'ready' && typeof p.planId === 'number') {
            const planRow = getPlanById(c.db, p.planId)
            if (planRow && planRow.status === 0) {
              const fallbackBody = args.deliverable?.body ?? args.summary
              const sub = submitPlanDraftInTx(c, p.planId, role, {
                bodyMarkdown: fallbackBody,
                summary: args.summary,
              })
              if (sub.ok) planCard = sub.card
            }
            planCard ??= buildPlanCard(c, p.planId)
          }
          let submittedPlanLinks: UiActionLink[] | undefined
          if (!isPlanMode && args.status !== 'dropped') {
            const subKey = stateKey('ticket_submitted_plans', ticketId)
            const submittedPlans = getStateJson<
              Array<{ planId: number; slug: string; title: string }>
            >(c.db, subKey)
            if (submittedPlans?.length) {
              if (!isPlanScoped) {
                const primary = submittedPlans.at(-1)!
                planCard = buildPlanCard(c, primary.planId)
              }
              const extraPlans = planCard
                ? submittedPlans.filter((sp) => sp.planId !== planCard!.planId)
                : submittedPlans
              if (extraPlans.length > 0) {
                submittedPlanLinks = extraPlans.map((sp) => ({
                  kind: 'open_plan' as const,
                  label: `查看计划：${sp.title}`,
                  payload: { planId: sp.planId, slug: sp.slug },
                }))
              }
              deleteState(c.db, subKey)
            }
          }
          const channel = ticketChannel(c, ticketId)
          const openFollows =
            !isPlanScoped && ticketFollows(c, ticketId).filter((f) => !f.closed).length > 0
          const reviewNeedsPerson =
            cycle?.status === 'changes_exhausted' || cycle?.status === 'unplaced'
          const needsPerson = openFollows || reviewNeedsPerson || args.needsDecision === true
          const reportLinks = [...(args.pr ? [args.pr] : []), ...(args.deliverable?.links ?? [])]
          const relayActive = Boolean(c.mainSession.relay)
          const cardEvent: TaskCardPayload['event'] =
            args.status === 'waiting' || args.status === 'blocked' || args.status === 'failed'
              ? args.status
              : 'ready'
          const stepNeedsAttention = args.status !== 'ready' || needsPerson
          const phaseHint =
            args.status === 'waiting'
              ? 'person/answer'
              : args.status === 'blocked'
                ? 'person/blocked'
                : args.status === 'failed'
                  ? 'person/failed'
                  : needsPerson
                    ? 'person/review'
                    : 'ended'
          const relayUiLinks = [
            ...(submittedPlanLinks ?? []),
            ...reportDiffUiLinks,
            ...reportFileUiLinks,
          ]
          const outcomeUiLinks = [...(submittedPlanLinks ?? []), ...reportDiffUiLinks]
          const baseRelayMeta: Omit<RelayDeliveryMeta, 'emitMainCard'> = {
            speaker: 'role',
            author: role,
            role,
            status: args.status,
            event: cardEvent,
            ...(args.verdict ? { verdict: args.verdict } : {}),
            ...(args.deliverable?.title ? { deliverableTitle: args.deliverable.title } : {}),
            ...(reportLinks.length ? { links: reportLinks } : {}),
            needsPerson: stepNeedsAttention,
            phaseHint,
            ...(relayUiLinks.length ? { uiLinks: relayUiLinks } : {}),
            rawText: fullText,
          }

          supersedePendingRelays(c, ticketId)
          if (args.status === 'dropped') {
            endTicket(c, ticketId, 'dropped')
            archiveTicketRecord(c, ticketId, { by: 'system', at: c.now(), reason: 'dropped' })
          } else if (args.status === 'ready') {
            const { tell, longLived } =
              getTicketMandateRaw<{ tell?: string; longLived?: boolean }>(c.db, ticketId) ?? {}
            const keptQuiet = tell === 'needed' && !personWaiting(c, ticketId) && !reviewNeedsPerson
            const text = args.deliverable
              ? renderDeliverable(args.deliverable)
              : (args.summary ?? 'Done.')
            if (isPlanScoped) {
              appendRoleOutcomeConversation(c, ticketId, role, p, {
                status: args.status,
                event: cardEvent,
                fullText,
                reportId,
                verdict: args.verdict,
                deliverableTitle: args.deliverable?.title,
                links: reportLinks,
                needsPerson: stepNeedsAttention,
                phaseHint,
                uiLinks: outcomeUiLinks,
                fileLinks: reportFileUiLinks,
                notifyMainWhenPlanStep: hasPlanSession ? false : stepNeedsAttention,
              })
              if (hasPlanSession) {
                if (!needsPerson) clearPlanLeadAttempts(c, ticketId)
                const stepRow =
                  typeof p.planStepId === 'number'
                    ? getPlanStepSummary(c.db, p.planStepId)
                    : undefined
                enqueuePlanCard(c, {
                  kind: 'child_report',
                  planId: p.planId!,
                  ticketId,
                  ...(stepRow?.stepKey ? { stepKey: stepRow.stepKey } : {}),
                  reportId,
                  status: 'ready',
                  ...(stepNeedsAttention ? { needsPerson: true } : {}),
                })
              }
              if (keptQuiet) {
                journal(
                  c,
                  'report.kept_quiet',
                  { ticketId, assignmentId: reportAssignmentId },
                  { rule_tell: 'needed' },
                )
              } else if (!needsPerson || isLocalGuiChannel(c, channel)) {
                // Plan intermediate steps stay out of Router relay; urgent GUI step cards were already emitted synchronously above.
                enqueueReply(c, ticketId, channel, text, { skipConversation: true })
              } else {
                speak(c, ticketId, channel, reportId, text, {
                  ...baseRelayMeta,
                  emitMainCard: false,
                })
              }
            } else if (planCard) {
              appendRoleOutcomeConversation(c, ticketId, role, p, {
                status: args.status,
                event: cardEvent,
                fullText,
                reportId,
                verdict: args.verdict,
                deliverableTitle: args.deliverable?.title,
                links: reportLinks,
                needsPerson: stepNeedsAttention,
                phaseHint,
                planCard,
                uiLinks: outcomeUiLinks,
                fileLinks: reportFileUiLinks,
              })
              if (keptQuiet) {
                journal(
                  c,
                  'report.kept_quiet',
                  { ticketId, assignmentId: reportAssignmentId },
                  { rule_tell: 'needed' },
                )
              } else if (isLocalGuiChannel(c, channel)) {
                enqueueReply(c, ticketId, channel, text, { skipConversation: true })
              } else {
                speak(c, ticketId, channel, reportId, text, {
                  ...baseRelayMeta,
                  emitMainCard: false,
                })
              }
            } else if (keptQuiet) {
              journal(
                c,
                'report.kept_quiet',
                { ticketId, assignmentId: reportAssignmentId },
                { rule_tell: 'needed' },
              )
            } else {
              const shortSoloGui =
                isLocalGuiChannel(c, channel) &&
                !needsPerson &&
                !summarizeForMainCard(fullText, {
                  title: args.deliverable?.title,
                  links: reportLinks,
                }).hasFullReport &&
                !hasConcurrentRelayWork(c, ticketId)
              const urgentGui = isLocalGuiChannel(c, channel) && needsPerson
              if (shortSoloGui || urgentGui || !relayActive) {
                appendRoleOutcomeConversation(c, ticketId, role, p, {
                  status: args.status,
                  event: cardEvent,
                  fullText,
                  reportId,
                  verdict: args.verdict,
                  deliverableTitle: args.deliverable?.title,
                  links: reportLinks,
                  needsPerson: stepNeedsAttention,
                  phaseHint,
                  uiLinks: outcomeUiLinks,
                  fileLinks: reportFileUiLinks,
                })
              }
              if (shortSoloGui || urgentGui) {
                enqueueReply(c, ticketId, channel, text, { skipConversation: true })
              } else {
                speak(c, ticketId, channel, reportId, text, {
                  ...baseRelayMeta,
                  emitMainCard: relayActive,
                })
              }
            }
            if (!longLived && !needsPerson) endTicket(c, ticketId, 'ready')
          } else {
            appendRoleOutcomeConversation(c, ticketId, role, p, {
              status: args.status,
              event: cardEvent,
              fullText,
              reportId,
              verdict: args.verdict,
              deliverableTitle: args.deliverable?.title,
              links: reportLinks,
              needsPerson: true,
              phaseHint,
              planCard,
              uiLinks: outcomeUiLinks,
              fileLinks: reportFileUiLinks,
              notifyMainWhenPlanStep: hasPlanSession ? false : true,
            })
            if (hasPlanSession) {
              const stepRow =
                typeof p.planStepId === 'number'
                  ? getPlanStepSummary(c.db, p.planStepId)
                  : undefined
              const waitingAttempt =
                args.status === 'waiting' ? getPlanLeadAttempts(c, ticketId) + 1 : undefined
              enqueuePlanCard(c, {
                kind: 'child_report',
                planId: p.planId!,
                ticketId,
                ...(stepRow?.stepKey ? { stepKey: stepRow.stepKey } : {}),
                reportId,
                status: args.status,
                needsPerson: true,
                ...(waitingAttempt !== undefined
                  ? {
                      waitingAttempt,
                      maxWaitingAttempts: MAX_PLAN_LEAD_CONTINUES,
                      ...(waitingAttempt > MAX_PLAN_LEAD_CONTINUES ? { mustEscalate: true } : {}),
                    }
                  : {}),
              })
            }
            const statusText = args.summary ?? `${ticketId} is ${args.status}.`
            if (isLocalGuiChannel(c, channel)) {
              enqueueReply(c, ticketId, channel, statusText, { skipConversation: true })
            } else {
              speak(c, ticketId, channel, reportId, statusText, {
                ...baseRelayMeta,
                needsPerson: true,
                emitMainCard: false,
              })
            }
          }
          notePhase(c, ticketId)
          return { ok: true, reportId }
        })
        if (txResult !== STALE_PLACEMENT) return txResult
      }
      return {
        ok: false,
        error: `ticket ${ticketId} placement changed while validating report; please retry`,
      }
    },

    handback(
      ticketId: string,
      role: string,
      args: { reason: string; deliverable?: Deliverable; endTicket?: boolean },
    ): RoleToolResult {
      return tx(c.db, () => {
        if (!liveTicket(c, ticketId)) return { ok: false, error: `ticket ${ticketId} is not live` }
        const p = ticketPlacement(c, ticketId)
        if (!p || p.role !== role)
          return { ok: false, error: `role ${role} does not own ${ticketId}` }
        const pending = workInputsPending(c, ticketId)
        const latestRow = pending.at(-1) ?? getLatestTicketInput(c.db, ticketId)
        bindInputsToAssignment(
          c.db,
          pending.map((i) => i.id),
          'handback',
        )
        deleteState(c.db, stateKey('lead_waiting_target', ticketId))
        deleteState(c.db, stateKey('role_session_active', ticketId))

        let handbackReportId: number | undefined
        if (args.deliverable && args.deliverable.body.trim()) {
          const latestWorkId = getLatestWorkAssignmentId(c.db, ticketId)
          let assignmentId: string
          if (latestWorkId) {
            assignmentId = latestWorkId
          } else {
            assignmentId = `A-handback-${randomUUID().slice(0, 8)}`
            insertEndedDirectAssignmentWithDepth(c.db, {
              id: assignmentId,
              ticketId,
              endedReason: 'handback',
              createdAt: c.now(),
              depth: 0,
            })
          }
          handbackReportId = insertReport(c.db, {
            ticketId,
            assignmentId,
            status: 'ready',
            data: { status: 'ready', summary: args.reason, deliverable: args.deliverable },
            at: c.now(),
            origin: 'handback',
          })
        }

        const orig = latestRow?.triggerId ? loadTrigger(c, latestRow.triggerId) : undefined
        const item = latestRow?.item
        const hbId = `handback:${ticketId}:${randomUUID().slice(0, 8)}`
        const trigger: Trigger = {
          id: hbId,
          source: orig?.source ?? p.source,
          kind: 'message',
          threadId: orig?.threadId ?? `${hbId}:thread`,
          threadUrl: orig?.threadUrl ?? `superagent://${ticketId}/handback`,
          guidance: orig?.guidance ?? '',
          ...(p.inPlace || orig?.inPlace ? { inPlace: true } : {}),
          ...(p.scope || orig?.scope ? { scope: p.scope ?? orig?.scope } : {}),
          actor: orig?.actor ?? { login: p.initiator, human: true },
          addressed: orig?.addressed ?? 'direct',
          text: item?.text ?? args.reason,
          channel: ticketChannel(c, ticketId),
          meta: {
            ...(orig?.meta ?? {}),
            handbackFrom: ticketId,
            handbackReason: args.reason,
            ...(handbackReportId !== undefined ? { handbackReportId } : {}),
          },
        }
        insertTriggerRow(c.db, {
          id: trigger.id,
          threadId: trigger.threadId,
          trigger,
          disposition: 'queued',
          reason: null,
          receivedAt: c.now(),
        })
        journal(
          c,
          'role.handback',
          { ticketId, triggerId: trigger.id },
          {
            role,
            reason: args.reason,
            ...(handbackReportId !== undefined ? { reportId: handbackReportId } : {}),
            ...(args.endTicket ? { endTicket: true } : {}),
          },
        )
        const hbText = `Handed back to Router: ${args.reason}`.trim().slice(0, 2000)
        insertActivity(c.db, {
          ticketId,
          assignmentId: `role:${role}`,
          kind: 'text',
          text: hbText,
          at: c.now(),
        })
        // The person asked in this ticket, so the handoff is part of its conversation: roles may
        // pack user-facing answers into the reason, and a silent log-only handback leaves the
        // ticket conversation looking unanswered.
        const deliverableHint = args.deliverable?.title?.trim()
          ? `\n\n定稿交付物：${args.deliverable.title.trim()}`
          : ''
        if (handbackReportId !== undefined) {
          // Keep a final report anchor so the origin ticket never drops to `idle` if Router
          // finishes without a proposal or if a linked proposal is later cancelled/expired.
          setStateJson(c.db, stateKey('role_final_report', ticketId), handbackReportId)
        }
        appendRoleOutcomeConversation(c, ticketId, role, p, {
          status: 'handback',
          event: 'handback',
          fullText:
            handbackReportId !== undefined
              ? `**移交主会话审批**（等待生成确认卡片）：\n\n${args.reason}${deliverableHint}`
              : `**移交 Router 处理**（超出本工单范围的事项）：\n\n${args.reason}${deliverableHint}`,
          ...(handbackReportId !== undefined ? { phaseHint: 'working' } : {}),
          needsPerson: false,
          notifyMainWhenPlanStep: false,
          preserveMainText: true,
        })
        if (args.endTicket === true && handbackReportId === undefined) {
          endTicket(c, ticketId, 'handback')
        }
        enqueueEffect(c, 'eval', { triggerId: trigger.id })
        deleteState(c.db, modelErrorCountKey(ticketId, role))
        notePhase(c, ticketId)
        return {
          ok: true,
          ticketId,
          ...(handbackReportId !== undefined ? { reportId: handbackReportId } : {}),
        }
      })
    },

    askUserQuestion(
      ticketId: string,
      role: string,
      args: AskUserQuestionInput,
    ): { ok: true; questionId: string; status: 'pending' } | { ok: false; error: string } {
      const out = tx(c.db, () => {
        if (!liveTicket(c, ticketId))
          return { ok: false as const, error: `ticket ${ticketId} is not live` }
        const p = ticketPlacement(c, ticketId)
        if (!p || p.role !== role)
          return { ok: false as const, error: `role ${role} does not own ${ticketId}` }
        if (isPlanScopedPlacement(p)) {
          return {
            ok: false as const,
            error:
              'ask_user_question cannot be called directly from a Plan step ticket; call report(status: "waiting", summary: ...) so the Plan Orchestrator can answer or escalate to the person.',
          }
        }
        const handedOverPlanId = getState(c.db, stateKey('plan_handed_over', ticketId))
        if (handedOverPlanId !== undefined) {
          return {
            ok: false as const,
            error: `plan #${handedOverPlanId} was already handed over to its PlanSession via submit_plan; do not call ask_user_question on this ticket — finish with report(status: "ready", ...) so PlanSession mediates review and questions in plan:${handedOverPlanId}.`,
          }
        }
        const unreportedActiveWork = hasUnreportedActiveWorkAssignment(c.db, ticketId)
        if (unreportedActiveWork) {
          return {
            ok: false as const,
            error:
              'cannot call ask_user_question while a worker assignment is pending or running; end your turn and wait for the worker report',
          }
        }
        const normalized = normalizeQuestionItems(args.questions)
        if (!normalized.ok) return { ok: false as const, error: normalized.error }

        dismissPendingQuestionsForTicket(c, ticketId, 'superseded')
        const card = createUserQuestionInTx(c, {
          callerKind: 'role',
          role,
          ticketId,
          channelTo: 'main',
          initiator: p.initiator,
          title: args.title,
          context: args.context,
          relatedTicketIds: args.relatedTicketIds,
          whyBlocked: args.whyBlocked,
          questions: normalized.items,
        })
        deleteState(c.db, stateKey('lead_waiting_target', ticketId))
        deleteState(c.db, stateKey('role_session_failed', ticketId))
        deleteState(c.db, stateKey('role_session_active', ticketId))
        supersedePendingRelays(c, ticketId)

        const summaryText = formatQuestionSummaryText(card)
        // What this question answers, resolved from the ticket's inputs: a client cannot derive it.
        const answersTo = personMessageAnswered(c.db, ticketId)
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'role',
            author: role,
            role,
            ticketId,
            to: 'main',
            origin: 'forwarded',
            originMeta: {
              sourceKind: 'role',
              ticketId,
              role,
              ...(answersTo ? { answersTo } : {}),
            },
            status: 'waiting',
            questionCard: card,
            text: summaryText,
          },
          c.notifyChange,
        )
        const channel = ticketChannel(c, ticketId)
        if (channel.source !== 'gui') {
          enqueueReply(c, ticketId, channel, formatQuestionPlainText(card), {
            skipConversation: true,
          })
        }
        journal(
          c,
          'question.asked',
          { ticketId },
          {
            questionId: card.questionId,
            callerKind: 'role',
            role,
            count: card.questions.length,
            hasContext: Boolean(card.context),
          },
        )
        notePhase(c, ticketId)
        c.notifyChange?.({ kind: 'question', questionId: card.questionId, ticketId, to: 'main' })
        c.notifyChange?.({ kind: 'ticket', ticketId })
        return { ok: true as const, questionId: card.questionId, status: 'pending' as const }
      })
      if (out.ok) onStateChanged?.()
      return out
    },

    canAskStructuredQuestion(ticketId: string): {
      allowed: boolean
      isPlanStep: boolean
      hasPending: boolean
    } {
      const p = ticketPlacement(c, ticketId)
      const isPlanStep = isPlanScopedPlacement(p)
      const hasPending = hasPendingQuestionForTicket(c.db, ticketId)
      const hasActiveWorker = hasUnreportedActiveWorkAssignment(c.db, ticketId)
      const handedOverPlan = hasState(c.db, stateKey('plan_handed_over', ticketId))
      return {
        allowed: !isPlanStep && !hasPending && !hasActiveWorker && !handedOverPlan,
        isPlanStep,
        hasPending,
      }
    },

    confirmedMemorySection(ticketId: string, role: string): string | undefined {
      const p = ticketPlacement(c, ticketId)
      if (!p) return undefined
      const project = resolveTicketProject(c, p)
      const resolved = resolveEffectiveMemories(
        c.db,
        {
          project: project?.name ?? p.scope ?? undefined,
          role: role || p.role,
          ...(typeof p.planId === 'number' ? { planId: p.planId } : {}),
        },
        c.now(),
      )
      return formatConfirmedMemoryAdaptiveText(resolved) || undefined
    },

    saveMemory(
      ticketId: string,
      role: string,
      args: {
        scopeKind: 'plan' | 'role' | 'project'
        key: string
        abstract: string
        content?: string
      },
    ) {
      const p = ticketPlacement(c, ticketId)
      if (!p) return { ok: false as const, error: `no placement for ${ticketId}` }
      const project = resolveTicketProject(c, p)
      let scopeId = ''
      if (args.scopeKind === 'plan') {
        if (typeof p.planId !== 'number') {
          return { ok: false as const, error: `ticket ${ticketId} is not linked to a Plan` }
        }
        scopeId = String(p.planId)
      } else if (args.scopeKind === 'role') {
        scopeId = role || p.role || ''
        if (!scopeId) return { ok: false as const, error: 'missing role name for role memory' }
      } else if (args.scopeKind === 'project') {
        scopeId = project?.name ?? p.scope ?? ''
        if (!scopeId)
          return { ok: false as const, error: `ticket ${ticketId} is not bound to a project` }
      } else {
        return {
          ok: false as const,
          error: 'Role save_memory scopeKind must be "plan", "role", or "project"',
        }
      }
      const res = saveMemory(c, {
        horizon: args.scopeKind === 'plan' ? 'short' : 'long',
        scopeKind: args.scopeKind,
        scopeId,
        trust: 'note',
        key: args.key,
        abstract: args.abstract,
        content: args.content,
        sourceKind: 'agent',
        sourceRef: ticketId,
        createdBy: role || 'role',
      })
      if (!res.ok) return { ok: false as const, error: res.error }
      onStateChanged?.()
      return { ok: true as const, memory: res.memory }
    },

    readMemory(ticketId: string, role: string, args: { id?: number; key?: string }) {
      const p = ticketPlacement(c, ticketId)
      if (!p) return { ok: false as const, error: `no placement for ${ticketId}` }
      const project = resolveTicketProject(c, p)
      return readVisibleMemory(
        c.db,
        {
          project: project?.name ?? p.scope ?? undefined,
          role: role || p.role,
          ...(typeof p.planId === 'number' ? { planId: p.planId } : {}),
        },
        args,
        c.now(),
      )
    },

    listMemories(
      ticketId: string,
      role: string,
      args?: { scopeKind?: MemoryScopeKind; keyPrefix?: string; query?: string },
    ) {
      const p = ticketPlacement(c, ticketId)
      if (!p) return { error: `no placement for ${ticketId}` }
      const project = resolveTicketProject(c, p)
      return {
        items: listVisibleMemories(
          c.db,
          {
            project: project?.name ?? p.scope ?? undefined,
            role: role || p.role,
            ...(typeof p.planId === 'number' ? { planId: p.planId } : {}),
          },
          args,
        ),
      }
    },

    recordGuardEvent(kind, meta) {
      journal(c, kind, { ticketId: meta.ticketId }, { surface: 'role', reason: meta.reason })
    },

    mcpBridge(): McpSessionBridge | undefined {
      return createMcpSessionBridge(c)
    },

    requestMcpAccess(ticketId, role, args) {
      const p = ticketPlacement(c, ticketId)
      if (!p) return { ok: false, error: `no such ticket ${ticketId}` }
      return requestSessionMcpAccess(c, args, {
        triggerId: (id, now) => `ticket:${ticketId}:mcp_req:${id}:${now}`,
        actor: p.initiator,
        summary: (name) => `工单 ${ticketId}（@${role}）申请外部接入权限：${name}`,
        grantToRole: role,
        payload: { ticketId },
        sourceTicketId: ticketId,
      })
    },

    watchExternal(ticketId, role, args) {
      return watchSessionExternal(c, ticketSessionBridgeOwner(ticketId, role), args)
    },

    unwatchExternal(ticketId, args) {
      return unwatchSessionExternal(c, ticketSessionBridgeOwner(ticketId), args)
    },

    listWatches(ticketId) {
      return listSessionWatches(c, ticketSessionBridgeOwner(ticketId))
    },

    scheduleWakeup(ticketId, args) {
      return scheduleSessionWakeup(c, ticketSessionBridgeOwner(ticketId), args)
    },

    cancelWakeup(ticketId, args) {
      return cancelSessionWakeup(c, ticketSessionBridgeOwner(ticketId), args)
    },

    notifySession(ticketId, role, args) {
      const res = deliverSessionNotice(
        c,
        {
          target: args.target,
          sourceKind: 'session',
          sourceRef: ticketId,
          sender: `role:${role}:${ticketId}`,
          senderTarget: { kind: 'ticket', ticketId },
          topic: args.topic,
          title: args.title,
          body: args.body,
          dedupeKey: args.dedupeKey,
          depth: 1,
        },
        onStateChanged ? () => queueMicrotask(onStateChanged) : undefined,
      )
      return res.ok
        ? { ok: true, noticeId: res.notice.id, deduped: res.deduped === true }
        : { ok: false, error: res.error }
    },

    activity(
      ticketId: string,
      role: string,
      item: { kind: 'text' | 'tool' | 'thinking'; text: string; meta?: ActivityMeta },
    ): void {
      tx(c.db, () => {
        if (!liveTicket(c, ticketId)) return
        const text = item.text.trim().slice(0, 2000)
        if (!text && item.kind !== 'thinking') return
        const dataClass = ticketPlacement(c, ticketId)?.dataClass
        const rawMeta: ActivityMeta = { ...(item.meta ?? {}), actor: 'role', role }
        if (isSecretDataClass(dataClass)) {
          delete rawMeta.thinkingText
          delete rawMeta.output
          delete rawMeta.inputSummary
        }
        if (item.kind === 'text') {
          const row = appendTicketActivityIfChanged(c.db, {
            ticketId,
            assignmentId: `role:${role}`,
            kind: 'text',
            text,
            meta: rawMeta,
            at: c.now(),
          })
          if (row) c.notifyChange?.({ kind: 'ticket.activity', ticketId, activity: row })
          return
        }
        const rows = recordAssignmentActivity(c.db, {
          ticketId,
          assignmentId: `role:${role}`,
          kind: item.kind,
          text: item.kind === 'thinking' ? '正在思考…' : text,
          meta: rawMeta,
          at: c.now(),
        })
        for (const row of rows) {
          c.notifyChange?.({ kind: 'ticket.activity', ticketId, activity: row })
        }
        if (item.meta?.todos?.length) {
          const reconciled = reconcileAgentTodos(c.db, ticketId, item.meta.todos, c.now())
          if (reconciled.changed) {
            journal(
              c,
              'ticket.todo.reconciled',
              { ticketId, ref: role },
              { count: reconciled.items.length, source: 'agent' },
            )
            c.notifyChange?.({ kind: 'ticket.todos', ticketId })
          }
        }
      })
    },

    sessionStarted(ticketId: string, role: string, card: RoleCard): void {
      tx(c.db, () => {
        deleteState(c.db, stateKey('plan_handed_over', ticketId))
        if (!liveTicket(c, ticketId)) return
        if (card.kind === 'followup') {
          resetAutoWakeupChain(c.db, 'ticket', ticketId)
        }
        setStateJson(c.db, stateKey('role_session_active', ticketId), {
          role,
          cardKind: card.kind,
          at: c.now(),
        })
        notePhase(c, ticketId)
      })
    },

    sessionEnded(ticketId: string, role: string, card: RoleCard): void {
      let changed = false
      tx(c.db, () => {
        const settled = settleRunningActivities(c.db, `role:${role}`, 'ok', c.now())
        for (const row of settled) {
          c.notifyChange?.({ kind: 'ticket.activity', ticketId, activity: row })
        }
        const cur = getStateJson<{ role: string }>(c.db, stateKey('role_session_active', ticketId))
        if (cur && cur.role === role) {
          deleteState(c.db, stateKey('role_session_active', ticketId))
        }
        if (!findActiveAssignmentId(c.db, ticketId)) {
          deleteState(c.db, stateKey('ticket_profile_override', ticketId))
        }
        const handedOverPlanId = getState(c.db, stateKey('plan_handed_over', ticketId))
        if (handedOverPlanId !== undefined) {
          deleteState(c.db, stateKey('plan_handed_over', ticketId))
        }
        if (!liveTicket(c, ticketId)) return
        deleteState(c.db, modelErrorCountKey(ticketId, role))
        // This turn submitted a plan and handed it to its PlanSession: the ticket's work is
        // done, so end it here instead of leaving it open for the Router to answer plan
        // questions the PlanSession now owns.
        if (handedOverPlanId !== undefined) {
          if (
            !findActiveAssignmentId(c.db, ticketId) &&
            !hasPendingQuestionForTicket(c.db, ticketId)
          ) {
            journal(
              c,
              'role.plan_handed_over',
              { ticketId },
              { role, planId: Number(handedOverPlanId) },
            )
            endTicket(c, ticketId, 'plan_handed_over')
            changed = true
            return
          }
        }
        if (
          card.kind === 'worker_report' &&
          (card.status === 'failed' || card.status === 'waiting') &&
          ticketPlacement(c, ticketId)?.role === role &&
          !hasState(c.db, stateKey('ticket_stopped', ticketId)) &&
          !hasState(c.db, stateKey('role_final_report', ticketId)) &&
          !hasState(c.db, stateKey('role_session_failed', ticketId)) &&
          !findActiveAssignmentId(c.db, ticketId) &&
          !hasPendingRoleCardEffect(c.db, ticketId) &&
          !hasQueuedHandbackTrigger(c.db, ticketId) &&
          !hasPendingQuestionForTicket(c.db, ticketId)
        ) {
          const repRow = getReportStatusAndData(c.db, card.reportId)
          const repSummary = repRow
            ? (JSON.parse(repRow.data) as { summary?: string }).summary
            : undefined
          if (card.status === 'waiting') {
            const roleCfg = c.roles.find((r) => r.name === role)
            const usedAnswers =
              getStateJson<number>(c.db, stateKey('lead_answer_count', ticketId)) ?? 0
            const maxAnswers = roleCfg ? roleMaxLeadAnswers(roleCfg) : 2
            escalateWorkerWaitingToPerson(
              c,
              ticketId,
              role,
              card.assignmentId,
              card.reportId,
              repSummary,
              'no_report',
              {
                attempts: usedAnswers,
                maxAttempts: maxAnswers,
              },
            )
            changed = true
          } else {
            const summary = repSummary?.trim() || `Worker assignment ${card.assignmentId} failed.`
            setStateJson(c.db, stateKey('role_session_failed', ticketId), {
              role,
              cardKind: card.kind,
              reason: 'no_report',
              detail: summary,
              at: c.now(),
            })
            journal(
              c,
              'role.failed',
              { ticketId },
              { role, card: card.kind, reason: 'no_report', error: summary },
            )
            appendRoleOutcomeConversation(c, ticketId, role, ticketPlacement(c, ticketId), {
              status: 'failed',
              event: 'failed',
              fullText: summary,
              needsPerson: true,
              phaseHint: 'person/failed',
              notifyMainWhenPlanStep: true,
            })
            enqueueReply(c, ticketId, ticketChannel(c, ticketId), summary, {
              skipConversation: true,
            })
            changed = true
          }
        }
        notePhase(c, ticketId)
      })
      if (changed) onStateChanged?.()
    },

    sessionFailed(
      ticketId: string,
      role: string,
      args: { card: RoleCard; reason: string; detail?: string },
    ): void {
      let changed = false
      tx(c.db, () => {
        deleteState(c.db, stateKey('plan_handed_over', ticketId))
        if (!liveTicket(c, ticketId)) return
        if (hasState(c.db, stateKey('ticket_stopped', ticketId))) return
        const { card, reason, detail } = args
        if (card.kind === 'review_request') {
          const cycle = getReviewCycle(c, ticketId)
          if (!cycle || cycle.status !== 'reviewing') return
          const p = ticketPlacement(c, ticketId)
          if (!p?.role) return
          deleteState(c.db, stateKey('role_session_active', ticketId))
          markRoleSessionResetIfNeeded(c, ticketId, role, reason, detail)
          const reasons = [`reviewer_session_${reason}`]
          journal(
            c,
            'role.failed',
            { ticketId },
            { role, card: card.kind, reason, ...(detail ? { error: detail } : {}) },
          )
          journal(
            c,
            'review.unplaced',
            {
              ticketId,
              ...(cycle.reviewAssignmentId ? { assignmentId: cycle.reviewAssignmentId } : {}),
            },
            { reasons },
          )
          setStateJson(c.db, stateKey('review_cycle', ticketId), {
            ...cycle,
            status: 'unplaced',
            reasons,
          })
          enqueueRoleCard(c, {
            kind: 'worker_report',
            ticketId,
            role: p.role,
            assignmentId: cycle.authorAssignmentId,
            reportId: cycle.authorReportId,
            status: 'ready',
            review: { status: 'unplaced', rounds: cycle.round, reasons },
          })
          notePhase(c, ticketId)
          changed = true
          return
        }
        deleteState(c.db, stateKey('role_session_active', ticketId))
        const activeWork = hasActiveWorkAssignment(c.db, ticketId)
        if (!activeWork) {
          deleteState(c.db, stateKey('ticket_profile_override', ticketId))
        }
        if (activeWork) {
          notePhase(c, ticketId)
          return
        }
        if (hasState(c.db, stateKey('role_final_report', ticketId))) {
          notePhase(c, ticketId)
          return
        }
        if (hasState(c.db, stateKey('role_session_failed', ticketId))) {
          notePhase(c, ticketId)
          return
        }

        setStateJson(c.db, stateKey('role_session_failed', ticketId), {
          role,
          cardKind: card.kind,
          reason,
          ...(detail ? { detail } : {}),
          at: c.now(),
        })
        markRoleSessionResetIfNeeded(c, ticketId, role, reason, detail)
        journal(
          c,
          'role.failed',
          { ticketId },
          { role, card: card.kind, reason, ...(detail ? { error: detail } : {}) },
        )
        const text = `Role ${role} failed (${reason})${detail ? `: ${detail}` : ''}. Reply to try again.`
        appendRoleOutcomeConversation(c, ticketId, role, ticketPlacement(c, ticketId), {
          status: 'failed',
          event: 'failed',
          fullText: text,
          needsPerson: true,
          phaseHint: 'person/failed',
          notifyMainWhenPlanStep: true,
        })
        enqueueReply(c, ticketId, ticketChannel(c, ticketId), text, { skipConversation: true })
        notePhase(c, ticketId)
        changed = true
      })
      if (changed) onStateChanged?.()
    },
  }
}

// Called inside a transaction when a review verdict is given (and when the review worker finishes ending).
export function finishReviewVerdict(c: Ctx, ticketId: string, cycle: ReviewCycle) {
  if (cycle.status !== 'verdict_given' || !cycle.reviewAssignmentId) return
  const revAssign = getAssignmentStatusAndRole(c.db, cycle.reviewAssignmentId)
  if (revAssign && revAssign.status !== 'ended') return

  const p = ticketPlacement(c, ticketId)
  if (!p?.role) return
  const maxRounds = c.settings.review?.maxRounds ?? 2
  const verdict = cycle.verdict ?? 'approve'
  const pr = openPr(c, ticketId) || cycle.pr || ''
  const ref = pr || `superagent://${ticketId}`

  if (verdict === 'changes' && cycle.round < maxRounds) {
    insertTicketInput(c.db, ticketId, null, {
      source: 'superagent',
      author: `agent reviewer (round ${cycle.round})`,
      url: ref,
      title: 'Review findings',
      text: cycle.verdictSummary ?? '',
    })
    const author = getAssignmentForReviewFollowUp(c.db, cycle.authorAssignmentId)
    const pending = workInputsPending(c, ticketId)
    const items = pending.map((i) => i.item)
    const reworkId = createAssignment(
      c,
      ticketId,
      author?.sessionRef
        ? `Your review for ticket ${ticketId} requested changes. See the findings in the context file and fix them.`
        : (author?.prompt ?? `Continue ticket ${ticketId}`),
      items,
      {
        ...(author?.sessionRef ? { resumeRef: author.sessionRef } : {}),
        cause: 'followup',
        role: 'work',
      },
    )
    bindInputsToAssignment(
      c.db,
      pending.map((i) => i.id),
      reworkId,
    )
    setStateJson(c.db, stateKey('review_cycle', ticketId), {
      ...cycle,
      status: 'reworking',
      reworkAssignmentId: reworkId,
    })
    return
  }

  if (verdict === 'approve' && p.inPlace && !pr) {
    const author = getAssignmentForReviewFollowUp(c.db, cycle.authorAssignmentId)
    if (startWrapUp(c, ticketId, cycle.reviewAssignmentId, author?.sessionRef ?? undefined)) {
      setStateJson(c.db, stateKey('review_cycle', ticketId), { ...cycle, status: 'wrapping_up' })
      return
    }
  }

  const finalStatus = verdict === 'approve' ? 'approved' : 'changes_exhausted'
  setStateJson(c.db, stateKey('review_cycle', ticketId), { ...cycle, status: finalStatus })
  enqueueRoleCard(c, {
    kind: 'worker_report',
    ticketId,
    role: p.role,
    assignmentId: cycle.authorAssignmentId,
    reportId: cycle.authorReportId,
    status: 'ready',
    review: { status: finalStatus, reviewReportId: cycle.reviewReportId, rounds: cycle.round },
  })
}

function escalateWorkerWaitingToPerson(
  c: Ctx,
  ticketId: string,
  role: string,
  assignmentId: string,
  reportId: number,
  rawSummary: string | undefined,
  reason: 'lead_first_disabled' | 'max_lead_answers' | 'no_report',
  meta: { attempts: number; maxAttempts: number },
) {
  deleteState(c.db, stateKey('lead_waiting_target', ticketId))
  deleteState(c.db, stateKey('role_session_failed', ticketId))
  setStateJson(c.db, stateKey('role_final_report', ticketId), reportId)
  const text = rawSummary?.trim() || `Worker assignment ${assignmentId} is waiting for input.`
  journal(
    c,
    'role.waiting_escalated',
    { ticketId, assignmentId },
    { role, reportId, reason, attempts: meta.attempts, maxAttempts: meta.maxAttempts },
  )
  const p = ticketPlacement(c, ticketId)
  const relayActive = Boolean(c.mainSession.relay)
  if (isPlanScopedPlacement(p) || !relayActive) {
    appendRoleOutcomeConversation(c, ticketId, role, p, {
      status: 'waiting',
      event: 'waiting',
      fullText: text,
      needsPerson: true,
      phaseHint: 'person/answer',
      notifyMainWhenPlanStep: !relayActive,
    })
  }
  speak(c, ticketId, ticketChannel(c, ticketId), reportId, text, {
    speaker: 'role',
    author: role,
    role,
    status: 'waiting',
    event: 'waiting',
    needsPerson: true,
    phaseHint: 'person/answer',
    rawText: text,
    emitMainCard: relayActive,
  })
  notePhase(c, ticketId)
}

export function handleRoleWorkerReport(
  c: Ctx,
  ticketId: string,
  assignmentId: string,
  assignmentRole: string,
  reportId: number,
  report: { status: string; pr?: string; summary?: string; later?: unknown },
) {
  if (report.status === 'progress') return
  const p = ticketPlacement(c, ticketId)
  if (!p?.role) return
  const revName = reviewRoleName(c)

  if (assignmentRole === 'review') {
    const cycle = getReviewCycle(c, ticketId)
    if (!cycle || cycle.reviewAssignmentId !== assignmentId) return
    setStateJson(c.db, stateKey('review_cycle', ticketId), {
      ...cycle,
      reviewWorkerReportId: reportId,
    })
    enqueueRoleCard(c, {
      kind: 'worker_report',
      ticketId,
      role: revName,
      assignmentId,
      reportId,
      status: report.status,
    })
    return
  }

  const cycle = getReviewCycle(c, ticketId)
  if (report.status === 'ready' && cycle?.status === 'wrapping_up') {
    setStateJson(c.db, stateKey('review_cycle', ticketId), { ...cycle, status: 'approved' })
    enqueueRoleCard(c, {
      kind: 'worker_report',
      ticketId,
      role: p.role,
      assignmentId,
      reportId,
      status: 'ready',
      review: { status: 'approved', reviewReportId: cycle.reviewReportId, rounds: cycle.round },
    })
    return
  }

  const workRole = c.roles.find((r) => r.name === p.role)
  const openFollows =
    !isPlanScopedPlacement(p) && ticketFollows(c, ticketId).filter((f) => !f.closed).length > 0
  if (
    report.status === 'ready' &&
    workRole?.collaboration === 'review' &&
    p.role !== revName &&
    (openFollows || p.inPlace)
  ) {
    const round =
      cycle?.status === 'reworking' && cycle.reworkAssignmentId === assignmentId
        ? cycle.round + 1
        : 1
    const maxRounds = c.settings.review?.maxRounds ?? 2
    const pr = openPr(c, ticketId) || report.pr || ''
    const revRole = c.roles.find((r) => r.name === revName)
    const reasons: string[] = []
    if (!revRole || !providerAllowed(revRole.model.provider, p.dataClass, c.settings.placement)) {
      reasons.push('reviewer_model_provider_not_allowed')
    } else if (c.executor.profiles?.length) {
      const cap = c.settings.review?.capability ?? 'reviewer.readonly'
      const revProfiles = c.executor.profiles.filter((prof) => revRole.workers.includes(prof.id))
      const placed = place(
        { capability: cap, dataClass: p.dataClass },
        revProfiles,
        c.settings.placement,
      )
      if (!placed.ok) {
        const all = [...new Set(placed.rejected.map((r) => r.reason))]
        reasons.push(...(all.length > 1 ? all.filter((r) => r !== 'class_not_satisfied') : all))
      }
    }
    if (reasons.length > 0) {
      journal(c, 'review.unplaced', { ticketId, assignmentId }, { reasons })
      setStateJson(c.db, stateKey('review_cycle', ticketId), {
        authorAssignmentId: assignmentId,
        authorReportId: reportId,
        round,
        status: 'unplaced',
        reasons,
        ...(pr ? { pr } : {}),
      })
      enqueueRoleCard(c, {
        kind: 'worker_report',
        ticketId,
        role: p.role,
        assignmentId,
        reportId,
        status: 'ready',
        review: { status: 'unplaced', rounds: round, reasons },
      })
      return
    }
    setStateJson(c.db, stateKey('review_cycle', ticketId), {
      authorAssignmentId: assignmentId,
      authorReportId: reportId,
      round,
      status: 'reviewing',
      ...(pr ? { pr } : {}),
    })
    journal(c, 'review.requested', { ticketId }, { round, ...(pr ? { pr } : {}) })
    enqueueRoleCard(c, {
      kind: 'review_request',
      ticketId,
      role: revName,
      round,
      maxRounds,
      ...(pr ? { pr } : {}),
      authorReportId: reportId,
    })
    return
  }

  if (report.status === 'waiting' && !report.later && workRole) {
    const leadEnabled = roleLeadFirstEnabled(workRole)
    const maxAnswers = roleMaxLeadAnswers(workRole)
    const usedAnswers = getStateJson<number>(c.db, stateKey('lead_answer_count', ticketId)) ?? 0
    if (leadEnabled && usedAnswers < maxAnswers) {
      setStateJson(c.db, stateKey('lead_waiting_target', ticketId), {
        assignmentId,
        reportId,
        attempt: usedAnswers + 1,
        maxAttempts: maxAnswers,
      })
      enqueueRoleCard(c, {
        kind: 'worker_report',
        ticketId,
        role: p.role,
        assignmentId,
        reportId,
        status: 'waiting',
        workerWaiting: { attempt: usedAnswers + 1, maxAttempts: maxAnswers },
      })
      return
    }
    escalateWorkerWaitingToPerson(
      c,
      ticketId,
      p.role,
      assignmentId,
      reportId,
      report.summary,
      !leadEnabled ? 'lead_first_disabled' : 'max_lead_answers',
      { attempts: usedAnswers, maxAttempts: maxAnswers },
    )
    return
  }

  enqueueRoleCard(c, {
    kind: 'worker_report',
    ticketId,
    role: p.role,
    assignmentId,
    reportId,
    status: report.status,
  })
}

export function handleReviewWorkerUnplaced(
  c: Ctx,
  ticketId: string,
  assignmentId: string,
  reasons: string[],
) {
  const p = ticketPlacement(c, ticketId)
  const cycle = getReviewCycle(c, ticketId)
  if (!p?.role || !cycle) return
  journal(c, 'review.unplaced', { ticketId, assignmentId }, { reasons })
  setStateJson(c.db, stateKey('review_cycle', ticketId), { ...cycle, status: 'unplaced', reasons })
  enqueueRoleCard(c, {
    kind: 'worker_report',
    ticketId,
    role: p.role,
    assignmentId: cycle.authorAssignmentId,
    reportId: cycle.authorReportId,
    status: 'ready',
    review: { status: 'unplaced', rounds: cycle.round, reasons },
  })
}

// Default in-process role session when roles.yaml is configured without a live LLM RoleSessions runtime.
export class AutoRoleSessions implements RoleSessions {
  private engine?: RoleEngine
  private roles: RoleConfig[]

  constructor(roles: RoleConfig[]) {
    this.roles = roles
  }

  bind(engine: RoleEngine) {
    this.engine = engine
  }

  updateRoles(roles: RoleConfig[]) {
    this.roles = [...roles]
  }

  async send(card: RoleCard): Promise<void> {
    const engine = this.engine
    if (!engine) throw new Error('role sessions not bound to role engine')
    if (card.kind === 'dispatch' || card.kind === 'recovery') {
      const ctx = engine.ticketContext(card.ticketId)
      if ('error' in ctx) return
      const res = engine.spawn(card.ticketId, card.role, { prompt: ctx.prompt })
      if (!res.ok) {
        const roleCfg = this.roles.find((r) => r.name === card.role)
        if (roleCfg && roleCfg.workers.length === 0) {
          await engine.report(card.ticketId, card.role, { status: 'blocked', summary: res.error })
        }
      }
      return
    }
    if (card.kind === 'followup') {
      const ctx = engine.ticketContext(card.ticketId)
      if ('error' in ctx) return
      const last = [...ctx.assignments].reverse().find((a) => a.kind === 'work' && a.accepted)
      if (last) {
        const res = engine.steer(card.ticketId, card.role, {
          assignmentId: last.id,
          text: 'New follow-up arrived.',
        })
        if (res.ok) return
      }
      const res = engine.spawn(card.ticketId, card.role, { prompt: ctx.prompt })
      if (!res.ok) {
        const roleCfg = this.roles.find((r) => r.name === card.role)
        if (roleCfg && roleCfg.workers.length === 0) {
          await engine.report(card.ticketId, card.role, { status: 'blocked', summary: res.error })
        }
      }
      return
    }
    if (card.kind === 'review_request') {
      engine.readReport(card.authorReportId)
      const rolePrompt = this.roles.find((r) => r.name === card.role)?.prompt ?? ''
      const prompt = [
        rolePrompt.trim(),
        `Review ${card.pr ? `the pull request ${card.pr}` : 'the changes in the current directory'} for ticket ${card.ticketId} (review round ${card.round} of ${card.maxRounds}).`,
      ]
        .filter(Boolean)
        .join('\n')
      engine.spawn(card.ticketId, card.role, { prompt })
      return
    }
    if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      if ('error' in rep) return
      if (rep.kind === 'review') {
        await engine.report(card.ticketId, card.role, {
          status: rep.status === 'ready' ? 'ready' : (rep.status as 'blocked' | 'failed'),
          ...(rep.status === 'ready' ? { verdict: rep.verdict ?? 'approve' } : {}),
          summary: rep.summary,
        })
        return
      }
      let summary = rep.summary
      if (card.review?.status === 'changes_exhausted') {
        const revRep = card.review.reviewReportId
          ? engine.readReport(card.review.reviewReportId)
          : undefined
        const findings = revRep && !('error' in revRep) ? (revRep.summary ?? '') : ''
        const rounds = card.review.rounds
        summary = [
          ...(rep.pr ? [`Ready for review: ${rep.pr}`] : []),
          `The agent reviewer still requests changes after ${rounds} review rounds; please decide. Last findings:`,
          findings,
        ]
          .join('\n\n')
          .trim()
      } else if (card.review?.status === 'unplaced') {
        summary = formatReviewUnplacedNotice(card.ticketId, card.review.reasons ?? [])
      } else if (card.review?.status === 'approved' && rep.pr) {
        const rounds = card.review.rounds === 1 ? '1 round' : `${card.review.rounds} rounds`
        summary = [
          `Ready for review: ${rep.pr}`,
          `Reviewed by an agent (${rounds}).`,
          rep.summary ?? '',
        ]
          .join('\n\n')
          .trim()
      }
      await engine.report(card.ticketId, card.role, {
        status: rep.status as 'ready' | 'waiting' | 'blocked' | 'failed' | 'dropped',
        summary,
        ...(rep.verdict ? { verdict: rep.verdict } : {}),
        ...(rep.needsDecision === true ? { needsDecision: true } : {}),
        deliverable: rep.deliverable,
        pr: rep.pr,
      })
    }
  }
}
