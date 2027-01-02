// Read-only views over Engine state.
import { createHash } from 'node:crypto'
import type { ProjectConfig } from '../../config/defaults.ts'
import type {
  ActivityView,
  Assignee,
  ClaudePermissionMode,
  CodexSandboxPolicy,
  Report,
  ThinkingLevel,
} from '../../protocol/assignment.ts'
import { parseExternalIssueRef, type ExternalIssueRef } from '../../protocol/external-issues.ts'
import { cleanGitDiffTargets, type GitDiffTarget } from '../../protocol/git-diff.ts'
import type { FollowedThread } from '../engine/context.ts'
import {
  getBlockedTickets,
  getTicketDependencies,
  getUnmetDependencies,
  hasPendingQuestionForTicket,
  hasUnmetDependencies,
  isTicketBacklog,
  loadBulkPhasePreload,
  pendingQuestionForTicket,
  phaseOf,
  phasesOf,
  PHASE_STATE_PREFIXES,
  type BulkPhasePreload,
  type Phase,
} from '../store/ticket-phase.ts'
import type { Candidate } from '../session/main-session.ts'
import { findProjectByRef } from '../shared/projects.ts'
import {
  canPushDeliverableQueryPreFilter,
  getAssignmentStatusAndRole,
  getDeliverableReportRowById,
  getLatestAssignmentSummary,
  getReportsStatusAndDataByIds,
  hasActiveAssignment,
  listDeliverableReportRows,
  listDeliverableReportRowsForPlans,
  listDeliverableReportRowsForPrs,
  listDeliverableReportRowsForTickets,
  listLatestAssignmentSummariesByTicket,
  listStepProcessReportRowsForTickets,
  listTicketActivitySummaries,
  type DeliverableCountReportRow,
  type DeliverableReportRow,
} from '../repos/assignments.ts'
import {
  getLatestResolvedProposalForSourceTicket,
  getPendingProposalForSourceTicket,
  listLatestResolvedProposalsBySourceTicket,
  listTicketBoardProposalsBySourceTicket,
} from '../repos/control-proposals.ts'
import {
  getNextPendingRetryEffect,
  hasPendingRoleCardEffect,
  listPendingTicketBoardEffects,
} from '../repos/effects.ts'
import {
  getLatestPlacementWaitingData,
  getLatestStartedAssignee,
  getMaxJournalAtForTicket,
  listLatestPlacementWaitingDataByAssignments,
  listLatestStartedAssigneesByTicket,
  maxJournalAtByTicket,
} from '../repos/journal.ts'
import { getState, getStatesByKeys, hasState, listStateByPrefixes } from '../repos/kv.ts'
import {
  getPlanArtifactBodiesByIds,
  getPlanArtifactById,
  listAllPlanArtifacts,
  listPlanArtifactDedupRefs,
  listPlanArtifactsWithPr,
  type PlanArtifactCountRow,
  type PlanArtifactRecord,
  type PlanArtifactWithPlanRecord,
} from '../repos/plans.ts'
import {
  getFirstTicketInputSummary,
  getTicketCounts,
  getTicketInspectRow,
  listFirstTicketInputSummaries,
  listLiveTicketPhaseRows,
  listNonArchivedExternalIssueTicketRows,
  listTicketBoardRowsByLifecycle,
  listTicketDependencyGraph,
  listTicketInspectRowsByIds,
  listTicketInspectRowsByLifecycle,
  type ExternalIssueTicketRow,
  type TicketBoardSummaryPreload,
  type TicketDependencyGraph,
  type TicketInspectRow,
  type TicketLifecycleScope,
} from '../repos/tickets.ts'
import { hasQueuedHandbackTrigger, listAllDecisionRows } from '../repos/triggers.ts'
import { countTicketTodos, countTodosByTicketIds } from '../repos/todos.ts'
import { activeSnoozeMap, activeSnoozeUntil } from '../services/snooze.ts'
import type { InspectCtx } from './index.ts'
import { usageSummaryByTicket } from './usage.ts'

export { phaseOf, phasesOf, type Phase }

export interface TicketFilter {
  initiator?: string
  includeArchived?: boolean
  ticketIds?: readonly string[]
  phase?: string
  project?: string
  search?: string
  limit?: number
}

export type TicketsInspectOptions = TicketFilter

export interface TicketView {
  id: string
  shortName: string
  title?: string
  scope?: string
  projectId?: string
  project?: string
  source?: string
  role?: string
  permissionMode?: ClaudePermissionMode
  sandboxPolicy?: CodexSandboxPolicy
  effort?: ThinkingLevel
  externalIssue?: ExternalIssueRef
  // The worker Profile that actually started this Ticket's latest run, and what it was doing
  // (§8.4). A Role may have several workers; this is the one Placement picked and the Runner ran.
  worker?: { profile: string; agent: string; kind: 'work' | 'review' }
  phase: Phase
  statusReason?: string
  statusDetail?: string
  canRetry?: boolean
  retryAt?: number
  retryAttempt?: number
  dependsOn?: string[]
  blocks?: string[]
  usageSummary?: { totalTokens: number; costUsd?: number }
  latestActivity?: ActivityView
  activityCount?: number
  openTodoCount?: number
  totalTodoCount?: number
  planId?: number
  planStepId?: number
  parentTicketId?: string
  branchedFromCheckpointId?: string
  createdAt?: number
  updatedAt?: number
  snoozedUntil?: number
  follows: { url: string; closed: boolean }[]
  ended: { reason: string } | null
  archived: { by: string; at: number; reason?: string } | null
}

export interface TicketPollState {
  id: string
  phase: Phase
  statusReason?: string
  retryAt?: number
  ended: { reason: string } | null
  archived: { by: string; at: number; reason?: string } | null
}

export interface ExternalIssueLinkedTicketSummary {
  ticketId: string
  shortName: string
  phase: Phase
  title?: string
  externalIssue: ExternalIssueRef
}

export interface TicketPhaseCounts {
  total: number
  open: number
  working: number
  needsPerson: number
  idle: number
  ended: number
  archived: number
}

export type DeliverableViewKind =
  | 'summary'
  | 'plan_doc'
  | 'pr'
  | 'diff'
  | 'document'
  | 'report'
  | 'handoff'
  | 'file'
  | 'link'

export type DeliverableSourceSession =
  | { kind: 'ticket'; ticketId: string }
  | { kind: 'plan'; planId: number; planSlug?: string }

export interface DeliverableFilter {
  ticketId?: string
  project?: string
  role?: string
  kind?: DeliverableViewKind | DeliverableViewKind[]
  planId?: number
  curated?: boolean
  query?: string
  initiator?: string
  limit?: number
  includeBody?: boolean
  reportId?: number
}

export interface DeliverableView {
  reportId: number
  ticketId: string
  ticketTitle?: string
  assignmentId: string
  role?: string
  projectId?: string
  project?: string
  planId?: number
  planSlug?: string
  planTitle?: string
  sourceSession?: DeliverableSourceSession
  status: string
  kind?: DeliverableViewKind
  curated?: boolean
  artifactKey?: string
  filePath?: string
  title?: string
  body?: string
  hasBody?: boolean
  links: string[]
  files?: string[]
  diffTargets?: GitDiffTarget[]
  pr?: string
  at: number
}

export interface DecisionView {
  triggerId: string
  threadId: string
  strength: string
  basis: string
  decision: string
  note?: string
  ticketId?: string
  policyVersion: string
  // What the main session saw, kept so the decision can be replayed against a new policy.
  candidate: Candidate
  at: number
}

interface TicketViewPreload {
  phases: Map<string, Phase>
  phasePreload: BulkPhasePreload
  firstInputs: Map<string, { title: string | null; text: string | null }>
  maxJournalAt: Map<string, number>
  deps: TicketDependencyGraph
  retryEffects: Map<string, { nextAt: number; afterId: string | null; retryAttempt?: number }>
  latestStartedAssignees: Map<string, { assigneeJson: string; kind: string }>
  placementWaitingByAssignment: Map<
    string,
    { rejected?: { profileId?: string; reason: string }[]; reasons?: string[] }
  >
  resolvedProposals: Map<string, { id: string; status: string; summary: string; at: number }>
  todoCounts?: Map<string, { open: number; total: number }>
  projectIndex?: ProjectLookupIndex
  titles?: Map<string, string>
  parsedPlacements?: Map<string, ParsedTicketPlacement | undefined>
}

interface ParsedTicketPlacement {
  source?: string
  scope?: string
  projectId?: string
  project?: string
  role?: string
  roleUnplaced?: string
  permissionMode?: ClaudePermissionMode
  sandboxPolicy?: CodexSandboxPolicy
  effort?: ThinkingLevel
  externalIssue?: unknown
  parentTicketId?: string
  branchedFromCheckpointId?: string
}

interface ResolvedTicketProjectScope {
  projectId?: string
  project?: string
  scope?: string
}

const LIVE_PHASES = new Set<Phase>([
  'person/review',
  'person/blocked',
  'person/failed',
  'person/answer',
  'working/queued',
  'idle',
  'working',
])

function resolveTicketProjectScope(
  projects: ProjectConfig[] | undefined,
  placement: Pick<ParsedTicketPlacement, 'projectId' | 'project' | 'scope'> | undefined,
  firstFollowUrl?: string,
  projectIndex?: ProjectLookupIndex,
): ResolvedTicketProjectScope {
  let resolvedProject: ProjectConfig | undefined
  if (projectIndex) {
    const id = typeof placement?.projectId === 'string' ? placement.projectId.trim() : ''
    const name = typeof placement?.project === 'string' ? placement.project.trim() : ''
    resolvedProject =
      (id ? projectIndex.byId.get(id) : undefined) ??
      (name ? projectIndex.byName.get(name) : undefined)
  } else if (projects?.length) {
    resolvedProject = findProjectByRef(projects, {
      id: placement?.projectId,
      name: placement?.project,
    })
  }
  const projectId = resolvedProject?.id ?? placement?.projectId
  const project = resolvedProject?.name ?? placement?.project
  const scope = placement?.scope ?? project ?? repoScopeFromUrl(firstFollowUrl)
  return { projectId, project, scope }
}

function matchesTicketProject(
  projects: ProjectConfig[] | undefined,
  r: TicketInspectRow,
  targetLower: string,
  projectIndex?: ProjectLookupIndex,
): boolean {
  let placement: ParsedTicketPlacement | undefined
  if (r.placement) {
    try {
      placement = JSON.parse(r.placement) as ParsedTicketPlacement
    } catch {
      placement = undefined
    }
  }
  let firstFollowUrl: string | undefined
  if (!placement?.scope && r.follows && r.follows !== '[]') {
    try {
      const follows = JSON.parse(r.follows) as FollowedThread[]
      firstFollowUrl = follows[0]?.url
    } catch {
      firstFollowUrl = undefined
    }
  }
  const { projectId, project, scope } = resolveTicketProjectScope(
    projects,
    placement,
    firstFollowUrl,
    projectIndex,
  )
  return (
    project?.toLowerCase() === targetLower ||
    projectId?.toLowerCase() === targetLower ||
    scope?.toLowerCase() === targetLower
  )
}

function ticketRowToView(
  c: InspectCtx,
  r: TicketInspectRow,
  usageMap?: Map<string, { totalTokens: number; costUsd?: number }>,
  activeSnoozes?: ReadonlyMap<string, number>,
  activityMap?: ReadonlyMap<string, { latest: ActivityView; count: number }>,
  preloaded?: TicketViewPreload,
): TicketView {
  const follows =
    r.follows === '[]'
      ? []
      : (JSON.parse(r.follows) as FollowedThread[]).map(({ url, closed }) => ({
          url,
          closed,
        }))
  const placement = preloaded?.parsedPlacements
    ? preloaded.parsedPlacements.get(r.id)
    : r.placement
      ? (JSON.parse(r.placement) as ParsedTicketPlacement)
      : undefined
  const {
    projectId: effectiveProjectId,
    project: effectiveProjectName,
    scope: inferredScope,
  } = resolveTicketProjectScope(c.projects, placement, follows[0]?.url, preloaded?.projectIndex)
  const titled = preloaded
    ? (preloaded.titles?.get(r.id) ?? preloaded.phasePreload.state.get(`ticket_title:${r.id}`))
    : getState(c.db, `ticket_title:${r.id}`)
  const firstInput = !titled
    ? preloaded
      ? preloaded.firstInputs.get(r.id)
      : getFirstTicketInputSummary(c.db, r.id)
    : undefined
  const title =
    titled ?? fallbackTitle(firstInput?.title ?? firstInput?.text ?? '', r.shortName, r.id)
  const phase = preloaded ? preloaded.phases.get(r.id)! : phaseOf(c, r.id, r.ended, r.archived)
  const stoppedVal =
    phase === 'person/answer'
      ? preloaded
        ? preloaded.phasePreload.state.get(`ticket_stopped:${r.id}`)
        : getState(c.db, `ticket_stopped:${r.id}`)
      : undefined
  const stopped = stoppedVal !== undefined
  const latestAssign = preloaded
    ? preloaded.phasePreload.latestAssignments.get(r.id)
    : getLatestAssignmentSummary(c.db, r.id)
  const latestJournalAt = preloaded
    ? preloaded.maxJournalAt.get(r.id)
    : getMaxJournalAtForTicket(c.db, r.id)
  const roleFailedVal =
    !r.ended && !r.archived
      ? preloaded
        ? preloaded.phasePreload.state.get(`role_session_failed:${r.id}`)
        : getState(c.db, `role_session_failed:${r.id}`)
      : undefined

  let statusDetail: string | undefined
  if (stoppedVal !== undefined) {
    try {
      const parsed = JSON.parse(stoppedVal) as { reason?: string }
      statusDetail = parsed.reason?.trim() || '已手动停止'
    } catch {
      statusDetail = '已手动停止'
    }
  } else if (roleFailedVal !== undefined) {
    try {
      const parsed = JSON.parse(roleFailedVal) as { detail?: string; reason?: string }
      statusDetail = parsed.detail?.trim() || parsed.reason?.trim() || undefined
    } catch {
      statusDetail = undefined
    }
  } else if (placement?.roleUnplaced) {
    statusDetail = placement.roleUnplaced
  } else if (latestAssign?.endedReason === 'unplaced') {
    const waitingJournal = preloaded
      ? preloaded.placementWaitingByAssignment.get(latestAssign.id)
      : getLatestPlacementWaitingData(c.db, latestAssign.id)
    if (waitingJournal) {
      statusDetail = waitingJournal.reasons?.length
        ? `unplaced: ${waitingJournal.reasons.join(', ')}`
        : 'No matching worker profile'
    } else {
      statusDetail = 'No matching worker profile'
    }
  } else if (phase === 'person/failed' || phase === 'person/blocked') {
    if (latestAssign?.failure) {
      try {
        const f = JSON.parse(latestAssign.failure) as { error?: string; kind?: string }
        statusDetail = f.error?.trim() || f.kind?.trim() || undefined
      } catch {
        statusDetail = latestAssign.failure
      }
    }
    statusDetail ??= latestAssign?.endedReason ?? undefined
  }

  const canRetry =
    !r.ended &&
    !r.archived &&
    (phase === 'person/failed' ||
      phase === 'person/blocked' ||
      stopped ||
      latestAssign?.endedReason === 'unplaced' ||
      !!placement?.roleUnplaced)

  const retryRow =
    !r.ended && !r.archived
      ? preloaded
        ? preloaded.retryEffects.get(r.id)
        : getNextPendingRetryEffect(c.db, r.id)
      : undefined
  const retryAttempt = preloaded
    ? (retryRow as { nextAt: number; afterId: string | null; retryAttempt?: number } | undefined)
        ?.retryAttempt
    : retryRow?.afterId
      ? getAssignmentStatusAndRole(c.db, retryRow.afterId)?.attempt
      : undefined
  const dependsOn = preloaded
    ? (preloaded.deps.dependsOn.get(r.id) ?? [])
    : getTicketDependencies(c.db, r.id)
  const blocks = preloaded ? (preloaded.deps.blocks.get(r.id) ?? []) : getBlockedTickets(c.db, r.id)
  const unmetDeps =
    !r.ended && !r.archived && dependsOn.length > 0
      ? preloaded
        ? (preloaded.deps.unmet.get(r.id) ?? [])
        : getUnmetDependencies(c.db, r.id)
      : []
  const backlog =
    !r.ended &&
    !r.archived &&
    (preloaded
      ? preloaded.phasePreload.state.has(`ticket_backlog:${r.id}`)
      : isTicketBacklog(c.db, r.id))
  let statusReason: string | undefined = stopped ? 'stopped' : undefined
  if (!statusReason && !r.ended && !r.archived) {
    if (phase === 'working') {
      const hasRoleActive = preloaded
        ? preloaded.phasePreload.state.has(`role_session_active:${r.id}`)
        : hasState(c.db, `role_session_active:${r.id}`)
      const hasRunningOrPendingAssign = preloaded
        ? preloaded.phasePreload.activeAssignments.running.has(r.id) ||
          preloaded.phasePreload.activeAssignments.pending.has(r.id)
        : hasActiveAssignment(c.db, r.id)
      const hasPendingRoleCard = preloaded
        ? preloaded.phasePreload.pendingRoleCardTickets.has(r.id)
        : hasPendingRoleCardEffect(c.db, r.id)
      const hasQueuedHandback = preloaded
        ? preloaded.phasePreload.queuedHandbackTickets.has(r.id)
        : hasQueuedHandbackTrigger(c.db, r.id)
      if (
        !hasRoleActive &&
        !hasRunningOrPendingAssign &&
        !hasPendingRoleCard &&
        hasQueuedHandback
      ) {
        statusReason = 'handback_routing'
        statusDetail ??= '已移交主会话，正在生成变更确认提案'
      }
    } else if (phase === 'person/answer') {
      const pendingQ = preloaded
        ? preloaded.phasePreload.pendingQuestions.get(r.id)
        : pendingQuestionForTicket(c.db, r.id)
      if (pendingQ) {
        statusReason = 'pending_question'
        statusDetail ??= `等待回答问题：${pendingQ.title || pendingQ.firstPrompt}`
      }
    } else if (phase === 'person/review') {
      const pendingProp = preloaded
        ? preloaded.phasePreload.pendingProposals.get(r.id)
        : getPendingProposalForSourceTicket(c.db, r.id, c.now())
      if (pendingProp) {
        statusReason = 'pending_approval'
        statusDetail ??= `等待确认变更提案：${pendingProp.summary}`
      } else {
        const resolvedProp = preloaded
          ? preloaded.resolvedProposals.get(r.id)
          : getLatestResolvedProposalForSourceTicket(c.db, r.id)
        if (resolvedProp) {
          statusDetail ??=
            resolvedProp.status === 'rejected'
              ? '关联变更提案已取消，可在工单中继续调整或关闭工单'
              : resolvedProp.status === 'expired'
                ? '关联变更提案已过期，可在工单中重新提交或关闭工单'
                : '关联变更提案已失效（底层配置已变化），可在工单中重新提交'
        }
      }
    } else if (phase === 'idle') {
      if (backlog) {
        statusReason = 'backlog'
        statusDetail ??= '已放入积压队列，等待手动启动'
      } else if (unmetDeps.length > 0) {
        statusReason = 'waiting_deps'
        statusDetail ??= `等待前置工单：${unmetDeps.join(', ')}`
      }
    }
  }
  const started = preloaded
    ? preloaded.latestStartedAssignees.get(r.id)
    : getLatestStartedAssignee(c.db, r.id)
  let worker: TicketView['worker']
  if (started) {
    const assignee = JSON.parse(started.assigneeJson) as Assignee
    worker = {
      profile: assignee.profile ?? assignee.agent,
      agent: assignee.agent,
      kind: started.kind === 'review' ? 'review' : 'work',
    }
  }
  const usageSummary = usageMap ? usageMap.get(r.id) : usageSummaryByTicket(c, r.id).get(r.id)
  const archivedParsed = r.archived
    ? (JSON.parse(r.archived) as { by: string; at: number; reason?: string })
    : null
  const updatedAt = Math.max(
    r.createdAt,
    latestAssign?.createdAt ?? 0,
    latestJournalAt ?? 0,
    archivedParsed?.at ?? 0,
  )
  const snoozedUntil = activeSnoozes
    ? activeSnoozes.get(`ticket:${r.id}`)
    : activeSnoozeUntil(c.db, c.now(), 'ticket', r.id)
  const actSummary = activityMap?.get(r.id)
  const externalIssue = parseExternalIssueRef(placement?.externalIssue)
  const todoCounts = preloaded?.todoCounts
    ? preloaded.todoCounts.get(r.id)
    : countTicketTodos(c.db, r.id)
  // Build with exact canonical key ordering matching the previous object-spread literal.
  const ordered = {
    id: r.id,
    shortName: r.shortName,
    title,
  } as TicketView
  if (inferredScope) ordered.scope = inferredScope
  if (effectiveProjectId) ordered.projectId = effectiveProjectId
  if (effectiveProjectName) ordered.project = effectiveProjectName
  if (placement?.source) ordered.source = placement.source
  if (placement?.role) ordered.role = placement.role
  if (placement?.permissionMode) ordered.permissionMode = placement.permissionMode
  if (placement?.sandboxPolicy) ordered.sandboxPolicy = placement.sandboxPolicy
  if (placement?.effort) ordered.effort = placement.effort
  if (externalIssue) ordered.externalIssue = externalIssue
  if (worker) ordered.worker = worker
  ordered.phase = phase
  if (statusReason) ordered.statusReason = statusReason
  if (statusDetail) ordered.statusDetail = statusDetail
  if (canRetry) ordered.canRetry = true
  if (retryRow) {
    ordered.retryAt = retryRow.nextAt
    if (retryAttempt !== undefined) ordered.retryAttempt = retryAttempt
  }
  if (dependsOn.length) ordered.dependsOn = dependsOn
  if (blocks.length) ordered.blocks = blocks
  if (usageSummary) ordered.usageSummary = usageSummary
  if (actSummary) {
    ordered.latestActivity = actSummary.latest
    ordered.activityCount = actSummary.count
  }
  if (todoCounts && todoCounts.total > 0) {
    ordered.openTodoCount = todoCounts.open
    ordered.totalTodoCount = todoCounts.total
  }
  if (typeof r.planId === 'number') ordered.planId = r.planId
  if (typeof r.planStepId === 'number') ordered.planStepId = r.planStepId
  if (placement?.parentTicketId) ordered.parentTicketId = placement.parentTicketId
  if (placement?.branchedFromCheckpointId) {
    ordered.branchedFromCheckpointId = placement.branchedFromCheckpointId
  }
  ordered.createdAt = r.createdAt
  ordered.updatedAt = updatedAt
  if (typeof snoozedUntil === 'number') ordered.snoozedUntil = snoozedUntil
  ordered.follows = follows
  ordered.ended = r.ended ? JSON.parse(r.ended) : null
  ordered.archived = archivedParsed
  return ordered
}

function placementInitiator(placementRaw: string | null | undefined): string | undefined {
  if (!placementRaw) return undefined
  try {
    const parsed = JSON.parse(placementRaw) as { initiator?: unknown }
    return typeof parsed.initiator === 'string' && parsed.initiator.trim()
      ? parsed.initiator.trim()
      : undefined
  } catch {
    return undefined
  }
}

interface BuildTicketViewsHints {
  state?: Map<string, string>
  titleFetchedIds?: ReadonlySet<string>
  phaseKeysFetchedIds?: ReadonlySet<string>
  firstInputs?: Map<string, { title: string | null; text: string | null }>
  firstInputsFetchedIds?: ReadonlySet<string>
  phasePreload?: BulkPhasePreload
  phases?: Map<string, Phase>
  boardSummary?: TicketBoardSummaryPreload
  retryEffects?: Map<string, { nextAt: number; afterId: string | null; retryAttempt?: number }>
  projectIndex?: ProjectLookupIndex
  preferKeyLookup?: boolean
}

const SMALL_EXPLICIT_STATE_LOOKUP_LIMIT = 32

function loadScopedTicketState(
  db: InspectCtx['db'],
  rows: readonly { id: string; ended: string | null; archived: string | null }[],
  opts: {
    includeTitles: boolean
    includePhaseKeys: boolean
    titleFetchedIds?: ReadonlySet<string>
    phaseKeysFetchedIds?: ReadonlySet<string>
    preferKeyLookup?: boolean
  },
): Map<string, string> {
  if (opts.preferKeyLookup && rows.length <= SMALL_EXPLICIT_STATE_LOOKUP_LIMIT) {
    const keys: string[] = []
    for (const r of rows) {
      if (opts.includeTitles && !opts.titleFetchedIds?.has(r.id)) {
        keys.push(`ticket_title:${r.id}`)
      }
      if (
        opts.includePhaseKeys &&
        !r.ended &&
        !r.archived &&
        !opts.phaseKeysFetchedIds?.has(r.id)
      ) {
        for (const prefix of PHASE_STATE_PREFIXES) {
          keys.push(`${prefix}${r.id}`)
        }
      }
    }
    return keys.length > 0 ? getStatesByKeys(db, keys) : new Map()
  }

  let needTitles = false
  let needPhaseKeys = false
  for (const r of rows) {
    if (!needTitles && opts.includeTitles && !opts.titleFetchedIds?.has(r.id)) {
      needTitles = true
    }
    if (
      !needPhaseKeys &&
      opts.includePhaseKeys &&
      !r.ended &&
      !r.archived &&
      !opts.phaseKeysFetchedIds?.has(r.id)
    ) {
      needPhaseKeys = true
    }
    if (needTitles && needPhaseKeys) break
  }

  if (!needTitles && !needPhaseKeys) return new Map()
  const prefixes: string[] = []
  if (needTitles) prefixes.push('ticket_title:')
  if (needPhaseKeys) prefixes.push(...PHASE_STATE_PREFIXES)
  return listStateByPrefixes(db, prefixes)
}

function buildTicketViewsFromRows(
  c: InspectCtx,
  rows: TicketInspectRow[],
  scopedTicketIds?: readonly string[],
  hints?: BuildTicketViewsHints,
): TicketView[] {
  if (rows.length === 0) return []
  const boardSummary = hints?.boardSummary
  const usageMap = usageSummaryByTicket(c, scopedTicketIds)
  const activeSnoozes = activeSnoozeMap(c.db, c.now())
  const activityMap =
    boardSummary?.activityMap ?? listTicketActivitySummaries(c.db, scopedTicketIds)
  const hasLiveRows = rows.some((r) => !r.ended && !r.archived)

  let state: Map<string, string>
  if (scopedTicketIds !== undefined || boardSummary !== undefined || hints?.state !== undefined) {
    state = hints?.state ? new Map(hints.state) : new Map<string, string>()
    const fetched = loadScopedTicketState(c.db, rows, {
      includeTitles: true,
      includePhaseKeys: true,
      titleFetchedIds: boardSummary?.titleFetchedIds ?? hints?.titleFetchedIds,
      phaseKeysFetchedIds: hints?.phaseKeysFetchedIds,
      preferKeyLookup: hints?.preferKeyLookup,
    })
    for (const [k, v] of fetched) {
      state.set(k, v)
    }
  } else {
    state = listStateByPrefixes(c.db, ['ticket_title:', ...PHASE_STATE_PREFIXES])
  }

  const parsedPlacements = new Map<string, ParsedTicketPlacement | undefined>()
  const phaseInputs = rows.map((r) => {
    const parsed = r.placement ? (JSON.parse(r.placement) as ParsedTicketPlacement) : undefined
    parsedPlacements.set(r.id, parsed)
    return {
      id: r.id,
      ended: r.ended,
      archived: r.archived,
      placement: parsed ?? null,
      longLived: r.longLived,
    }
  })

  const deps = listTicketDependencyGraph(c.db)
  let retryEffects: Map<string, { nextAt: number; afterId: string | null; retryAttempt?: number }>
  let preloadedResolvedProposals:
    | Map<string, { id: string; status: string; summary: string; at: number }>
    | undefined
  let phasePreload: BulkPhasePreload
  let phases: Map<string, Phase>
  if (hints?.phasePreload && hints.phases) {
    phasePreload = hints.phasePreload
    for (const [k, v] of state) {
      phasePreload.state.set(k, v)
    }
    const nonLiveIds = rows.filter((r) => Boolean(r.ended || r.archived)).map((r) => r.id)
    if (nonLiveIds.length > 0) {
      if (boardSummary) {
        for (const id of nonLiveIds) {
          const summary = boardSummary.latestAssignments.get(id)
          if (summary) phasePreload.latestAssignments.set(id, summary)
        }
      } else {
        const nonLiveAssignments = listLatestAssignmentSummariesByTicket(c.db, nonLiveIds)
        for (const [id, summary] of nonLiveAssignments) {
          phasePreload.latestAssignments.set(id, summary)
        }
      }
    }
    phases = hints.phases
    retryEffects = hasLiveRows
      ? (hints.retryEffects ?? listPendingTicketBoardEffects(c.db).retryEffects)
      : new Map()
  } else {
    const latestAssignments =
      boardSummary?.latestAssignments ??
      listLatestAssignmentSummariesByTicket(c.db, scopedTicketIds)
    const boardEffects = hasLiveRows ? listPendingTicketBoardEffects(c.db) : undefined
    const boardProposals = hasLiveRows
      ? listTicketBoardProposalsBySourceTicket(c.db, c.now())
      : undefined
    preloadedResolvedProposals = boardProposals?.resolved
    retryEffects = boardEffects?.retryEffects ?? new Map()
    phasePreload = loadBulkPhasePreload(c, phaseInputs, {
      state,
      latestAssignments,
      unmetDeps: deps.unmet,
      pendingRoleCardTickets: boardEffects?.pendingRoleCardTickets,
      pendingProposals: boardProposals?.pending,
    })
    phases = phasesOf(c, phaseInputs, phasePreload)
  }

  const latestAssignments = phasePreload.latestAssignments
  const titles = boardSummary?.titles
  const missingTitleIds = rows
    .filter((r) => !(titles?.has(r.id) || state.has(`ticket_title:${r.id}`)))
    .map((r) => r.id)
  const firstInputs = new Map<string, { title: string | null; text: string | null }>(
    hints?.firstInputs,
  )
  const unfetchedFirstInputIds = hints?.firstInputsFetchedIds
    ? missingTitleIds.filter((id) => !hints.firstInputsFetchedIds!.has(id))
    : missingTitleIds
  if (unfetchedFirstInputIds.length > 0) {
    for (const [id, summary] of listFirstTicketInputSummaries(c.db, unfetchedFirstInputIds)) {
      firstInputs.set(id, summary)
    }
  }
  const maxJournalAt = boardSummary?.maxJournalAt ?? maxJournalAtByTicket(c.db, scopedTicketIds)
  const latestStartedAssignees =
    boardSummary?.latestStartedAssignees ??
    listLatestStartedAssigneesByTicket(c.db, scopedTicketIds)

  const unplacedAssignmentIds: string[] = []
  let needsResolvedProposals = false
  for (const r of rows) {
    const a = latestAssignments.get(r.id)
    if (a?.endedReason === 'unplaced') {
      unplacedAssignmentIds.push(a.id)
    }
    if (
      !r.ended &&
      !r.archived &&
      phases.get(r.id) === 'person/review' &&
      !phasePreload.pendingProposals.has(r.id)
    ) {
      needsResolvedProposals = true
    }
  }
  const placementWaitingByAssignment =
    unplacedAssignmentIds.length > 0
      ? listLatestPlacementWaitingDataByAssignments(c.db, unplacedAssignmentIds)
      : new Map()
  const resolvedProposals = needsResolvedProposals
    ? (preloadedResolvedProposals ?? listLatestResolvedProposalsBySourceTicket(c.db))
    : new Map()
  const todoCounts =
    boardSummary?.todoCounts ??
    countTodosByTicketIds(
      c.db,
      rows.map((r) => r.id),
    )
  const projectIndex =
    hints?.projectIndex ?? (c.projects?.length ? buildProjectLookupIndex(c.projects) : undefined)

  const preloaded: TicketViewPreload = {
    phases,
    phasePreload,
    firstInputs,
    maxJournalAt,
    deps,
    retryEffects,
    latestStartedAssignees,
    placementWaitingByAssignment,
    resolvedProposals,
    todoCounts,
    projectIndex,
    titles,
    parsedPlacements,
  }
  return rows.map((r) => ticketRowToView(c, r, usageMap, activeSnoozes, activityMap, preloaded))
}

function lifecycleScopeForFilter(
  requestedPhases: ReadonlySet<string> | undefined,
  includeArchived: boolean,
): TicketLifecycleScope | 'none' {
  if (!requestedPhases || requestedPhases.size === 0) {
    return includeArchived ? 'all' : 'non_archived'
  }
  let wantsLive = false
  for (const p of requestedPhases) {
    if (LIVE_PHASES.has(p as Phase)) {
      wantsLive = true
      break
    }
  }
  const wantsEnded = requestedPhases.has('ended')
  const wantsArchived = requestedPhases.has('archived')
  if (!wantsLive && !wantsEnded && !wantsArchived) return 'none'
  if (wantsLive && !wantsEnded && !wantsArchived) return 'live'
  if (!wantsLive && wantsEnded && !wantsArchived) return 'ended'
  if (!wantsLive && !wantsEnded && wantsArchived) return 'archived'
  if (wantsLive && wantsEnded && !wantsArchived) return 'non_archived'
  if (!wantsLive && wantsEnded && wantsArchived) return 'closed'
  return 'all'
}

export function tickets(c: InspectCtx, opts?: TicketFilter): TicketView[] {
  if (opts?.limit !== undefined && opts.limit <= 0) return []
  const scopedInitiator = opts?.initiator !== undefined ? opts.initiator.trim() : undefined
  const requestedPhases = opts?.phase?.trim()
    ? new Set(
        opts.phase
          .split(',')
          .map((p) => p.trim())
          .filter(Boolean),
      )
    : undefined
  const projectTarget = opts?.project?.trim().toLowerCase() || undefined
  const searchQuery = opts?.search?.trim().toLowerCase() || undefined

  let rows: TicketInspectRow[]
  let boardSummary: TicketBoardSummaryPreload | undefined
  const isExplicitTicketIds = opts?.ticketIds !== undefined
  const hasPreHydrationFilters =
    scopedInitiator !== undefined ||
    Boolean(projectTarget) ||
    Boolean(requestedPhases && requestedPhases.size > 0) ||
    Boolean(searchQuery) ||
    opts?.limit !== undefined
  if (isExplicitTicketIds) {
    const uniqueIds = [...new Set(opts.ticketIds!.filter(Boolean))]
    if (uniqueIds.length === 0) return []
    const rawRows = listTicketInspectRowsByIds(c.db, uniqueIds)
    const byId = new Map(rawRows.map((r) => [r.id, r]))
    rows = []
    for (const id of uniqueIds) {
      const r = byId.get(id)
      if (r) rows.push(r)
    }
  } else {
    const lifecycle = lifecycleScopeForFilter(requestedPhases, opts?.includeArchived === true)
    if (lifecycle === 'none') return []
    if (!hasPreHydrationFilters) {
      const loaded = listTicketBoardRowsByLifecycle(c.db, lifecycle)
      rows = loaded.rows
      boardSummary = loaded.boardSummary
    } else {
      rows = listTicketInspectRowsByLifecycle(c.db, lifecycle)
    }
  }

  if (rows.length === 0) return []

  // 1. Filter by initiator before hydration.
  if (scopedInitiator !== undefined) {
    if (!scopedInitiator) return []
    rows = rows.filter((r) => placementInitiator(r.placement) === scopedInitiator)
    if (rows.length === 0) return []
  }

  const hints: BuildTicketViewsHints = {
    ...(boardSummary ? { boardSummary } : {}),
    ...(isExplicitTicketIds ? { preferKeyLookup: true } : {}),
  }

  // 2. Filter by project / scope before hydration using the shared resolver.
  if (projectTarget) {
    const projectIndex = buildProjectLookupIndex(c.projects)
    hints.projectIndex = projectIndex
    const canStopAtLimit =
      (!requestedPhases || requestedPhases.size === 0) && !searchQuery && opts?.limit !== undefined
    if (canStopAtLimit) {
      const limit = opts.limit!
      const matched: TicketInspectRow[] = []
      for (const r of rows) {
        if (matchesTicketProject(c.projects, r, projectTarget, projectIndex)) {
          matched.push(r)
          if (matched.length >= limit) break
        }
      }
      rows = matched
    } else {
      rows = rows.filter((r) => matchesTicketProject(c.projects, r, projectTarget, projectIndex))
    }
    if (rows.length === 0) return []
  }

  // 3. Filter by phase before hydration, computing phasesOf only for live candidates.
  if (requestedPhases && requestedPhases.size > 0) {
    let wantsLive = false
    for (const p of requestedPhases) {
      if (LIVE_PHASES.has(p as Phase)) {
        wantsLive = true
        break
      }
    }
    const wantsEnded = requestedPhases.has('ended')
    const wantsArchived = requestedPhases.has('archived')
    if (!wantsLive && !wantsEnded && !wantsArchived) return []

    const liveRows = wantsLive ? rows.filter((r) => !r.archived && !r.ended) : []
    const resolvedPhases = new Map<string, Phase>()
    if (liveRows.length > 0) {
      const liveState = loadScopedTicketState(c.db, liveRows, {
        includeTitles: false,
        includePhaseKeys: true,
        preferKeyLookup: isExplicitTicketIds,
      })
      const boardEffects = listPendingTicketBoardEffects(c.db)
      const phasePreload = loadBulkPhasePreload(c, liveRows, {
        state: liveState,
        latestAssignments: boardSummary?.latestAssignments,
        pendingRoleCardTickets: boardEffects.pendingRoleCardTickets,
      })
      const livePhases = phasesOf(c, liveRows, phasePreload)
      for (const [id, phase] of livePhases) {
        resolvedPhases.set(id, phase)
      }
      hints.state = liveState
      hints.phaseKeysFetchedIds = new Set(liveRows.map((r) => r.id))
      hints.phasePreload = phasePreload
      hints.phases = resolvedPhases
      hints.retryEffects = boardEffects.retryEffects
    }

    rows = rows.filter((r) => {
      if (r.archived) {
        resolvedPhases.set(r.id, 'archived')
        return wantsArchived
      }
      if (r.ended) {
        resolvedPhases.set(r.id, 'ended')
        return wantsEnded
      }
      if (!wantsLive) return false
      const phase = resolvedPhases.get(r.id)
      return phase !== undefined && requestedPhases.has(phase)
    })
    if (rows.length === 0) return []
  }

  // 4. Filter by search before hydration: match id/shortName first, then titles/fallback inputs.
  if (searchQuery) {
    const targetLimit = opts?.limit
    const batchSize =
      targetLimit !== undefined ? Math.min(500, Math.max(targetLimit * 4, 64)) : rows.length
    const matched: TicketInspectRow[] = []
    const titleFetchedIds = new Set<string>()
    const firstInputsFetchedIds = new Set<string>()
    const firstInputs = new Map<string, { title: string | null; text: string | null }>()

    for (let offset = 0; offset < rows.length; offset += batchSize) {
      const chunk = rows.slice(offset, offset + batchSize)
      const directMatched = new Set<string>()
      const needTitleCheck: TicketInspectRow[] = []
      for (const r of chunk) {
        if (
          r.id.toLowerCase().includes(searchQuery) ||
          r.shortName.toLowerCase().includes(searchQuery)
        ) {
          directMatched.add(r.id)
        } else {
          needTitleCheck.push(r)
        }
      }

      const titleMatched = new Set<string>()
      if (needTitleCheck.length > 0) {
        const titleStates = getStatesByKeys(
          c.db,
          needTitleCheck.map((r) => `ticket_title:${r.id}`),
        )
        hints.state ??= new Map()
        for (const [k, v] of titleStates) {
          hints.state.set(k, v)
        }
        for (const r of needTitleCheck) {
          titleFetchedIds.add(r.id)
        }

        const needFallbackCheck: TicketInspectRow[] = []
        for (const r of needTitleCheck) {
          const titled = titleStates.get(`ticket_title:${r.id}`)
          if (titled !== undefined) {
            if (titled.toLowerCase().includes(searchQuery)) titleMatched.add(r.id)
          } else {
            needFallbackCheck.push(r)
          }
        }
        if (needFallbackCheck.length > 0) {
          const fallbackInputs = listFirstTicketInputSummaries(
            c.db,
            needFallbackCheck.map((r) => r.id),
          )
          for (const [id, summary] of fallbackInputs) {
            firstInputs.set(id, summary)
          }
          for (const r of needFallbackCheck) {
            firstInputsFetchedIds.add(r.id)
            const firstInput = fallbackInputs.get(r.id)
            const title = fallbackTitle(
              firstInput?.title ?? firstInput?.text ?? '',
              r.shortName,
              r.id,
            )
            if (title.toLowerCase().includes(searchQuery)) {
              titleMatched.add(r.id)
            }
          }
        }
      }

      for (const r of chunk) {
        if (directMatched.has(r.id) || titleMatched.has(r.id)) {
          matched.push(r)
          if (targetLimit !== undefined && matched.length >= targetLimit) break
        }
      }
      if (targetLimit !== undefined && matched.length >= targetLimit) break
    }

    if (titleFetchedIds.size > 0) hints.titleFetchedIds = titleFetchedIds
    if (firstInputsFetchedIds.size > 0) {
      hints.firstInputs = firstInputs
      hints.firstInputsFetchedIds = firstInputsFetchedIds
    }
    rows = matched
    if (rows.length === 0) return []
  }

  // 5. Apply limit before hydration.
  if (opts?.limit !== undefined) {
    rows = rows.slice(0, opts.limit)
    if (rows.length === 0) return []
  }

  const isUnfilteredFullHistory =
    opts?.ticketIds === undefined &&
    opts?.includeArchived === true &&
    scopedInitiator === undefined &&
    !projectTarget &&
    (!requestedPhases || requestedPhases.size === 0) &&
    !searchQuery &&
    opts?.limit === undefined

  const scopedTicketIds = isUnfilteredFullHistory ? undefined : rows.map((r) => r.id)
  return buildTicketViewsFromRows(c, rows, scopedTicketIds, hints)
}

export function externalIssueLinkedTickets(
  c: InspectCtx,
  opts?: { initiator?: string },
): ExternalIssueLinkedTicketSummary[] {
  const scopedInitiator = opts?.initiator !== undefined ? opts.initiator.trim() : undefined
  if (scopedInitiator !== undefined && !scopedInitiator) return []

  const rawRows = listNonArchivedExternalIssueTicketRows(c.db, scopedInitiator)
  if (rawRows.length === 0) return []

  const matched: { row: ExternalIssueTicketRow; externalIssue: ExternalIssueRef }[] = []
  for (const row of rawRows) {
    if (!row.placement) continue
    let parsed: unknown
    try {
      parsed = JSON.parse(row.placement)
    } catch {
      continue
    }
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) continue
    const obj = parsed as { initiator?: unknown; externalIssue?: unknown }
    if (scopedInitiator !== undefined) {
      const rowInitiator =
        typeof obj.initiator === 'string' && obj.initiator.trim() ? obj.initiator.trim() : undefined
      if (rowInitiator !== scopedInitiator) continue
    }
    const externalIssue = parseExternalIssueRef(obj.externalIssue)
    if (!externalIssue) continue
    matched.push({ row, externalIssue })
  }

  if (matched.length === 0) return []

  const matchedRows = matched.map((m) => m.row)
  const liveRows = matchedRows.filter((r) => !r.ended && !r.archived)
  const state = loadScopedTicketState(c.db, matchedRows, {
    includeTitles: true,
    includePhaseKeys: liveRows.length > 0,
  })

  const missingTitleIds = matchedRows
    .filter((r) => !state.get(`ticket_title:${r.id}`))
    .map((r) => r.id)
  const firstInputs =
    missingTitleIds.length > 0
      ? listFirstTicketInputSummaries(c.db, missingTitleIds)
      : new Map<string, { title: string | null; text: string | null }>()

  let livePhases: Map<string, Phase> | undefined
  if (liveRows.length > 0) {
    const phasePreload = loadBulkPhasePreload({ db: c.db, now: c.now }, liveRows, {
      state,
      phaseOnly: true,
    })
    livePhases = phasesOf({ db: c.db, now: c.now }, liveRows, phasePreload)
  }

  return matched.map(({ row, externalIssue }) => {
    const titled = state.get(`ticket_title:${row.id}`)
    const firstInput = !titled ? firstInputs.get(row.id) : undefined
    const title =
      titled ?? fallbackTitle(firstInput?.title ?? firstInput?.text ?? '', row.shortName, row.id)
    const phase: Phase = row.archived ? 'archived' : row.ended ? 'ended' : livePhases!.get(row.id)!
    return {
      ticketId: row.id,
      shortName: row.shortName,
      phase,
      ...(title ? { title } : {}),
      externalIssue,
    }
  })
}

export function ticketPhaseCounts(c: InspectCtx, opts?: { initiator?: string }): TicketPhaseCounts {
  const tallyLivePhases = (
    liveRows: readonly {
      id: string
      placement: string | null
      ended: string | null
      archived: string | null
      longLived: boolean
    }[],
  ) => {
    let working = 0
    let needsPerson = 0
    let idle = 0
    if (liveRows.length > 0) {
      const liveState = loadScopedTicketState(c.db, liveRows, {
        includeTitles: false,
        includePhaseKeys: true,
      })
      const phasePreload = loadBulkPhasePreload({ db: c.db, now: c.now }, liveRows, {
        state: liveState,
      })
      const phases = phasesOf({ db: c.db, now: c.now }, liveRows, phasePreload)
      for (const r of liveRows) {
        const phase = phases.get(r.id)!
        if (phase === 'working' || phase === 'working/queued') working++
        else if (phase.startsWith('person/')) needsPerson++
        else if (phase === 'idle') idle++
      }
    }
    return { working, needsPerson, idle }
  }

  if (opts?.initiator !== undefined) {
    const scopedInitiator = opts.initiator.trim()
    if (!scopedInitiator) {
      return { total: 0, open: 0, working: 0, needsPerson: 0, idle: 0, ended: 0, archived: 0 }
    }
    const allRows = listTicketInspectRowsByLifecycle(c.db, 'all')
    const liveRows: TicketInspectRow[] = []
    let total = 0
    let ended = 0
    let archived = 0
    for (const r of allRows) {
      if (placementInitiator(r.placement) !== scopedInitiator) continue
      total++
      if (r.archived) archived++
      else if (r.ended) ended++
      else liveRows.push(r)
    }
    const { working, needsPerson, idle } = tallyLivePhases(liveRows)
    return { total, open: liveRows.length, working, needsPerson, idle, ended, archived }
  }

  const counts = getTicketCounts(c.db)
  const liveRows = listLiveTicketPhaseRows(c.db)
  const { working, needsPerson, idle } = tallyLivePhases(liveRows)
  return {
    total: counts.total,
    open: liveRows.length,
    working,
    needsPerson,
    idle,
    ended: counts.ended,
    archived: counts.archived,
  }
}

export function ticketsByIds(
  c: InspectCtx,
  ids: readonly string[],
  opts?: { initiator?: string },
): TicketView[] {
  const uniqueIds = [...new Set(ids.filter(Boolean))]
  if (uniqueIds.length === 0) return []
  const rawRows = listTicketInspectRowsByIds(c.db, uniqueIds)
  const scopedInitiator = opts?.initiator !== undefined ? opts.initiator.trim() : undefined
  const rows =
    scopedInitiator !== undefined
      ? scopedInitiator
        ? rawRows.filter((r) => placementInitiator(r.placement) === scopedInitiator)
        : []
      : rawRows
  if (rows.length === 0) return []
  const views = buildTicketViewsFromRows(
    c,
    rows,
    rows.map((r) => r.id),
    { preferKeyLookup: true },
  )
  const byId = new Map(views.map((v) => [v.id, v]))
  const ordered: TicketView[] = []
  for (const id of uniqueIds) {
    const view = byId.get(id)
    if (view) ordered.push(view)
  }
  return ordered
}

export function ticket(c: InspectCtx, id: string): TicketView | undefined {
  const row = getTicketInspectRow(c.db, id)
  if (!row) return undefined
  const activityMap = listTicketActivitySummaries(c.db, id)
  return ticketRowToView(c, row, undefined, undefined, activityMap)
}

export function ticketPollState(c: InspectCtx, id: string): TicketPollState | undefined {
  const r = getTicketInspectRow(c.db, id)
  if (!r) return undefined
  const phase = phaseOf(c, r.id, r.ended, r.archived)
  const ended = r.ended ? (JSON.parse(r.ended) as { reason: string }) : null
  const archived = r.archived
    ? (JSON.parse(r.archived) as { by: string; at: number; reason?: string })
    : null
  if (ended || archived) {
    return { id: r.id, phase, ended, archived }
  }

  let statusReason: string | undefined
  if (phase === 'working') {
    if (
      !hasState(c.db, `role_session_active:${r.id}`) &&
      !hasActiveAssignment(c.db, r.id) &&
      !hasPendingRoleCardEffect(c.db, r.id) &&
      hasQueuedHandbackTrigger(c.db, r.id)
    ) {
      statusReason = 'handback_routing'
    }
  } else if (phase === 'person/answer') {
    if (hasState(c.db, `ticket_stopped:${r.id}`)) {
      statusReason = 'stopped'
    } else if (hasPendingQuestionForTicket(c.db, r.id)) {
      statusReason = 'pending_question'
    }
  } else if (phase === 'person/review') {
    if (getPendingProposalForSourceTicket(c.db, r.id, c.now())) {
      statusReason = 'pending_approval'
    }
  } else if (phase === 'idle') {
    if (isTicketBacklog(c.db, r.id)) {
      statusReason = 'backlog'
    } else if (hasUnmetDependencies(c.db, r.id)) {
      statusReason = 'waiting_deps'
    }
  }

  const retryRow = getNextPendingRetryEffect(c.db, r.id)
  return {
    id: r.id,
    phase,
    ...(statusReason ? { statusReason } : {}),
    ...(retryRow ? { retryAt: retryRow.nextAt } : {}),
    ended,
    archived,
  }
}

export function normalizePrUrl(raw: string): string {
  const trimmed = raw.trim()
  try {
    const u = new URL(trimmed)
    const pathname = u.pathname
      .replace(/\/+$/, '')
      .replace(/(\/(?:pull|merge_requests)\/\d+)\/(?:files|commits|checks|diffs)$/i, '$1')
    return `${u.protocol.toLowerCase()}//${u.host.toLowerCase()}${pathname}`
  } catch {
    return trimmed.replace(/\/+$/, '')
  }
}

function mergeStringLists(target: DeliverableView, source: DeliverableView): void {
  for (const l of source.links) {
    if (!target.links.includes(l)) target.links.push(l)
  }
  if (source.files?.length) {
    const merged = target.files ? [...target.files] : []
    for (const f of source.files) {
      if (!merged.includes(f)) merged.push(f)
    }
    if (merged.length > 0) target.files = merged
  }
}

function compareDeliverablesDesc(a: DeliverableView, b: DeliverableView): number {
  return b.at - a.at || b.reportId - a.reportId
}

const deliverableBodyDigests = new WeakMap<DeliverableView, string>()

function hashDeliverableBody(body: string): string {
  return createHash('sha256').update(body).digest('base64url')
}

function cloneDeliverableView(item: DeliverableView): DeliverableView {
  const copy: DeliverableView = {
    ...item,
    links: [...item.links],
    ...(item.files ? { files: [...item.files] } : {}),
  }
  const digest = deliverableBodyDigests.get(item)
  if (digest !== undefined) deliverableBodyDigests.set(copy, digest)
  return copy
}

function deliverableMetaKey(item: DeliverableView): string {
  return `${item.ticketId}|${item.title ?? ''}|${item.links.join(',')}|${item.files?.join(',') ?? ''}`
}

function deliverableContentKey(item: DeliverableView): string {
  const bodyKey = item.body
    ? hashDeliverableBody(item.body)
    : (deliverableBodyDigests.get(item) ?? (item.hasBody ? '__has_body__' : ''))
  return `${item.ticketId}|${item.title ?? ''}|${bodyKey}|${item.links.join(',')}|${item.files?.join(',') ?? ''}`
}

function resolveCollidingDeliverableBodyDigests(
  items: readonly DeliverableView[],
  db: InspectCtx['db'],
): void {
  const groups = new Map<string, DeliverableView[]>()
  for (const item of items) {
    if (item.pr || !item.hasBody) continue
    const key = deliverableMetaKey(item)
    let list = groups.get(key)
    if (!list) {
      list = []
      groups.set(key, list)
    }
    list.push(item)
  }

  const unresolvedReports: DeliverableView[] = []
  const unresolvedCurated: DeliverableView[] = []
  for (const group of groups.values()) {
    if (group.length < 2) continue
    for (const item of group) {
      if (item.body !== undefined || deliverableBodyDigests.has(item)) continue
      if (item.reportId > 0) {
        unresolvedReports.push(item)
      } else if (item.curated && item.reportId <= -1_000_000) {
        unresolvedCurated.push(item)
      }
    }
  }

  if (unresolvedReports.length > 0) {
    const reportsById = getReportsStatusAndDataByIds(
      db,
      unresolvedReports.map((item) => item.reportId),
    )
    for (const item of unresolvedReports) {
      const raw = reportsById.get(item.reportId)
      let digest = ''
      if (raw) {
        try {
          const parsed = JSON.parse(raw.data) as Report
          const delivBody =
            typeof parsed.deliverable?.body === 'string' && parsed.deliverable.body.trim()
              ? parsed.deliverable.body.trim()
              : undefined
          if (delivBody) digest = hashDeliverableBody(delivBody)
        } catch {
          // ignore malformed JSON
        }
      }
      deliverableBodyDigests.set(item, digest)
    }
  }

  if (unresolvedCurated.length > 0) {
    const artifactsById = getPlanArtifactBodiesByIds(
      db,
      unresolvedCurated.map((item) => -item.reportId - 1_000_000),
    )
    for (const item of unresolvedCurated) {
      const art = artifactsById.get(-item.reportId - 1_000_000)
      const resolvedBody = art
        ? (art.body ?? (art.filePath ? `\`${art.filePath}\`` : undefined))
        : undefined
      deliverableBodyDigests.set(item, resolvedBody ? hashDeliverableBody(resolvedBody) : '')
    }
  }
}

function mergeDeliverableInto(target: DeliverableView, source: DeliverableView): void {
  mergeStringLists(target, source)
  if (target.title === undefined && source.title !== undefined) target.title = source.title
  if (target.body === undefined && source.body !== undefined) target.body = source.body
  if (source.hasBody) target.hasBody = true
  target.project ??= source.project
  target.projectId ??= source.projectId
  target.planId ??= source.planId
  target.planSlug ??= source.planSlug
  target.planTitle ??= source.planTitle
  target.sourceSession ??= source.sourceSession
}

export function mergeDeliverablesByPr(
  items: DeliverableView[],
  opts?: { db?: InspectCtx['db'] },
): DeliverableView[] {
  if (opts?.db) {
    resolveCollidingDeliverableBodyDigests(items, opts.db)
  }
  const out: DeliverableView[] = []
  const byPr = new Map<string, DeliverableView>()
  const seenContent = new Set<string>()
  for (const item of items) {
    if (item.pr) {
      const key = normalizePrUrl(item.pr)
      const existing = byPr.get(key)
      if (existing) {
        mergeDeliverableInto(existing, item)
      } else {
        const copy = cloneDeliverableView(item)
        byPr.set(key, copy)
        out.push(copy)
      }
    } else {
      const contentKey = deliverableContentKey(item)
      if (!seenContent.has(contentKey)) {
        seenContent.add(contentKey)
        out.push(item)
      }
    }
  }
  return out
}

interface ParsedDeliverableFields {
  title?: string
  body?: string
  hasBody: boolean
  bodyDigest?: string
  links: string[]
  files: string[]
  diffTargets: GitDiffTarget[]
  pr?: string
  kind?: DeliverableViewKind
}

interface CachedParsedReport {
  parsed: Report | null
  pr?: string
  fields?: ParsedDeliverableFields | null
}

interface ProjectLookupIndex {
  byId: Map<string, ProjectConfig>
  byName: Map<string, ProjectConfig>
}

function buildProjectLookupIndex(
  projects?: readonly ProjectConfig[],
): ProjectLookupIndex | undefined {
  if (!projects?.length) return undefined
  const byId = new Map<string, ProjectConfig>()
  const byName = new Map<string, ProjectConfig>()
  for (const p of projects) {
    const id = typeof p.id === 'string' ? p.id.trim() : ''
    if (id && !byId.has(id)) byId.set(id, p)
    const name = typeof p.name === 'string' ? p.name.trim() : ''
    if (name && !byName.has(name)) byName.set(name, p)
  }
  return { byId, byName }
}

function resolveQueryProjectIds(
  projects: readonly ProjectConfig[] | undefined,
  query: string | undefined,
): string[] | undefined {
  if (!query || !projects?.length) return undefined
  const out: string[] = []
  for (const p of projects) {
    const id = typeof p.id === 'string' ? p.id.trim() : ''
    const name = typeof p.name === 'string' ? p.name.trim() : ''
    if (!id) continue
    if (name.toLowerCase().includes(query) || id.toLowerCase().includes(query)) {
      out.push(id)
    }
  }
  return out.length > 0 ? out : undefined
}

function parseDeliverableFields(
  parsed: Report,
  allowHandoffWithoutPr: boolean,
  omitBody = false,
): ParsedDeliverableFields | null {
  const deliv = parsed.deliverable
  const delivKind = deliv?.kind
  const pr = typeof parsed.pr === 'string' && parsed.pr.trim() ? parsed.pr.trim() : undefined
  const diffTargets = cleanGitDiffTargets(parsed.diffTargets)
  if (!allowHandoffWithoutPr && delivKind === 'handoff' && !pr && diffTargets.length === 0)
    return null
  const title =
    typeof deliv?.title === 'string' && deliv.title.trim() ? deliv.title.trim() : undefined
  const delivBody =
    typeof deliv?.body === 'string' && deliv.body.trim() ? deliv.body.trim() : undefined
  const summary =
    allowHandoffWithoutPr && typeof parsed.summary === 'string' && parsed.summary.trim()
      ? parsed.summary.trim()
      : undefined
  const rawBody = delivBody ?? summary
  const projectedHasDelivBody = (deliv as { hasBody?: unknown } | undefined)?.hasBody === true
  const projectedHasSummary =
    allowHandoffWithoutPr && (parsed as { hasSummary?: unknown }).hasSummary === true
  const hasBody = rawBody !== undefined || projectedHasDelivBody || projectedHasSummary
  const body = omitBody ? undefined : rawBody
  const bodyDigest = omitBody && rawBody !== undefined ? hashDeliverableBody(rawBody) : undefined
  const links = Array.isArray(deliv?.links)
    ? [...new Set(deliv.links.map((x) => String(x).trim()).filter(Boolean))]
    : []
  const files = Array.isArray(parsed.files)
    ? [...new Set(parsed.files.map((x) => String(x).trim()).filter(Boolean))]
    : []
  if (
    !title &&
    !hasBody &&
    links.length === 0 &&
    files.length === 0 &&
    diffTargets.length === 0 &&
    !pr
  )
    return null
  const kind: DeliverableViewKind | undefined =
    delivKind === 'handoff'
      ? allowHandoffWithoutPr
        ? 'handoff'
        : pr
          ? 'pr'
          : diffTargets.length > 0
            ? 'diff'
            : 'handoff'
      : delivKind === 'document' || delivKind === 'report'
        ? delivKind
        : pr
          ? 'pr'
          : diffTargets.length > 0
            ? 'diff'
            : !title && !hasBody && files.length > 0
              ? 'file'
              : !title && !hasBody && links.length > 0
                ? 'link'
                : undefined
  return { title, body, hasBody, bodyDigest, links, files, diffTargets, pr, kind }
}

interface DeliverableMeta {
  projectId?: string
  project?: string
  planId?: number
  planSlug?: string
  planTitle?: string
}

function buildDeliverableViewFromFields(
  row: DeliverableReportRow,
  fields: ParsedDeliverableFields,
  role: string | undefined,
  ticketTitle: string,
  meta?: DeliverableMeta,
): DeliverableView {
  const view: DeliverableView = {
    reportId: row.id,
    ticketId: row.ticketId,
    ticketTitle,
    assignmentId: row.assignmentId,
    ...(role ? { role } : {}),
    ...(meta?.projectId ? { projectId: meta.projectId } : {}),
    ...(meta?.project ? { project: meta.project } : {}),
    ...(typeof meta?.planId === 'number' ? { planId: meta.planId } : {}),
    ...(meta?.planSlug ? { planSlug: meta.planSlug } : {}),
    ...(meta?.planTitle ? { planTitle: meta.planTitle } : {}),
    sourceSession: { kind: 'ticket', ticketId: row.ticketId },
    status: row.status,
    ...(fields.kind ? { kind: fields.kind } : {}),
    ...(fields.title ? { title: fields.title } : {}),
    ...(fields.body ? { body: fields.body } : {}),
    hasBody: fields.hasBody,
    links: [...fields.links],
    ...(fields.files.length ? { files: [...fields.files] } : {}),
    ...(fields.diffTargets.length ? { diffTargets: [...fields.diffTargets] } : {}),
    ...(fields.pr ? { pr: fields.pr } : {}),
    at: row.at,
  }
  if (fields.bodyDigest !== undefined) {
    deliverableBodyDigests.set(view, fields.bodyDigest)
  }
  return view
}

function getCachedParsedReport(
  row: DeliverableReportRow,
  reportCache?: Map<number, CachedParsedReport>,
): CachedParsedReport {
  if (reportCache) {
    const cached = reportCache.get(row.id)
    if (cached !== undefined) return cached
  }
  let entry: CachedParsedReport
  try {
    const parsed = JSON.parse(row.data) as Report
    const pr = typeof parsed.pr === 'string' && parsed.pr.trim() ? parsed.pr.trim() : undefined
    entry = { parsed, pr }
  } catch {
    entry = { parsed: null, fields: null }
  }
  reportCache?.set(row.id, entry)
  return entry
}

function buildDeliverableView(
  row: DeliverableReportRow,
  role: string | undefined,
  ticketTitle: string,
  allowHandoffWithoutPr: boolean,
  meta?: DeliverableMeta,
  omitBody = false,
): DeliverableView | null {
  let parsed: Report
  try {
    parsed = JSON.parse(row.data) as Report
  } catch {
    return null
  }
  const fields = parseDeliverableFields(parsed, allowHandoffWithoutPr, omitBody)
  if (!fields) return null
  return buildDeliverableViewFromFields(row, fields, role, ticketTitle, meta)
}

function parseDeliverableRow(
  row: DeliverableReportRow,
  role: string | undefined,
  ticketTitle: string,
  meta?: DeliverableMeta,
  reportCache?: Map<number, CachedParsedReport>,
  omitBody = false,
): DeliverableView | null {
  const entry = getCachedParsedReport(row, reportCache)
  if (entry.fields === undefined) {
    entry.fields = entry.parsed ? parseDeliverableFields(entry.parsed, false, omitBody) : null
  }
  if (!entry.fields) return null
  return buildDeliverableViewFromFields(row, entry.fields, role, ticketTitle, meta)
}

export function planArtifactToDeliverableView(
  db: InspectCtx['db'],
  row: PlanArtifactRecord,
  planMeta: {
    id?: number
    slug: string
    title: string
    project?: string | null
    projectId?: string | null
  },
  titleState?: ReadonlyMap<string, string>,
): DeliverableView {
  const planId = planMeta.id ?? row.planId
  const ticketId = row.sourceTicketId ?? `plan:${planMeta.slug}`
  const ticketTitle = row.sourceTicketId
    ? ((titleState
        ? titleState.get(`ticket_title:${row.sourceTicketId}`)
        : getState(db, `ticket_title:${row.sourceTicketId}`)) ?? row.sourceTicketId)
    : planMeta.title
  const bodyOmitted = row.hasBody !== undefined
  const body = bodyOmitted
    ? undefined
    : (row.body ?? (row.filePath ? `\`${row.filePath}\`` : undefined))
  const hasBody = bodyOmitted ? Boolean(row.hasBody || row.filePath) : Boolean(body?.trim())
  const project = planMeta.project?.trim() || undefined
  const projectId = planMeta.projectId?.trim() || undefined
  const sourceSession: DeliverableSourceSession = row.sourceTicketId
    ? { kind: 'ticket', ticketId: row.sourceTicketId }
    : { kind: 'plan', planId, planSlug: planMeta.slug }
  return {
    reportId: -(1_000_000 + row.id),
    ticketId,
    ticketTitle,
    assignmentId: `plan:${row.planId}:artifact:${row.key}`,
    ...(row.role ? { role: row.role } : {}),
    ...(projectId ? { projectId } : {}),
    ...(project ? { project } : {}),
    planId,
    planSlug: planMeta.slug,
    planTitle: planMeta.title,
    sourceSession,
    status: 'ready',
    kind: row.kind,
    curated: true,
    artifactKey: row.key,
    ...(row.filePath ? { filePath: row.filePath } : {}),
    ...(row.diffTargets?.length ? { diffTargets: [...row.diffTargets] } : {}),
    title: row.title,
    ...(body ? { body } : {}),
    hasBody,
    links: [...row.links],
    ...(row.pr ? { pr: row.pr } : {}),
    at: row.updatedAt,
  }
}

export function combineCuratedAndTicketDeliverables(
  curatedRows: PlanArtifactRecord[],
  curatedViews: DeliverableView[],
  ticketDeliverables: DeliverableView[],
  opts: { curatedHidesUntyped: boolean; db?: InspectCtx['db'] },
): DeliverableView[] {
  const curatedClones = curatedViews.map(cloneDeliverableView)
  const curatedByReportId = new Map<number, DeliverableView>()
  const curatedByPr = new Map<string, DeliverableView>()
  for (let i = 0; i < curatedRows.length; i++) {
    const row = curatedRows[i]
    const view = curatedClones[i]
    if (typeof row.sourceReportId === 'number') {
      curatedByReportId.set(row.sourceReportId, view)
    }
    if (view.pr) {
      curatedByPr.set(normalizePrUrl(view.pr), view)
    }
  }

  const remaining: DeliverableView[] = []
  for (const d of ticketDeliverables) {
    const byRep = curatedByReportId.get(d.reportId)
    if (byRep) {
      mergeStringLists(byRep, d)
      byRep.project ??= d.project
      byRep.projectId ??= d.projectId
      continue
    }
    if (d.pr) {
      const byPr = curatedByPr.get(normalizePrUrl(d.pr))
      if (byPr) {
        mergeStringLists(byPr, d)
        byPr.project ??= d.project
        byPr.projectId ??= d.projectId
        continue
      }
    }
    if (opts.curatedHidesUntyped && curatedViews.length > 0) {
      if (!(Boolean(d.pr) || d.kind === 'document' || d.kind === 'report')) continue
    }
    remaining.push(d)
  }

  const combined = [...curatedClones, ...remaining]
  combined.sort((a, b) => b.at - a.at || b.reportId - a.reportId)
  return mergeDeliverablesByPr(combined, opts.db ? { db: opts.db } : undefined)
}

interface AuthoritativeTicketRows {
  ticketId: string
  role: string | undefined
  longLived: boolean
  ticketTitle: string
  meta: DeliverableMeta
  rows: DeliverableReportRow[]
}

interface ParsedTicketDeliverableMeta {
  role: string | undefined
  longLived: boolean
  meta: DeliverableMeta
}

function parseTicketDeliverableMeta(
  c: InspectCtx,
  first: DeliverableReportRow,
  projectIndex?: ProjectLookupIndex,
): ParsedTicketDeliverableMeta {
  let role: string | undefined
  let placementProjectId: string | undefined
  let placementProject: string | undefined
  let placementScope: string | undefined
  if (first.placement) {
    try {
      const parsed = JSON.parse(first.placement) as {
        role?: string
        projectId?: string
        project?: string
        scope?: string
      }
      role = parsed.role
      placementProjectId =
        typeof parsed.projectId === 'string' && parsed.projectId.trim()
          ? parsed.projectId.trim()
          : undefined
      placementProject =
        typeof parsed.project === 'string' && parsed.project.trim()
          ? parsed.project.trim()
          : undefined
      placementScope =
        typeof parsed.scope === 'string' && parsed.scope.trim() ? parsed.scope.trim() : undefined
    } catch {}
  }
  const resolvedProject = projectIndex
    ? ((placementProjectId ? projectIndex.byId.get(placementProjectId) : undefined) ??
      (placementProject ? projectIndex.byName.get(placementProject) : undefined))
    : c.projects?.length
      ? findProjectByRef(c.projects, { id: placementProjectId, name: placementProject })
      : undefined
  const projectId = resolvedProject?.id ?? placementProjectId
  const project = resolvedProject?.name ?? placementProject ?? placementScope
  const meta: DeliverableMeta = {
    ...(projectId ? { projectId } : {}),
    ...(project ? { project } : {}),
    ...(typeof first.planId === 'number' ? { planId: first.planId } : {}),
    ...(first.planSlug ? { planSlug: first.planSlug } : {}),
    ...(first.planTitle ? { planTitle: first.planTitle } : {}),
  }
  let longLived = false
  if (first.mandate && first.mandate !== '{}' && first.mandate.includes('longLived')) {
    try {
      longLived = Boolean((JSON.parse(first.mandate) as { longLived?: unknown }).longLived)
    } catch {}
  }
  return { role, longLived, meta }
}

function selectAuthoritativeTicketRows(
  ticketRows: readonly DeliverableReportRow[],
  hasRole: boolean,
): DeliverableReportRow[] {
  // Keep at most the newest report per assignment before filtering out summary-only rows,
  // so legacy DBs (origin IS NULL) still suppress worker deliverables superseded by a Role report.
  const seenAssignment = new Set<string>()
  const authoritativeRows: DeliverableReportRow[] = []
  for (const row of ticketRows) {
    if (hasRole && row.origin === 'worker') continue
    if (seenAssignment.has(row.assignmentId)) continue
    seenAssignment.add(row.assignmentId)
    authoritativeRows.push(row)
  }
  return authoritativeRows
}

function extractTicketDeliverables(
  ticket: {
    role: string | undefined
    longLived: boolean
    ticketTitle: string
    meta: DeliverableMeta
    rows: readonly DeliverableReportRow[]
  },
  reportCache?: Map<number, CachedParsedReport>,
  omitBody = false,
): { deliverables: DeliverableView[]; missingPr: boolean } {
  const deliverables: DeliverableView[] = []
  if (ticket.longLived) {
    for (const row of ticket.rows) {
      const parsed = parseDeliverableRow(
        row,
        ticket.role,
        ticket.ticketTitle,
        ticket.meta,
        reportCache,
        omitBody,
      )
      if (parsed) deliverables.push(parsed)
    }
    return { deliverables, missingPr: false }
  }

  for (let i = 0; i < ticket.rows.length; i++) {
    const picked = parseDeliverableRow(
      ticket.rows[i],
      ticket.role,
      ticket.ticketTitle,
      ticket.meta,
      reportCache,
      omitBody,
    )
    if (!picked) continue
    let missingPr = false
    if (!picked.pr) {
      for (let j = i + 1; j < ticket.rows.length; j++) {
        const earlierRow = ticket.rows[j]
        if (!earlierRow.data.includes('"pr"')) continue
        const earlier = getCachedParsedReport(earlierRow, reportCache)
        if (earlier.pr) {
          picked.pr = earlier.pr
          picked.kind ??= 'pr'
          break
        }
      }
      if (!picked.pr) missingPr = true
    }
    deliverables.push(picked)
    return { deliverables, missingPr }
  }
  return { deliverables, missingPr: false }
}

function collectAuthoritativeTicketRows(
  c: InspectCtx,
  rows: DeliverableReportRow[],
  projectIndex?: ProjectLookupIndex,
): AuthoritativeTicketRows[] {
  const byTicket = new Map<string, DeliverableReportRow[]>()
  for (const row of rows) {
    let list = byTicket.get(row.ticketId)
    if (!list) {
      list = []
      byTicket.set(row.ticketId, list)
    }
    list.push(row)
  }

  const titleState =
    byTicket.size > 0
      ? getStatesByKeys(
          c.db,
          [...byTicket.keys()].map((id) => `ticket_title:${id}`),
        )
      : new Map<string, string>()

  const effectiveProjectIndex = projectIndex ?? buildProjectLookupIndex(c.projects)
  const out: AuthoritativeTicketRows[] = []
  for (const [ticketId, ticketRows] of byTicket) {
    const { role, longLived, meta } = parseTicketDeliverableMeta(
      c,
      ticketRows[0],
      effectiveProjectIndex,
    )
    const ticketTitle = titleState.get(`ticket_title:${ticketId}`) ?? ticketRows[0].shortName
    const authoritativeRows = selectAuthoritativeTicketRows(ticketRows, Boolean(role))
    out.push({ ticketId, role, longLived, ticketTitle, meta, rows: authoritativeRows })
  }
  return out
}

function extractDeliverablesWithPendingPr(
  c: InspectCtx,
  rows: DeliverableReportRow[],
  projectIndex?: ProjectLookupIndex,
  reportCache?: Map<number, CachedParsedReport>,
  omitBody = false,
): { deliverables: DeliverableView[]; ticketsMissingPr: string[] } {
  const collected: DeliverableView[] = []
  const ticketsMissingPr: string[] = []
  for (const ticket of collectAuthoritativeTicketRows(c, rows, projectIndex)) {
    const extracted = extractTicketDeliverables(ticket, reportCache, omitBody)
    for (const d of extracted.deliverables) collected.push(d)
    if (extracted.missingPr) ticketsMissingPr.push(ticket.ticketId)
  }

  collected.sort(compareDeliverablesDesc)
  return {
    deliverables: mergeDeliverablesByPr(collected, omitBody ? { db: c.db } : undefined),
    ticketsMissingPr,
  }
}

function extractDeliverablesFromRows(
  c: InspectCtx,
  rows: DeliverableReportRow[],
  projectIndex?: ProjectLookupIndex,
  reportCache?: Map<number, CachedParsedReport>,
  omitBody = false,
): DeliverableView[] {
  return extractDeliverablesWithPendingPr(c, rows, projectIndex, reportCache, omitBody).deliverables
}

interface NormalizedDeliverableFilter {
  project?: string
  role?: string
  kinds?: Set<DeliverableViewKind>
  planId?: number
  curated?: boolean
  query?: string
}

function normalizeDeliverableFilter(filter: DeliverableFilter): NormalizedDeliverableFilter {
  const project =
    filter.project !== undefined ? filter.project.trim().toLowerCase() || undefined : undefined
  const role = filter.role !== undefined ? filter.role.trim().toLowerCase() || undefined : undefined
  let kinds: Set<DeliverableViewKind> | undefined
  if (filter.kind !== undefined) {
    const allowed = Array.isArray(filter.kind) ? filter.kind : [filter.kind]
    if (allowed.length > 0) kinds = new Set(allowed)
  }
  const query =
    filter.query !== undefined ? filter.query.trim().toLowerCase() || undefined : undefined
  return {
    project,
    role,
    kinds,
    planId: typeof filter.planId === 'number' ? filter.planId : undefined,
    curated: typeof filter.curated === 'boolean' ? filter.curated : undefined,
    query,
  }
}

function fieldIncludesLower(value: string | undefined, needle: string): boolean {
  return (
    value !== undefined && value.length >= needle.length && value.toLowerCase().includes(needle)
  )
}

function matchesDeliverableQuery(d: DeliverableView, q: string): boolean {
  if (
    fieldIncludesLower(d.title, q) ||
    fieldIncludesLower(d.ticketTitle, q) ||
    fieldIncludesLower(d.ticketId, q) ||
    fieldIncludesLower(d.project, q) ||
    fieldIncludesLower(d.role, q) ||
    fieldIncludesLower(d.planTitle, q) ||
    fieldIncludesLower(d.planSlug, q) ||
    fieldIncludesLower(d.kind, q) ||
    fieldIncludesLower(d.pr, q) ||
    fieldIncludesLower(d.filePath, q)
  ) {
    return true
  }
  if (d.files) {
    for (const f of d.files) {
      if (fieldIncludesLower(f, q)) return true
    }
  }
  for (const l of d.links) {
    if (fieldIncludesLower(l, q)) return true
  }
  return fieldIncludesLower(d.body, q)
}

function matchesDeliverableFilter(
  d: DeliverableView,
  filter: NormalizedDeliverableFilter,
  allowHandoff = false,
): boolean {
  if (!allowHandoff && d.kind === 'handoff') return false
  if (filter.project !== undefined) {
    const p = d.project?.toLowerCase() ?? ''
    const pid = d.projectId?.toLowerCase() ?? ''
    if (p !== filter.project && pid !== filter.project) return false
  }
  if (filter.role !== undefined && (d.role?.toLowerCase() ?? '') !== filter.role) return false
  if (filter.kinds !== undefined && (!d.kind || !filter.kinds.has(d.kind))) return false
  if (filter.planId !== undefined && d.planId !== filter.planId) return false
  if (filter.curated !== undefined && Boolean(d.curated) !== filter.curated) return false
  if (filter.query !== undefined && !matchesDeliverableQuery(d, filter.query)) return false
  return true
}

function ticketMatchesProjectAndRole(
  role: string | undefined,
  meta: DeliverableMeta,
  filter: NormalizedDeliverableFilter,
): boolean {
  if (filter.role !== undefined && (role?.toLowerCase() ?? '') !== filter.role) return false
  if (filter.project !== undefined) {
    const p = meta.project?.toLowerCase() ?? ''
    const pid = meta.projectId?.toLowerCase() ?? ''
    if (p === filter.project || pid === filter.project) return true
    if (!meta.project || !meta.projectId) {
      return filter.role !== undefined
    }
    return false
  }
  return true
}

function loadCuratedTicketTitleState(
  db: InspectCtx['db'],
  curatedRows: readonly PlanArtifactRecord[],
): Map<string, string> {
  const keys: string[] = []
  for (const r of curatedRows) {
    if (r.sourceTicketId) keys.push(`ticket_title:${r.sourceTicketId}`)
  }
  return keys.length > 0 ? getStatesByKeys(db, keys) : new Map<string, string>()
}

function mapCuratedArtifactsToViews(
  db: InspectCtx['db'],
  curatedRows: readonly PlanArtifactWithPlanRecord[],
): DeliverableView[] {
  if (curatedRows.length === 0) return []
  const titleState = loadCuratedTicketTitleState(db, curatedRows)
  return curatedRows.map((r) =>
    planArtifactToDeliverableView(
      db,
      r,
      {
        id: r.planId,
        slug: r.planSlug,
        title: r.planTitle,
        project: r.planProject,
        projectId: r.planProjectId,
      },
      titleState,
    ),
  )
}

function hasJsDeliverablePostFilter(filter: NormalizedDeliverableFilter): boolean {
  return Boolean(filter.project || filter.role || filter.kinds || filter.query)
}

function loadEnrichmentReportRowsForCurated(
  c: InspectCtx,
  curatedRows: readonly PlanArtifactWithPlanRecord[],
  opts: { planId?: number; initiator?: string },
): DeliverableReportRow[] {
  const sourceTicketIds: string[] = []
  const prUrls: string[] = []
  const planIdsWithoutTicket: number[] = []
  for (const r of curatedRows) {
    if (r.sourceTicketId) {
      sourceTicketIds.push(r.sourceTicketId)
    } else if (typeof r.sourceReportId === 'number') {
      planIdsWithoutTicket.push(r.planId)
    }
    if (r.pr) {
      prUrls.push(normalizePrUrl(r.pr))
    }
  }
  const rows: DeliverableReportRow[] = []
  const seenIds = new Set<number>()
  const fetchedTicketIds = new Set<string>(sourceTicketIds)
  const addRow = (r: DeliverableReportRow) => {
    if (seenIds.has(r.id)) return
    seenIds.add(r.id)
    rows.push(r)
  }
  let multiSource = false
  if (sourceTicketIds.length > 0) {
    for (const r of listDeliverableReportRowsForTickets(c.db, sourceTicketIds, opts)) {
      addRow(r)
    }
  }
  if (planIdsWithoutTicket.length > 0) {
    if (rows.length > 0) multiSource = true
    for (const r of listDeliverableReportRowsForPlans(c.db, planIdsWithoutTicket, {
      initiator: opts.initiator,
    })) {
      fetchedTicketIds.add(r.ticketId)
      addRow(r)
    }
  }
  if (prUrls.length > 0) {
    const prRows = listDeliverableReportRowsForPrs(c.db, prUrls, {
      planId: opts.planId,
      initiator: opts.initiator,
      excludeTicketIds: [...fetchedTicketIds],
    })
    const siblingTicketIds: string[] = []
    for (const r of prRows) {
      if (rows.length > 0) multiSource = true
      addRow(r)
      if (!fetchedTicketIds.has(r.ticketId)) {
        fetchedTicketIds.add(r.ticketId)
        siblingTicketIds.push(r.ticketId)
      }
    }
    if (siblingTicketIds.length > 0) {
      for (const r of listDeliverableReportRowsForTickets(c.db, siblingTicketIds, opts)) {
        addRow(r)
      }
    }
  }
  if (multiSource) {
    rows.sort((a, b) => b.at - a.at || b.id - a.id)
  }
  return rows
}

interface TicketDeliverableState {
  ticketId: string
  role: string | undefined
  longLived: boolean
  ticketTitle: string
  titleLoaded: boolean
  matchesPreFilter: boolean
  extracted: boolean
  meta: DeliverableMeta
  rows: DeliverableReportRow[]
  rowsSorted: boolean
  prDeliverables: { normPr: string; view: DeliverableView }[]
  nonPrDeliverables: DeliverableView[]
  missingPr: boolean
}

function deliverablesWithBoundedBatches(
  c: InspectCtx,
  filter: NormalizedDeliverableFilter,
  scopedInitiator: string | undefined,
  effectiveLimit: number,
  curatedContext:
    | { mode: 'exclude'; reportIds: Set<number>; prs: Set<string> }
    | { mode: 'include'; rows: PlanArtifactWithPlanRecord[]; views: DeliverableView[] },
  projectIndex?: ProjectLookupIndex,
  omitBody = false,
): DeliverableView[] {
  const ticketStates = new Map<string, TicketDeliverableState>()
  const reportCache = new Map<number, CachedParsedReport>()
  const seenReportIds = new Set<number>()
  const hydratedTicketIds = new Set<string>()
  const hydratedPlanIds = new Set<number>()
  const hydratedPrs = new Set<string>()
  const pendingPrHydrationTickets = new Set<string>()
  const dirtyTicketIds = new Set<string>()
  const hasTicketPreFilter = Boolean(filter.project || filter.role)
  const rawQuery = filter.query
  const rawQueryProjectIds = resolveQueryProjectIds(c.projects, rawQuery)
  const hasSqlQueryPreFilter = canPushDeliverableQueryPreFilter(rawQuery, rawQueryProjectIds)
  const sqlQuery = hasSqlQueryPreFilter ? rawQuery : undefined
  const sqlQueryProjectIds = hasSqlQueryPreFilter ? rawQueryProjectIds : undefined
  const sqlKinds = filter.kinds && filter.kinds.size > 0 ? [...filter.kinds] : undefined
  const hasSqlPreFilter = Boolean(hasSqlQueryPreFilter || sqlKinds)
  const forceIncludeTicketIds = new Set<string>()

  // Incremental PR merge groups (raw per-ticket DeliverableView objects stay immutable).
  const prGroupRaw = new Map<string, Map<number, DeliverableView>>()
  const mergedPrDeliverables = new Map<string, DeliverableView>()

  // Incremental matched output items keyed by stable group/item ID.
  const matchedItems = new Map<string, DeliverableView>()

  // Pre-indexed curated state when mode === 'include' and curated artifacts exist.
  const hasCurated = curatedContext.mode === 'include' && curatedContext.rows.length > 0
  const curatedIndexByReportId = new Map<number, number>()
  const curatedIndexByPr = new Map<string, number>()
  const curatedIndicesByPr = new Map<string, number[]>()
  const curatedNonPrTicketIds = new Set<string>()
  const curatedContributors: Map<string, DeliverableView>[] = []
  const enrichedCurated: DeliverableView[] = []
  const ticketItemCuratedTarget = new Map<string, number>()
  const nonPrContentGroups = new Map<string, Map<string, DeliverableView>>()
  const nonPrItemContentKey = new Map<string, string>()

  const syncContentGroup = (contentKey: string): void => {
    const group = nonPrContentGroups.get(contentKey)
    const matchKey = `ck:${contentKey}`
    if (!group || group.size === 0) {
      nonPrContentGroups.delete(contentKey)
      matchedItems.delete(matchKey)
      return
    }
    let best: DeliverableView | undefined
    for (const candidate of group.values()) {
      if (!best || compareDeliverablesDesc(candidate, best) < 0) {
        best = candidate
      }
    }
    if (best && matchesDeliverableFilter(best, filter)) {
      matchedItems.set(matchKey, best)
    } else {
      matchedItems.delete(matchKey)
    }
  }

  const setNonPrContentItem = (itemKey: string, view: DeliverableView | undefined): void => {
    const prevCk = nonPrItemContentKey.get(itemKey)
    const nextCk = view ? deliverableContentKey(view) : undefined
    if (prevCk !== undefined && prevCk !== nextCk) {
      nonPrContentGroups.get(prevCk)?.delete(itemKey)
      syncContentGroup(prevCk)
    }
    if (view && nextCk !== undefined) {
      let group = nonPrContentGroups.get(nextCk)
      if (!group) {
        group = new Map()
        nonPrContentGroups.set(nextCk, group)
      }
      group.set(itemKey, view)
      nonPrItemContentKey.set(itemKey, nextCk)
      syncContentGroup(nextCk)
    } else {
      nonPrItemContentKey.delete(itemKey)
    }
  }

  const rebuildCuratedIndices = (dirtyCurated: Set<number>): void => {
    if (!hasCurated || dirtyCurated.size === 0 || curatedContext.mode !== 'include') return
    const dirtyCuratedPrs = new Set<string>()
    for (const idx of dirtyCurated) {
      const view = cloneDeliverableView(curatedContext.views[idx])
      const contribs = curatedContributors[idx]
      if (contribs.size > 0) {
        const sorted =
          contribs.size === 1
            ? [...contribs.values()]
            : [...contribs.values()].sort(compareDeliverablesDesc)
        for (const d of sorted) {
          mergeStringLists(view, d)
          view.project ??= d.project
          view.projectId ??= d.projectId
        }
      }
      enrichedCurated[idx] = view
      if (view.pr) {
        dirtyCuratedPrs.add(normalizePrUrl(view.pr))
      } else {
        setNonPrContentItem(`curated:${idx}`, view)
      }
    }
    for (const normPr of dirtyCuratedPrs) {
      const indices = curatedIndicesByPr.get(normPr)!
      const views = indices.map((i) => enrichedCurated[i])
      if (views.length > 1) views.sort(compareDeliverablesDesc)
      const merged = views.length === 1 ? views[0] : mergeDeliverablesByPr(views)[0]
      const matchKey = `curated-pr:${normPr}`
      if (matchesDeliverableFilter(merged, filter)) {
        matchedItems.set(matchKey, merged)
      } else {
        matchedItems.delete(matchKey)
      }
    }
  }

  if (hasCurated && curatedContext.mode === 'include') {
    const initialDirty = new Set<number>()
    for (let i = 0; i < curatedContext.rows.length; i++) {
      const row = curatedContext.rows[i]
      const view = curatedContext.views[i]
      curatedContributors.push(new Map())
      enrichedCurated.push(cloneDeliverableView(view))
      if (row.sourceTicketId) {
        forceIncludeTicketIds.add(row.sourceTicketId)
      }
      if (typeof row.sourceReportId === 'number') {
        curatedIndexByReportId.set(row.sourceReportId, i)
      }
      if (view.pr) {
        const norm = normalizePrUrl(view.pr)
        curatedIndexByPr.set(norm, i)
        let list = curatedIndicesByPr.get(norm)
        if (!list) {
          list = []
          curatedIndicesByPr.set(norm, list)
        }
        list.push(i)
      } else {
        curatedNonPrTicketIds.add(view.ticketId)
      }
      initialDirty.add(i)
    }
    rebuildCuratedIndices(initialDirty)
  }

  const removeTicketDeliverable = (itemKey: string, dirtyCurated: Set<number>): void => {
    if (hasCurated) {
      const prevTarget = ticketItemCuratedTarget.get(itemKey)
      if (prevTarget !== undefined) {
        ticketItemCuratedTarget.delete(itemKey)
        curatedContributors[prevTarget].delete(itemKey)
        dirtyCurated.add(prevTarget)
        return
      }
      if (nonPrItemContentKey.has(itemKey)) {
        setNonPrContentItem(itemKey, undefined)
        return
      }
    }
    matchedItems.delete(itemKey)
  }

  const upsertTicketDeliverable = (
    itemKey: string,
    view: DeliverableView,
    dirtyCurated: Set<number>,
  ): void => {
    if (curatedContext.mode === 'exclude') {
      if (
        curatedContext.reportIds.has(view.reportId) ||
        (view.pr && curatedContext.prs.has(normalizePrUrl(view.pr)))
      ) {
        matchedItems.delete(itemKey)
        return
      }
      if (matchesDeliverableFilter(view, filter)) {
        matchedItems.set(itemKey, view)
      } else {
        matchedItems.delete(itemKey)
      }
      return
    }

    if (!hasCurated) {
      if (matchesDeliverableFilter(view, filter)) {
        matchedItems.set(itemKey, view)
      } else {
        matchedItems.delete(itemKey)
      }
      return
    }

    // curatedByReportId takes precedence over curatedByPr.
    let targetIdx = curatedIndexByReportId.get(view.reportId)
    if (targetIdx === undefined && view.pr) {
      targetIdx = curatedIndexByPr.get(normalizePrUrl(view.pr))
    }

    const prevTarget = ticketItemCuratedTarget.get(itemKey)
    if (prevTarget !== undefined && prevTarget !== targetIdx) {
      curatedContributors[prevTarget].delete(itemKey)
      dirtyCurated.add(prevTarget)
      ticketItemCuratedTarget.delete(itemKey)
    }

    if (targetIdx !== undefined) {
      if (prevTarget === undefined) {
        if (nonPrItemContentKey.has(itemKey)) {
          setNonPrContentItem(itemKey, undefined)
        } else {
          matchedItems.delete(itemKey)
        }
      }
      ticketItemCuratedTarget.set(itemKey, targetIdx)
      curatedContributors[targetIdx].set(itemKey, view)
      dirtyCurated.add(targetIdx)
      return
    }

    if (!view.pr && curatedNonPrTicketIds.has(view.ticketId)) {
      matchedItems.delete(itemKey)
      setNonPrContentItem(itemKey, view)
    } else {
      if (nonPrItemContentKey.has(itemKey)) {
        setNonPrContentItem(itemKey, undefined)
      }
      if (matchesDeliverableFilter(view, filter)) {
        matchedItems.set(itemKey, view)
      } else {
        matchedItems.delete(itemKey)
      }
    }
  }

  const mergeRows = (rows: DeliverableReportRow[]): boolean => {
    let added = false
    for (const r of rows) {
      if (seenReportIds.has(r.id)) continue
      seenReportIds.add(r.id)
      added = true
      if (hasCurated && curatedIndexByReportId.has(r.id)) {
        forceIncludeTicketIds.add(r.ticketId)
      }
      let st = ticketStates.get(r.ticketId)
      if (!st) {
        const { role, longLived, meta } = parseTicketDeliverableMeta(c, r, projectIndex)
        const matchesPreFilter =
          !hasTicketPreFilter || ticketMatchesProjectAndRole(role, meta, filter)
        st = {
          ticketId: r.ticketId,
          role,
          longLived,
          ticketTitle: r.shortName,
          titleLoaded: false,
          matchesPreFilter,
          extracted: false,
          meta,
          rows: [r],
          rowsSorted: true,
          prDeliverables: [],
          nonPrDeliverables: [],
          missingPr: false,
        }
        ticketStates.set(r.ticketId, st)
      } else {
        const prev = st.rows[st.rows.length - 1]
        if (r.at > prev.at || (r.at === prev.at && r.id > prev.id)) {
          st.rowsSorted = false
        }
        st.rows.push(r)
      }
      if (st.matchesPreFilter || forceIncludeTicketIds.has(r.ticketId)) {
        dirtyTicketIds.add(r.ticketId)
      }
    }
    return added
  }

  const flushDirtyTickets = (): void => {
    if (dirtyTicketIds.size === 0) return

    const ticketsToProcess: TicketDeliverableState[] = []
    const titlesToLoad: TicketDeliverableState[] = []
    for (const ticketId of dirtyTicketIds) {
      const st = ticketStates.get(ticketId)!
      if (!st.matchesPreFilter && !forceIncludeTicketIds.has(ticketId)) continue
      ticketsToProcess.push(st)
      if (!st.titleLoaded) {
        titlesToLoad.push(st)
      }
    }
    dirtyTicketIds.clear()
    if (ticketsToProcess.length === 0) return

    if (titlesToLoad.length > 0) {
      const titleState = getStatesByKeys(
        c.db,
        titlesToLoad.map((st) => `ticket_title:${st.ticketId}`),
      )
      for (const st of titlesToLoad) {
        st.ticketTitle = titleState.get(`ticket_title:${st.ticketId}`) ?? st.rows[0].shortName
        st.titleLoaded = true
      }
    }

    const dirtyPrs = new Set<string>()
    const dirtyCurated = new Set<number>()

    for (const st of ticketsToProcess) {
      const ticketId = st.ticketId
      if (!st.rowsSorted) {
        st.rows.sort((a, b) => b.at - a.at || b.id - a.id)
        st.rowsSorted = true
      }

      const authoritativeRows = selectAuthoritativeTicketRows(st.rows, Boolean(st.role))
      const extracted = extractTicketDeliverables(
        {
          role: st.role,
          longLived: st.longLived,
          ticketTitle: st.ticketTitle,
          meta: st.meta,
          rows: authoritativeRows,
        },
        reportCache,
        omitBody,
      )
      st.extracted = true

      st.missingPr = extracted.missingPr
      if (extracted.missingPr && !hydratedTicketIds.has(ticketId)) {
        pendingPrHydrationTickets.add(ticketId)
      } else {
        pendingPrHydrationTickets.delete(ticketId)
      }

      const nextPrDeliverables: { normPr: string; view: DeliverableView }[] = []
      const nextNonPrDeliverables: DeliverableView[] = []
      if (extracted.deliverables.length === 1) {
        const only = extracted.deliverables[0]
        if (only.pr) {
          nextPrDeliverables.push({ normPr: normalizePrUrl(only.pr), view: only })
        } else {
          nextNonPrDeliverables.push(only)
        }
      } else if (extracted.deliverables.length > 1) {
        const seenContent = new Set<string>()
        for (const d of extracted.deliverables) {
          if (d.pr) {
            nextPrDeliverables.push({ normPr: normalizePrUrl(d.pr), view: d })
          } else {
            const ck = deliverableContentKey(d)
            if (!seenContent.has(ck)) {
              seenContent.add(ck)
              nextNonPrDeliverables.push(d)
            }
          }
        }
      }

      // Update PR groups for removed/added per-ticket PR deliverables.
      for (const prev of st.prDeliverables) {
        const group = prGroupRaw.get(prev.normPr)
        if (group) {
          group.delete(prev.view.reportId)
          if (group.size === 0) prGroupRaw.delete(prev.normPr)
        }
        dirtyPrs.add(prev.normPr)
      }
      for (const next of nextPrDeliverables) {
        let group = prGroupRaw.get(next.normPr)
        if (!group) {
          group = new Map()
          prGroupRaw.set(next.normPr, group)
        }
        group.set(next.view.reportId, next.view)
        dirtyPrs.add(next.normPr)
      }

      // Update non-PR deliverables for this ticket.
      if (st.nonPrDeliverables.length > 0) {
        const nextNonPrIds = new Set(nextNonPrDeliverables.map((d) => d.reportId))
        for (const prev of st.nonPrDeliverables) {
          if (!nextNonPrIds.has(prev.reportId)) {
            removeTicketDeliverable(`rep:${prev.reportId}`, dirtyCurated)
          }
        }
      }
      for (const next of nextNonPrDeliverables) {
        upsertTicketDeliverable(`rep:${next.reportId}`, next, dirtyCurated)
      }

      st.prDeliverables = nextPrDeliverables
      st.nonPrDeliverables = nextNonPrDeliverables
    }

    // Recompute only PR groups touched by dirty tickets.
    for (const normPr of dirtyPrs) {
      const group = prGroupRaw.get(normPr)
      const itemKey = `pr:${normPr}`
      if (!group || group.size === 0) {
        mergedPrDeliverables.delete(normPr)
        removeTicketDeliverable(itemKey, dirtyCurated)
        continue
      }
      let merged: DeliverableView
      if (group.size === 1) {
        const only = group.values().next().value!
        merged = cloneDeliverableView(only)
      } else {
        const sorted = [...group.values()].sort(compareDeliverablesDesc)
        merged = cloneDeliverableView(sorted[0])
        for (let i = 1; i < sorted.length; i++) {
          mergeDeliverableInto(merged, sorted[i])
        }
      }
      mergedPrDeliverables.set(normPr, merged)
      upsertTicketDeliverable(itemKey, merged, dirtyCurated)
    }

    if (dirtyCurated.size > 0) {
      rebuildCuratedIndices(dirtyCurated)
    }
  }

  const exemptPrHydrationTickets = (prRows: readonly DeliverableReportRow[]): boolean => {
    if (!hasTicketPreFilter) return false
    let exemptedAny = false
    for (const r of prRows) {
      if (!forceIncludeTicketIds.has(r.ticketId)) {
        forceIncludeTicketIds.add(r.ticketId)
        const existing = ticketStates.get(r.ticketId)
        if (existing && !existing.extracted) {
          dirtyTicketIds.add(r.ticketId)
          exemptedAny = true
        }
      }
    }
    return exemptedAny
  }

  const hydrateCrossTicketPrsOnExhausted = (): void => {
    if (!hasTicketPreFilter && !hasSqlPreFilter) return
    if (hasSqlPreFilter && hasCurated && curatedContext.mode === 'include') {
      const curatedTicketIds: string[] = []
      const curatedPlanIds: number[] = []
      for (const cRow of curatedContext.rows) {
        if (cRow.sourceTicketId && !hydratedTicketIds.has(cRow.sourceTicketId)) {
          hydratedTicketIds.add(cRow.sourceTicketId)
          pendingPrHydrationTickets.delete(cRow.sourceTicketId)
          curatedTicketIds.push(cRow.sourceTicketId)
        } else if (
          !cRow.sourceTicketId &&
          typeof cRow.sourceReportId === 'number' &&
          !seenReportIds.has(cRow.sourceReportId) &&
          !hydratedPlanIds.has(cRow.planId)
        ) {
          hydratedPlanIds.add(cRow.planId)
          curatedPlanIds.push(cRow.planId)
        }
      }
      let mergedCurated = false
      if (curatedTicketIds.length > 0) {
        const rows = listDeliverableReportRowsForTickets(c.db, curatedTicketIds, {
          planId: filter.planId,
          initiator: scopedInitiator,
        })
        if (mergeRows(rows)) mergedCurated = true
      }
      if (curatedPlanIds.length > 0) {
        const rows = listDeliverableReportRowsForPlans(c.db, curatedPlanIds, {
          initiator: scopedInitiator,
        })
        if (mergeRows(rows)) mergedCurated = true
      }
      if (mergedCurated) flushDirtyTickets()
    }
    while (true) {
      const prsToHydrate = new Set<string>()
      for (const norm of mergedPrDeliverables.keys()) {
        if (!hydratedPrs.has(norm)) prsToHydrate.add(norm)
      }
      if (curatedContext.mode === 'include') {
        for (const cRow of curatedContext.rows) {
          if (cRow.pr) {
            const norm = normalizePrUrl(cRow.pr)
            if (!hydratedPrs.has(norm)) prsToHydrate.add(norm)
          }
        }
      }
      if (prsToHydrate.size === 0) break
      const prList = [...prsToHydrate]
      for (const pr of prList) hydratedPrs.add(pr)
      const prRows = listDeliverableReportRowsForPrs(c.db, prList, {
        planId: filter.planId,
        initiator: scopedInitiator,
        excludeTicketIds: [...hydratedTicketIds],
      })
      let mergedAny = mergeRows(prRows)
      const exemptedAny = exemptPrHydrationTickets(prRows)
      if (hasSqlPreFilter && prRows.length > 0) {
        const siblingTicketIds: string[] = []
        for (const r of prRows) {
          if (!hydratedTicketIds.has(r.ticketId)) {
            hydratedTicketIds.add(r.ticketId)
            pendingPrHydrationTickets.delete(r.ticketId)
            siblingTicketIds.push(r.ticketId)
          }
        }
        if (siblingTicketIds.length > 0) {
          const ticketRows = listDeliverableReportRowsForTickets(c.db, siblingTicketIds, {
            planId: filter.planId,
            initiator: scopedInitiator,
          })
          if (mergeRows(ticketRows)) mergedAny = true
        }
      }
      if (mergedAny || exemptedAny) {
        flushDirtyTickets()
      }
    }
  }

  const getSortedMatches = (): DeliverableView[] => {
    return [...matchedItems.values()].sort(compareDeliverablesDesc)
  }

  let beforeAt: number | undefined
  let beforeId: number | undefined
  let batchSize = Math.min(Math.max(effectiveLimit * 4, 40), 400)

  while (true) {
    const batch = listDeliverableReportRows(c.db, {
      planId: filter.planId,
      initiator: scopedInitiator,
      query: sqlQuery,
      queryProjectIds: sqlQueryProjectIds,
      kinds: sqlKinds,
      beforeAt,
      beforeId,
      limit: batchSize,
    })
    mergeRows(batch)
    const exhausted = batch.length < batchSize
    if (!exhausted) {
      const last = batch[batch.length - 1]
      beforeAt = last.at
      beforeId = last.id
    }

    if (hasSqlPreFilter && batch.length > 0) {
      const candidateTicketIds: string[] = []
      const candidateTicketIdSet = new Set<string>()
      const candidateBatchReportIds: number[] = []
      for (const r of batch) {
        const st = ticketStates.get(r.ticketId)
        if (!st) continue
        if (!st.matchesPreFilter && !forceIncludeTicketIds.has(r.ticketId)) {
          // When SQLite pre-filtering is combined with project/role filtering:
          // - With a SQL query pre-filter, a non-matching project/role sibling may be the only
          //   row returned for a shared PR whose newer sibling matches project/role.
          // - Without a SQL query pre-filter (kind-only), mergeDeliverableInto never changes
          //   role or an already-populated project/projectId, so only tickets missing project
          //   or projectId whose role (if filtered) matches can inherit a matching project
          //   from a PR sibling.
          const canSeedCrossTicketPr =
            hasSqlQueryPreFilter ||
            (filter.project !== undefined &&
              (!st.meta.project || !st.meta.projectId) &&
              (filter.role === undefined || (st.role?.toLowerCase() ?? '') === filter.role))
          if (!canSeedCrossTicketPr) continue
          forceIncludeTicketIds.add(r.ticketId)
          dirtyTicketIds.add(r.ticketId)
        }
        if (!hydratedTicketIds.has(r.ticketId)) {
          hydratedTicketIds.add(r.ticketId)
          pendingPrHydrationTickets.delete(r.ticketId)
          candidateTicketIds.push(r.ticketId)
          candidateTicketIdSet.add(r.ticketId)
        }
        if (candidateTicketIdSet.has(r.ticketId)) {
          candidateBatchReportIds.push(r.id)
        }
      }
      if (candidateTicketIds.length > 0) {
        const ticketRows = listDeliverableReportRowsForTickets(c.db, candidateTicketIds, {
          planId: filter.planId,
          initiator: scopedInitiator,
          excludeReportIds: candidateBatchReportIds,
        })
        mergeRows(ticketRows)
      }
    }

    flushDirtyTickets()

    if (exhausted) {
      hydrateCrossTicketPrsOnExhausted()
      return getSortedMatches().slice(0, effectiveLimit)
    }

    if (!rawQuery && matchedItems.size >= effectiveLimit && beforeAt !== undefined) {
      let filtered = getSortedMatches()
      if (filtered[effectiveLimit - 1].at > beforeAt) {
        while (true) {
          const cutoffAt = filtered[effectiveLimit - 1].at
          const ticketIdsToHydrate = new Set<string>()
          const planIdsToHydrate = new Set<number>()
          const prsToHydrate = new Set<string>()

          for (const ticketId of pendingPrHydrationTickets) {
            if (hydratedTicketIds.has(ticketId)) {
              pendingPrHydrationTickets.delete(ticketId)
              continue
            }
            const st = ticketStates.get(ticketId)
            const top = st?.nonPrDeliverables[0]
            if (!top || top.at < cutoffAt) continue
            ticketIdsToHydrate.add(ticketId)
          }

          if (curatedContext.mode === 'include') {
            for (const cRow of curatedContext.rows) {
              if (cRow.updatedAt < cutoffAt) continue
              if (cRow.sourceTicketId && !hydratedTicketIds.has(cRow.sourceTicketId)) {
                ticketIdsToHydrate.add(cRow.sourceTicketId)
              }
              if (cRow.pr) {
                const norm = normalizePrUrl(cRow.pr)
                if (!hydratedPrs.has(norm)) prsToHydrate.add(norm)
              }
              if (
                !cRow.sourceTicketId &&
                typeof cRow.sourceReportId === 'number' &&
                !seenReportIds.has(cRow.sourceReportId) &&
                !hydratedPlanIds.has(cRow.planId)
              ) {
                planIdsToHydrate.add(cRow.planId)
              }
            }
          }

          for (const [norm, d] of mergedPrDeliverables) {
            if (d.at < cutoffAt) continue
            if (!hydratedPrs.has(norm)) prsToHydrate.add(norm)
          }

          if (
            ticketIdsToHydrate.size === 0 &&
            planIdsToHydrate.size === 0 &&
            prsToHydrate.size === 0
          ) {
            break
          }

          let mergedAny = false
          if (prsToHydrate.size > 0) {
            const prList = [...prsToHydrate]
            for (const pr of prList) hydratedPrs.add(pr)
            const prRows = listDeliverableReportRowsForPrs(c.db, prList, {
              planId: filter.planId,
              initiator: scopedInitiator,
              excludeTicketIds: [...hydratedTicketIds],
            })
            if (mergeRows(prRows)) mergedAny = true
            if (exemptPrHydrationTickets(prRows)) mergedAny = true
            for (const r of prRows) {
              if (!hydratedTicketIds.has(r.ticketId)) ticketIdsToHydrate.add(r.ticketId)
            }
          }

          if (ticketIdsToHydrate.size > 0) {
            const ticketList = [...ticketIdsToHydrate]
            for (const id of ticketList) {
              hydratedTicketIds.add(id)
              pendingPrHydrationTickets.delete(id)
            }
            const ticketRows = listDeliverableReportRowsForTickets(c.db, ticketList, {
              planId: filter.planId,
              initiator: scopedInitiator,
            })
            if (mergeRows(ticketRows)) mergedAny = true
          }

          if (planIdsToHydrate.size > 0) {
            const planList = [...planIdsToHydrate]
            for (const pid of planList) hydratedPlanIds.add(pid)
            const planRows = listDeliverableReportRowsForPlans(c.db, planList, {
              initiator: scopedInitiator,
            })
            if (mergeRows(planRows)) mergedAny = true
          }

          if (!mergedAny) break

          flushDirtyTickets()
          if (matchedItems.size < effectiveLimit) {
            filtered = []
            break
          }
          filtered = getSortedMatches()
          if (filtered[effectiveLimit - 1].at <= beforeAt) {
            break
          }
        }

        if (filtered.length >= effectiveLimit && filtered[effectiveLimit - 1].at > beforeAt) {
          return filtered.slice(0, effectiveLimit)
        }
      }
    }

    batchSize = Math.min(batchSize * 2, 400)
  }
}

export function projectDeliverableViews(
  items: DeliverableView[],
  includeBody: boolean,
): DeliverableView[] {
  if (includeBody) return items
  return items.map((d) => {
    const hasBody = Boolean(d.hasBody || d.body?.trim())
    if (!('body' in d) && d.hasBody === hasBody) return d
    const { body: _omitted, ...rest } = d
    return { ...rest, hasBody }
  })
}

function extractUnboundedPreFilteredDeliverables(
  c: InspectCtx,
  candidateRows: DeliverableReportRow[],
  opts: {
    planId?: number
    initiator?: string
    curatedRows?: readonly PlanArtifactWithPlanRecord[]
    projectIndex?: ProjectLookupIndex
    reportCache: Map<number, CachedParsedReport>
    omitBody: boolean
  },
): DeliverableView[] {
  const seenReportIds = new Set<number>()
  const hydratedTicketIds = new Set<string>()
  const hydratedPrs = new Set<string>()
  const rows: DeliverableReportRow[] = []
  let needsSort = false

  const addRows = (
    incoming: readonly DeliverableReportRow[],
    markSortIfNonEmpty = true,
  ): boolean => {
    let added = false
    for (const r of incoming) {
      if (seenReportIds.has(r.id)) continue
      seenReportIds.add(r.id)
      if (markSortIfNonEmpty && rows.length > 0) needsSort = true
      rows.push(r)
      added = true
    }
    return added
  }

  addRows(candidateRows, false)
  const initialTicketIds: string[] = []
  const candidateReportIds: number[] = []
  for (const r of candidateRows) {
    candidateReportIds.push(r.id)
    if (!hydratedTicketIds.has(r.ticketId)) {
      hydratedTicketIds.add(r.ticketId)
      initialTicketIds.push(r.ticketId)
    }
  }
  if (initialTicketIds.length > 0) {
    addRows(
      listDeliverableReportRowsForTickets(c.db, initialTicketIds, {
        planId: opts.planId,
        initiator: opts.initiator,
        excludeReportIds: candidateReportIds,
      }),
    )
  }

  if (opts.curatedRows && opts.curatedRows.length > 0) {
    const enrichmentRows = loadEnrichmentReportRowsForCurated(c, opts.curatedRows, {
      planId: opts.planId,
      initiator: opts.initiator,
    })
    for (const r of enrichmentRows) hydratedTicketIds.add(r.ticketId)
    addRows(enrichmentRows)
  }

  if (rows.length === 0) return []
  if (needsSort) {
    rows.sort((a, b) => b.at - a.at || b.id - a.id)
    needsSort = false
  }

  let extracted = extractDeliverablesFromRows(
    c,
    rows,
    opts.projectIndex,
    opts.reportCache,
    opts.omitBody,
  )

  while (true) {
    const prsToHydrate: string[] = []
    for (const d of extracted) {
      if (d.pr) {
        const norm = normalizePrUrl(d.pr)
        if (!hydratedPrs.has(norm)) {
          hydratedPrs.add(norm)
          prsToHydrate.push(norm)
        }
      }
    }
    if (prsToHydrate.length === 0) break
    const prRows = listDeliverableReportRowsForPrs(c.db, prsToHydrate, {
      planId: opts.planId,
      initiator: opts.initiator,
      excludeTicketIds: [...hydratedTicketIds],
    })
    if (prRows.length === 0) break
    let added = addRows(prRows)
    const siblingTicketIds: string[] = []
    for (const r of prRows) {
      if (!hydratedTicketIds.has(r.ticketId)) {
        hydratedTicketIds.add(r.ticketId)
        siblingTicketIds.push(r.ticketId)
      }
    }
    if (siblingTicketIds.length > 0) {
      if (
        addRows(
          listDeliverableReportRowsForTickets(c.db, siblingTicketIds, {
            planId: opts.planId,
            initiator: opts.initiator,
          }),
        )
      ) {
        added = true
      }
    }
    if (!added) break
    if (needsSort) {
      rows.sort((a, b) => b.at - a.at || b.id - a.id)
      needsSort = false
    }
    extracted = extractDeliverablesFromRows(
      c,
      rows,
      opts.projectIndex,
      opts.reportCache,
      opts.omitBody,
    )
  }

  return extracted
}

function deliverablesCore(
  c: InspectCtx,
  filter: DeliverableFilter,
  scopedInitiator: string | undefined,
  effectiveLimit: number | undefined,
  includeBody: boolean,
): DeliverableView[] {
  const normalizedFilter = normalizeDeliverableFilter(filter)
  const omitBody = !includeBody && normalizedFilter.query === undefined
  const projectIndex = buildProjectLookupIndex(c.projects)
  const reportCache = new Map<number, CachedParsedReport>()
  const rawQuery = normalizedFilter.query
  const rawQueryProjectIds = resolveQueryProjectIds(c.projects, rawQuery)
  const hasSqlQueryPreFilter = canPushDeliverableQueryPreFilter(rawQuery, rawQueryProjectIds)
  const sqlQuery = hasSqlQueryPreFilter ? rawQuery : undefined
  const sqlQueryProjectIds = hasSqlQueryPreFilter ? rawQueryProjectIds : undefined
  const sqlKinds =
    normalizedFilter.kinds && normalizedFilter.kinds.size > 0
      ? [...normalizedFilter.kinds]
      : undefined
  const hasSqlPreFilter = Boolean(hasSqlQueryPreFilter || sqlKinds)

  if (filter.reportId !== undefined) {
    if (!Number.isSafeInteger(filter.reportId) || filter.reportId === 0) {
      return []
    }
    if (filter.reportId < 0) {
      if (filter.curated === false) return []
      const artifactId = -filter.reportId - 1_000_000
      if (artifactId <= 0) return []
      const artifactRow = getPlanArtifactById(c.db, artifactId, {
        planId: filter.planId,
        initiator: scopedInitiator,
        excludeHandoff: true,
      })
      if (!artifactRow) return []
      let rows: PlanArtifactWithPlanRecord[] = [artifactRow]
      if (artifactRow.pr) {
        const normPr = normalizePrUrl(artifactRow.pr)
        const prCurated = listPlanArtifactsWithPr(c.db, {
          planId: filter.planId,
          initiator: scopedInitiator,
          excludeHandoff: true,
        }).filter((r) => r.pr && normalizePrUrl(r.pr) === normPr)
        if (prCurated.length > 0) {
          rows = prCurated.some((r) => r.id === artifactRow.id)
            ? prCurated
            : [artifactRow, ...prCurated]
        }
      }
      const curatedViews = mapCuratedArtifactsToViews(c.db, rows)
      const enrichmentRows = loadEnrichmentReportRowsForCurated(c, rows, {
        planId: filter.planId,
        initiator: scopedInitiator,
      })
      const ticketDeliverables =
        enrichmentRows.length > 0
          ? extractDeliverablesFromRows(c, enrichmentRows, projectIndex, reportCache)
          : []
      return combineCuratedAndTicketDeliverables(rows, curatedViews, ticketDeliverables, {
        curatedHidesUntyped: false,
      })
        .filter(
          (d) =>
            d.reportId === filter.reportId &&
            (filter.ticketId === undefined || d.ticketId === filter.ticketId) &&
            matchesDeliverableFilter(d, normalizedFilter),
        )
        .slice(0, effectiveLimit ?? 1)
    }

    if (filter.curated === true) return []
    const targetRow = getDeliverableReportRowById(c.db, filter.reportId, {
      ticketId: filter.ticketId,
      planId: filter.planId,
      initiator: scopedInitiator,
    })
    if (targetRow) {
      const ticketRows = listDeliverableReportRows(c.db, {
        ticketId: targetRow.ticketId,
        planId: filter.planId,
        initiator: scopedInitiator,
      })
      let extracted = extractDeliverablesFromRows(c, ticketRows, projectIndex, reportCache)
      const directMatch = extracted.find((d) => d.reportId === filter.reportId)
      if (directMatch?.pr) {
        const prRows = listDeliverableReportRowsForPrs(c.db, [normalizePrUrl(directMatch.pr)], {
          planId: filter.planId,
          initiator: scopedInitiator,
          excludeTicketIds: [targetRow.ticketId],
        })
        if (prRows.length > 0) {
          const seenIds = new Set<number>(ticketRows.map((r) => r.id))
          const combinedRows = [...ticketRows]
          const siblingTicketIds = new Set<string>()
          for (const r of prRows) {
            if (!seenIds.has(r.id)) {
              seenIds.add(r.id)
              combinedRows.push(r)
            }
            if (r.ticketId !== targetRow.ticketId) {
              siblingTicketIds.add(r.ticketId)
            }
          }
          if (siblingTicketIds.size > 0) {
            for (const r of listDeliverableReportRowsForTickets(c.db, [...siblingTicketIds], {
              planId: filter.planId,
              initiator: scopedInitiator,
            })) {
              if (!seenIds.has(r.id)) {
                seenIds.add(r.id)
                combinedRows.push(r)
              }
            }
          }
          combinedRows.sort((a, b) => b.at - a.at || b.id - a.id)
          extracted = extractDeliverablesFromRows(c, combinedRows, projectIndex, reportCache)
        }
      }
      const isFormalDeliverable = extracted.some((d) => d.reportId === filter.reportId)
      if (filter.curated === false) {
        const refs = listPlanArtifactDedupRefs(c.db, {
          planId: filter.planId,
          initiator: scopedInitiator,
          excludeHandoff: true,
        })
        const curatedReportIds = new Set<number>()
        const curatedPrs = new Set<string>()
        for (const ref of refs) {
          if (typeof ref.sourceReportId === 'number') curatedReportIds.add(ref.sourceReportId)
          if (ref.pr) curatedPrs.add(normalizePrUrl(ref.pr))
        }
        extracted = extracted.filter((d) => {
          if (curatedReportIds.has(d.reportId)) return false
          if (d.pr && curatedPrs.has(normalizePrUrl(d.pr))) return false
          return true
        })
      }
      if (isFormalDeliverable) {
        return extracted
          .filter(
            (d) => d.reportId === filter.reportId && matchesDeliverableFilter(d, normalizedFilter),
          )
          .slice(0, effectiveLimit ?? 1)
      }
    }

    // Fallback: single-report lookup also supports step process reports (including waiting/blocked/failed/dropped
    // and ready handoff/earlier step reports) while enforcing the exact same ticket/plan/initiator scoping.
    const processRow =
      targetRow ??
      getDeliverableReportRowById(c.db, filter.reportId, {
        ticketId: filter.ticketId,
        planId: filter.planId,
        initiator: scopedInitiator,
        includeStepProcessReports: true,
      })
    if (!processRow) return []
    const processTicketRows = listStepProcessReportRowsForTickets(c.db, [processRow.ticketId], {
      planId: filter.planId,
      initiator: scopedInitiator,
    })
    for (const ticket of collectAuthoritativeTicketRows(c, processTicketRows, projectIndex)) {
      const matchedRow = ticket.rows.find((r) => r.id === filter.reportId)
      if (!matchedRow) continue
      const view = buildDeliverableView(
        matchedRow,
        ticket.role,
        ticket.ticketTitle,
        true,
        ticket.meta,
      )
      if (!view) return []
      if (filter.curated === false) {
        const refs = listPlanArtifactDedupRefs(c.db, {
          planId: filter.planId,
          initiator: scopedInitiator,
          excludeHandoff: true,
        })
        if (
          refs.some(
            (ref) =>
              ref.sourceReportId === view.reportId ||
              (Boolean(ref.pr) &&
                Boolean(view.pr) &&
                normalizePrUrl(ref.pr!) === normalizePrUrl(view.pr!)),
          )
        ) {
          return []
        }
      }
      return matchesDeliverableFilter(view, normalizedFilter, true) ? [view] : []
    }
    return []
  }

  if (filter.ticketId !== undefined) {
    if (filter.curated === true) return []
    const reportRows = listDeliverableReportRows(c.db, {
      ticketId: filter.ticketId,
      planId: filter.planId,
      initiator: scopedInitiator,
    })
    const filtered = extractDeliverablesFromRows(
      c,
      reportRows,
      projectIndex,
      reportCache,
      omitBody,
    ).filter((d) => matchesDeliverableFilter(d, normalizedFilter))
    return effectiveLimit !== undefined ? filtered.slice(0, effectiveLimit) : filtered
  }

  if (filter.curated === true) {
    const canPushCuratedLimit =
      effectiveLimit !== undefined && !hasJsDeliverablePostFilter(normalizedFilter)
    let curatedRows = listAllPlanArtifacts(c.db, {
      planId: filter.planId,
      initiator: scopedInitiator,
      excludeHandoff: true,
      ...(canPushCuratedLimit ? { limit: effectiveLimit } : {}),
    })
    if (curatedRows.length === 0) return []

    const buildCuratedFiltered = (rows: PlanArtifactWithPlanRecord[]): DeliverableView[] => {
      const curatedViews = mapCuratedArtifactsToViews(c.db, rows)
      const enrichmentRows = loadEnrichmentReportRowsForCurated(c, rows, {
        planId: filter.planId,
        initiator: scopedInitiator,
      })
      const ticketDeliverables =
        enrichmentRows.length > 0
          ? extractDeliverablesFromRows(c, enrichmentRows, projectIndex, reportCache, omitBody)
          : []
      return combineCuratedAndTicketDeliverables(rows, curatedViews, ticketDeliverables, {
        curatedHidesUntyped: false,
      }).filter((d) => matchesDeliverableFilter(d, normalizedFilter))
    }

    let filtered = buildCuratedFiltered(curatedRows)
    if (
      canPushCuratedLimit &&
      effectiveLimit !== undefined &&
      filtered.length < effectiveLimit &&
      curatedRows.length === effectiveLimit
    ) {
      curatedRows = listAllPlanArtifacts(c.db, {
        planId: filter.planId,
        initiator: scopedInitiator,
        excludeHandoff: true,
      })
      filtered = buildCuratedFiltered(curatedRows)
    }
    return effectiveLimit !== undefined ? filtered.slice(0, effectiveLimit) : filtered
  }

  if (filter.curated === false) {
    const refs = listPlanArtifactDedupRefs(c.db, {
      planId: filter.planId,
      initiator: scopedInitiator,
      excludeHandoff: true,
    })
    const curatedReportIds = new Set<number>()
    const curatedPrs = new Set<string>()
    for (const ref of refs) {
      if (typeof ref.sourceReportId === 'number') curatedReportIds.add(ref.sourceReportId)
      if (ref.pr) curatedPrs.add(normalizePrUrl(ref.pr))
    }
    if (effectiveLimit !== undefined) {
      return deliverablesWithBoundedBatches(
        c,
        normalizedFilter,
        scopedInitiator,
        effectiveLimit,
        {
          mode: 'exclude',
          reportIds: curatedReportIds,
          prs: curatedPrs,
        },
        projectIndex,
        omitBody,
      )
    }
    const reportRows = listDeliverableReportRows(c.db, {
      planId: filter.planId,
      initiator: scopedInitiator,
      query: sqlQuery,
      queryProjectIds: sqlQueryProjectIds,
      kinds: sqlKinds,
    })
    const extracted = hasSqlPreFilter
      ? extractUnboundedPreFilteredDeliverables(c, reportRows, {
          planId: filter.planId,
          initiator: scopedInitiator,
          projectIndex,
          reportCache,
          omitBody,
        })
      : extractDeliverablesFromRows(c, reportRows, projectIndex, reportCache, omitBody)
    return extracted
      .filter((d) => {
        if (curatedReportIds.has(d.reportId)) return false
        if (d.pr && curatedPrs.has(normalizePrUrl(d.pr))) return false
        return true
      })
      .filter((d) => matchesDeliverableFilter(d, normalizedFilter))
  }

  const curatedRows = listAllPlanArtifacts(c.db, {
    planId: filter.planId,
    initiator: scopedInitiator,
    excludeHandoff: true,
  })
  const curatedViews = mapCuratedArtifactsToViews(c.db, curatedRows)

  if (effectiveLimit !== undefined) {
    return deliverablesWithBoundedBatches(
      c,
      normalizedFilter,
      scopedInitiator,
      effectiveLimit,
      {
        mode: 'include',
        rows: curatedRows,
        views: curatedViews,
      },
      projectIndex,
      omitBody,
    )
  }

  const reportRows = listDeliverableReportRows(c.db, {
    planId: filter.planId,
    initiator: scopedInitiator,
    query: sqlQuery,
    queryProjectIds: sqlQueryProjectIds,
    kinds: sqlKinds,
  })
  const ticketDeliverables = hasSqlPreFilter
    ? extractUnboundedPreFilteredDeliverables(c, reportRows, {
        planId: filter.planId,
        initiator: scopedInitiator,
        curatedRows,
        projectIndex,
        reportCache,
        omitBody,
      })
    : extractDeliverablesFromRows(c, reportRows, projectIndex, reportCache, omitBody)
  const items =
    curatedRows.length === 0
      ? ticketDeliverables
      : combineCuratedAndTicketDeliverables(curatedRows, curatedViews, ticketDeliverables, {
          curatedHidesUntyped: false,
        })
  return items.filter((d) => matchesDeliverableFilter(d, normalizedFilter))
}

export function deliverables(
  c: InspectCtx,
  ticketIdOrFilter?: string | DeliverableFilter,
): DeliverableView[] {
  const filter: DeliverableFilter =
    typeof ticketIdOrFilter === 'string'
      ? { ticketId: ticketIdOrFilter }
      : ticketIdOrFilter
        ? ticketIdOrFilter
        : {}
  const scopedInitiator = filter.initiator !== undefined ? filter.initiator.trim() : undefined
  if (scopedInitiator !== undefined && !scopedInitiator) {
    return []
  }
  const rawLimit =
    typeof filter.limit === 'number' && Number.isFinite(filter.limit) && filter.limit > 0
      ? Math.floor(filter.limit)
      : undefined
  if (rawLimit === 0) return []
  const includeBody = filter.includeBody !== false
  return projectDeliverableViews(
    deliverablesCore(c, filter, scopedInitiator, rawLimit, includeBody),
    includeBody,
  )
}

export function deliverablesForTickets(
  c: InspectCtx,
  ticketIds: string[],
  opts?: { includeBody?: boolean },
): DeliverableView[] {
  const includeBody = opts?.includeBody !== false
  return extractDeliverablesFromRows(
    c,
    listDeliverableReportRowsForTickets(c.db, ticketIds, { includeBody }),
    undefined,
    undefined,
    !includeBody,
  )
}

export interface DeliverableCountItem {
  reportId: number
  ticketId: string
  at: number
  kind?: DeliverableViewKind
  pr?: string
  hasBody?: boolean
  metaKey?: string
  bodyDigest?: string
  contentKey?: string
}

function deliverableCountContentKey(item: DeliverableCountItem): string {
  if (item.contentKey !== undefined) return item.contentKey
  const bodyKey = item.bodyDigest ?? (item.hasBody ? '__has_body__' : '')
  return `${item.metaKey ?? ''}|${bodyKey}`
}

function resolveCollidingDeliverableCountBodyDigests(
  items: readonly DeliverableCountItem[],
  db: InspectCtx['db'],
): void {
  const groups = new Map<string, DeliverableCountItem[]>()
  for (const item of items) {
    if (item.pr || !item.hasBody || item.contentKey !== undefined || !item.metaKey) continue
    let list = groups.get(item.metaKey)
    if (!list) {
      list = []
      groups.set(item.metaKey, list)
    }
    list.push(item)
  }

  const unresolved: DeliverableCountItem[] = []
  for (const group of groups.values()) {
    if (group.length < 2) continue
    for (const item of group) {
      if (item.bodyDigest !== undefined || item.reportId <= 0) continue
      unresolved.push(item)
    }
  }
  if (unresolved.length === 0) return

  const reportsById = getReportsStatusAndDataByIds(
    db,
    unresolved.map((item) => item.reportId),
  )
  for (const item of unresolved) {
    const raw = reportsById.get(item.reportId)
    let digest = ''
    if (raw) {
      try {
        const parsed = JSON.parse(raw.data) as Report
        const delivBody =
          typeof parsed.deliverable?.body === 'string' && parsed.deliverable.body.trim()
            ? parsed.deliverable.body.trim()
            : undefined
        if (delivBody) digest = hashDeliverableBody(delivBody)
      } catch {
        // ignore malformed JSON
      }
    }
    item.bodyDigest = digest
  }
}

function parseDeliverableCountItem(row: DeliverableCountReportRow): DeliverableCountItem | null {
  let parsed: Report
  try {
    parsed = JSON.parse(row.data) as Report
  } catch {
    return null
  }
  const fields = parseDeliverableFields(parsed, false, true)
  if (!fields) return null
  return {
    reportId: row.id,
    ticketId: row.ticketId,
    at: row.at,
    ...(fields.kind ? { kind: fields.kind } : {}),
    ...(fields.pr ? { pr: fields.pr } : {}),
    ...(!fields.pr
      ? {
          hasBody: fields.hasBody,
          metaKey: `${row.ticketId}|${fields.title ?? ''}|${fields.links.join(',')}|${fields.files.join(',')}`,
          ...(fields.bodyDigest !== undefined ? { bodyDigest: fields.bodyDigest } : {}),
        }
      : {}),
  }
}

export function extractDeliverableCountItemsByTicket(
  rows: readonly DeliverableCountReportRow[],
  opts?: { db?: InspectCtx['db'] },
): Map<string, DeliverableCountItem[]> {
  const byTicket = new Map<string, DeliverableCountReportRow[]>()
  for (const row of rows) {
    let list = byTicket.get(row.ticketId)
    if (!list) {
      list = []
      byTicket.set(row.ticketId, list)
    }
    list.push(row)
  }

  const out = new Map<string, DeliverableCountItem[]>()
  const allItems: DeliverableCountItem[] = []
  for (const [ticketId, ticketRows] of byTicket) {
    const hasRole = ticketRows[0].hasRole
    const longLived = ticketRows[0].longLived

    const seenAssignment = new Set<string>()
    const authoritativeRows: DeliverableCountReportRow[] = []
    for (const row of ticketRows) {
      if (hasRole && row.origin === 'worker') continue
      if (seenAssignment.has(row.assignmentId)) continue
      seenAssignment.add(row.assignmentId)
      authoritativeRows.push(row)
    }

    const items: DeliverableCountItem[] = []
    if (longLived) {
      for (const row of authoritativeRows) {
        const parsed = parseDeliverableCountItem(row)
        if (parsed) items.push(parsed)
      }
    } else {
      for (let i = 0; i < authoritativeRows.length; i++) {
        const picked = parseDeliverableCountItem(authoritativeRows[i])
        if (!picked) continue
        if (!picked.pr) {
          for (let j = i + 1; j < authoritativeRows.length; j++) {
            try {
              const earlier = JSON.parse(authoritativeRows[j].data) as Report
              if (typeof earlier.pr === 'string' && earlier.pr.trim()) {
                picked.pr = earlier.pr.trim()
                picked.kind ??= 'pr'
                delete picked.hasBody
                delete picked.metaKey
                delete picked.bodyDigest
                delete picked.contentKey
                break
              }
            } catch {}
          }
        }
        items.push(picked)
        break
      }
    }
    if (items.length > 0) {
      out.set(ticketId, items)
      for (const item of items) allItems.push(item)
    }
  }
  if (opts?.db && allItems.length > 1) {
    resolveCollidingDeliverableCountBodyDigests(allItems, opts.db)
  }
  return out
}

export function countPlanExecutionArtifactsFromBatch(
  curatedRows: readonly PlanArtifactCountRow[],
  execTicketIds: readonly string[],
  ticketItemsByTicket: ReadonlyMap<string, readonly DeliverableCountItem[]>,
  opts?: { db?: InspectCtx['db'] },
): number {
  const collected: DeliverableCountItem[] = []
  const seenTickets = new Set<string>()
  for (const ticketId of execTicketIds) {
    if (!ticketId || seenTickets.has(ticketId)) continue
    seenTickets.add(ticketId)
    const items = ticketItemsByTicket.get(ticketId)
    if (items) {
      for (const item of items) collected.push(item)
    }
  }
  collected.sort((a, b) => b.at - a.at || b.reportId - a.reportId)
  if (opts?.db && collected.length > 1) {
    resolveCollidingDeliverableCountBodyDigests(collected, opts.db)
  }

  const dedupedTicketItems: DeliverableCountItem[] = []
  const seenTicketPr = new Set<string>()
  const seenTicketContent = new Set<string>()
  for (const item of collected) {
    if (item.pr) {
      const key = normalizePrUrl(item.pr)
      if (!seenTicketPr.has(key)) {
        seenTicketPr.add(key)
        dedupedTicketItems.push(item)
      }
    } else {
      const contentKey = deliverableCountContentKey(item)
      if (!seenTicketContent.has(contentKey)) {
        seenTicketContent.add(contentKey)
        dedupedTicketItems.push(item)
      }
    }
  }

  const curatedReportIds = new Set<number>()
  const curatedPrs = new Set<string>()
  let curatedWithoutPrCount = 0
  for (const row of curatedRows) {
    if (typeof row.sourceReportId === 'number') {
      curatedReportIds.add(row.sourceReportId)
    }
    if (row.pr) {
      curatedPrs.add(normalizePrUrl(row.pr))
    } else {
      curatedWithoutPrCount++
    }
  }

  let remainingCount = 0
  const hasCurated = curatedRows.length > 0
  for (const d of dedupedTicketItems) {
    if (curatedReportIds.has(d.reportId)) continue
    if (d.pr && curatedPrs.has(normalizePrUrl(d.pr))) continue
    if (hasCurated && !(Boolean(d.pr) || d.kind === 'document' || d.kind === 'report')) continue
    remainingCount++
  }

  return curatedPrs.size + curatedWithoutPrCount + remainingCount
}

export function stepReportsForTickets(
  c: InspectCtx,
  ticketIds: string[],
  opts?: { excludeReportIds?: Set<number>; excludePrUrls?: Set<string>; includeBody?: boolean },
): DeliverableView[] {
  const includeBody = opts?.includeBody !== false
  const excludeReportIds = opts?.excludeReportIds?.size ? [...opts.excludeReportIds] : undefined
  const collected: DeliverableView[] = []
  for (const ticket of collectAuthoritativeTicketRows(
    c,
    listStepProcessReportRowsForTickets(c.db, ticketIds, {
      excludeReportIds,
      includeBody,
    }),
  )) {
    for (const row of ticket.rows) {
      if (opts?.excludeReportIds?.has(row.id)) continue
      const view = buildDeliverableView(
        row,
        ticket.role,
        ticket.ticketTitle,
        true,
        ticket.meta,
        !includeBody,
      )
      if (!view) continue
      if (view.pr && opts?.excludePrUrls?.has(normalizePrUrl(view.pr))) continue
      collected.push(view)
    }
  }
  collected.sort((a, b) => b.at - a.at || b.reportId - a.reportId)
  return projectDeliverableViews(collected, includeBody)
}

export function fallbackTitle(rawText: string, shortName: string, ticketId: string): string {
  const line = rawText
    .replace(/@[\w-]+/g, '')
    .replace(/https?:\/\/\S+/g, '')
    .split(/\r?\n/)
    .map((l) => l.replace(/^[#>*-\s]+/, '').trim())
    .find((l) => l.length > 0)
  if (line) {
    return line.length > 48 ? `${line.slice(0, 47).trimEnd()}…` : line
  }
  if (shortName && shortName.toLowerCase() !== ticketId.toLowerCase()) {
    const words = shortName.replace(/[-_]+/g, ' ').trim()
    return words ? words[0].toUpperCase() + words.slice(1) : shortName
  }
  return shortName || ticketId
}

function repoScopeFromUrl(url?: string): string | undefined {
  if (!url) return undefined
  const m = /^https?:\/\/[^/]+\/([^/]+\/[^/]+)\//.exec(url)
  return m?.[1]
}

export function decisions(c: InspectCtx): DecisionView[] {
  return listAllDecisionRows(c.db).map((r) => ({
    ...r,
    candidate: r.candidate as Candidate,
  }))
}
