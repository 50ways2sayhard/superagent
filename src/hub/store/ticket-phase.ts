// Read-only Ticket phase, dependency, and pending-question queries via `repos/*` (zero direct SQL).
// Lives in `store/` so `engine/`, `inspect/`, `plans.ts`, and `orchestration.ts` all depend
// strictly downward without forming cycles.
import type { Report } from '../../protocol/assignment.ts'
import type { Db } from './db.ts'
import {
  getLatestAssignmentSummary,
  getLatestReportForAssignment,
  getReportStatusAndData,
  getReportsStatusAndDataByIds,
  hasAssignmentWithStatus,
  listActiveAssignmentStatusSets,
  listLatestAssignmentSummariesByTicket,
  listLatestReportsByAssignments,
  type LatestAssignmentSummary,
} from '../repos/assignments.ts'
import {
  getPendingProposalForSourceTicket,
  listPendingProposalsBySourceTicket,
} from '../repos/control-proposals.ts'
import { hasPendingRoleCardEffect, listPendingRoleCardTicketIds } from '../repos/effects.ts'
import { getState, hasState, listStateByPrefixes } from '../repos/kv.ts'
import {
  getLatestPendingQuestionForTicket,
  hasPendingQuestionForTicketRow,
  listLatestPendingQuestionsByTicket,
} from '../repos/questions.ts'
import {
  getTicketPlacementRaw,
  isTicketLongLived,
  listBlockedByTicket,
  listTicketDependencies as listTicketDependenciesRepo,
  listTicketDependencyGraph,
  listTicketPhaseMetaByIds,
  listUnmetTicketDependencies,
} from '../repos/tickets.ts'
import { hasQueuedHandbackTrigger, listQueuedHandbackTicketIds } from '../repos/triggers.ts'
import { getReviewCycleState, type ReviewCycle } from './ticket-flags.ts'

export type Phase =
  | 'person/review'
  | 'person/blocked'
  | 'person/failed'
  | 'person/answer'
  | 'working/queued'
  | 'idle'
  | 'working'
  | 'ended'
  | 'archived'

const backlogKey = (ticketId: string) => `ticket_backlog:${ticketId}`

export function getTicketDependencies(db: Db, ticketId: string): string[] {
  return listTicketDependenciesRepo(db, ticketId)
}

export function getBlockedTickets(db: Db, ticketId: string): string[] {
  return listBlockedByTicket(db, ticketId)
}

export function isTicketBacklog(db: Db, ticketId: string): boolean {
  return hasState(db, backlogKey(ticketId))
}

export function getUnmetDependencies(db: Db, ticketId: string): string[] {
  return listUnmetTicketDependencies(db, ticketId)
}

export function hasUnmetDependencies(db: Db, ticketId: string): boolean {
  return getUnmetDependencies(db, ticketId).length > 0
}

export function hasPendingQuestionForTicket(db: Db, ticketId: string): boolean {
  return hasPendingQuestionForTicketRow(db, ticketId)
}

export function pendingQuestionForTicket(
  db: Db,
  ticketId: string,
): { id: string; title?: string; firstPrompt: string } | undefined {
  const row = getLatestPendingQuestionForTicket(db, ticketId)
  if (!row) return undefined
  return {
    id: row.id,
    ...(row.title ? { title: row.title } : {}),
    firstPrompt: row.questions[0]?.prompt ?? '',
  }
}

function reportPhaseFromFlags(
  longLived: boolean,
  rep: { status: string; data: string },
): Phase | null {
  if (rep.status === 'ready') return longLived ? 'idle' : 'person/review'
  if (rep.status === 'blocked') return 'person/blocked'
  if (rep.status === 'failed') return 'person/failed'
  if (rep.status === 'waiting')
    return (JSON.parse(rep.data) as Report).later ? 'idle' : 'person/answer'
  return null
}

function reportPhase(
  db: Db,
  ticketId: string,
  rep: { status: string; data: string },
): Phase | null {
  if (rep.status === 'ready') return isTicketLongLived(db, ticketId) ? 'idle' : 'person/review'
  return reportPhaseFromFlags(false, rep)
}

const ACTIVE_REVIEW_CYCLE_STATUSES = new Set<string>([
  'reviewing',
  'verdict_given',
  'reworking',
  'wrapping_up',
])

export const PHASE_STATE_PREFIXES = [
  'review_cycle:',
  'ticket_stopped:',
  'role_session_active:',
  'role_final_report:',
  'role_session_failed:',
  'ticket_backlog:',
] as const

export interface PhasePlacement {
  role?: string
  roleUnplaced?: string
}

export interface PhaseTicketInput {
  id: string
  ended: string | null
  archived: string | null
  placement?: string | PhasePlacement | null
  longLived?: boolean
}

export interface BulkPhasePreload {
  state: Map<string, string>
  pendingRoleCardTickets: Set<string>
  latestAssignments: Map<string, LatestAssignmentSummary>
  activeAssignments: { running: Set<string>; pending: Set<string> }
  queuedHandbackTickets: Set<string>
  pendingProposals: Map<string, { id: string; summary: string }>
  pendingQuestions: Map<string, { id: string; title?: string; firstPrompt: string }>
  unmetDeps: Map<string, string[]>
  finalReports: Map<number, { status: string; data: string }>
  latestReportsByAssignment: Map<string, { status: string; data: string }>
  fallbackTicketMeta: Map<string, { placement: string | null; longLived: boolean }>
}

function parsePhasePlacement(
  raw: string | PhasePlacement | null | undefined,
): PhasePlacement | undefined {
  if (!raw) return undefined
  if (typeof raw === 'object') return raw
  try {
    return JSON.parse(raw) as PhasePlacement
  } catch {
    return undefined
  }
}

function parseReviewCycleStatus(raw: string | undefined): ReviewCycle['status'] | undefined {
  if (raw === undefined) return undefined
  try {
    return (JSON.parse(raw) as ReviewCycle)?.status
  } catch {
    return undefined
  }
}

function resolveRowPlacement(
  row: PhaseTicketInput,
  fallbackMeta: Map<string, { placement: string | null; longLived: boolean }>,
): PhasePlacement | undefined {
  if (row.placement !== undefined) return parsePhasePlacement(row.placement)
  return parsePhasePlacement(fallbackMeta.get(row.id)?.placement)
}

function resolveRowLongLived(
  row: PhaseTicketInput,
  fallbackMeta: Map<string, { placement: string | null; longLived: boolean }>,
): boolean {
  if (row.longLived !== undefined) return row.longLived
  return fallbackMeta.get(row.id)?.longLived ?? false
}

export function loadBulkPhasePreload(
  c: { db: Db; now: () => number },
  rows: readonly PhaseTicketInput[],
  shared?: {
    state?: Map<string, string>
    latestAssignments?: Map<string, LatestAssignmentSummary>
    unmetDeps?: Map<string, string[]>
    pendingRoleCardTickets?: Set<string>
    pendingProposals?: Map<string, { id: string; summary: string }>
    phaseOnly?: boolean
  },
): BulkPhasePreload {
  const liveRows = rows.filter((r) => !r.archived && !r.ended)
  if (liveRows.length === 0) {
    return {
      state: shared?.state ?? new Map(),
      pendingRoleCardTickets: shared?.pendingRoleCardTickets ?? new Set(),
      latestAssignments: shared?.latestAssignments ?? new Map(),
      activeAssignments: { running: new Set(), pending: new Set() },
      queuedHandbackTickets: new Set(),
      pendingProposals: shared?.pendingProposals ?? new Map(),
      pendingQuestions: new Map(),
      unmetDeps: shared?.unmetDeps ?? new Map(),
      finalReports: new Map(),
      latestReportsByAssignment: new Map(),
      fallbackTicketMeta: new Map(),
    }
  }

  const liveIds = liveRows.map((r) => r.id)
  const state = shared?.state ?? listStateByPrefixes(c.db, PHASE_STATE_PREFIXES)
  const pendingRoleCardTickets =
    shared?.pendingRoleCardTickets ?? listPendingRoleCardTicketIds(c.db)
  const latestAssignments =
    shared?.latestAssignments ?? listLatestAssignmentSummariesByTicket(c.db, liveIds)
  const activeAssignments = listActiveAssignmentStatusSets(
    c.db,
    shared?.phaseOnly ? liveIds : undefined,
  )

  const missingMetaIds: string[] = []
  for (const r of liveRows) {
    if (r.placement === undefined || r.longLived === undefined) {
      missingMetaIds.push(r.id)
    }
  }
  const fallbackTicketMeta =
    missingMetaIds.length > 0 ? listTicketPhaseMetaByIds(c.db, missingMetaIds) : new Map()

  const finalReportIds: number[] = []
  const nonRoleAssignmentIds: string[] = []
  let hasRoleLiveRows = false
  let needsUnmetDeps = false
  for (const r of liveRows) {
    const placement = resolveRowPlacement(r, fallbackTicketMeta)
    const a = latestAssignments.get(r.id)
    if (!a && !state.has(backlogKey(r.id))) {
      needsUnmetDeps = true
    }
    if (placement?.role) {
      hasRoleLiveRows = true
      const finalVal = state.get(`role_final_report:${r.id}`)
      if (finalVal !== undefined) {
        const num = Number(finalVal)
        if (Number.isFinite(num)) finalReportIds.push(num)
      }
    } else if (
      a &&
      !activeAssignments.running.has(r.id) &&
      !activeAssignments.pending.has(r.id) &&
      !state.has(`ticket_stopped:${r.id}`) &&
      a.endedReason !== 'unplaced'
    ) {
      nonRoleAssignmentIds.push(a.id)
    }
  }

  const loadRoleSignals = !shared?.phaseOnly || hasRoleLiveRows
  const queuedHandbackTickets = loadRoleSignals
    ? listQueuedHandbackTicketIds(c.db)
    : new Set<string>()
  const pendingProposals =
    shared?.pendingProposals ??
    (loadRoleSignals
      ? listPendingProposalsBySourceTicket(c.db, c.now())
      : new Map<string, { id: string; summary: string }>())
  const pendingQuestions = new Map<string, { id: string; title?: string; firstPrompt: string }>()
  if (loadRoleSignals) {
    const rawQuestions = listLatestPendingQuestionsByTicket(c.db)
    for (const [ticketId, q] of rawQuestions) {
      pendingQuestions.set(ticketId, {
        id: q.id,
        ...(q.title ? { title: q.title } : {}),
        firstPrompt: q.questions[0]?.prompt ?? '',
      })
    }
  }
  const unmetDeps =
    shared?.unmetDeps ??
    (!shared?.phaseOnly || needsUnmetDeps ? listTicketDependencyGraph(c.db).unmet : new Map())

  const finalReports =
    finalReportIds.length > 0 ? getReportsStatusAndDataByIds(c.db, finalReportIds) : new Map()
  const latestReportsByAssignment =
    nonRoleAssignmentIds.length > 0
      ? listLatestReportsByAssignments(c.db, nonRoleAssignmentIds)
      : new Map()

  return {
    state,
    pendingRoleCardTickets,
    latestAssignments,
    activeAssignments,
    queuedHandbackTickets,
    pendingProposals,
    pendingQuestions,
    unmetDeps,
    finalReports,
    latestReportsByAssignment,
    fallbackTicketMeta,
  }
}

function derivePhaseFromPreload(row: PhaseTicketInput, data: BulkPhasePreload): Phase {
  if (row.archived) return 'archived'
  if (row.ended) return 'ended'
  const ticketId = row.id
  if (data.pendingRoleCardTickets.has(ticketId)) {
    return 'working'
  }
  const cycleStatus = parseReviewCycleStatus(data.state.get(`review_cycle:${ticketId}`))
  if (cycleStatus && ACTIVE_REVIEW_CYCLE_STATUSES.has(cycleStatus)) return 'working'
  const a = data.latestAssignments.get(ticketId)
  if (a?.role === 'review' && a.status === 'running') return 'working'
  if (data.activeAssignments.running.has(ticketId)) return 'working'
  if (data.activeAssignments.pending.has(ticketId)) return 'working/queued'
  if (data.state.has(`ticket_stopped:${ticketId}`)) return 'person/answer'
  if (a?.endedReason === 'unplaced') return a.role === 'review' ? 'person/review' : 'person/answer'
  const placement = resolveRowPlacement(row, data.fallbackTicketMeta)
  if (placement?.roleUnplaced && (!a || a.status === 'ended')) return 'person/answer'
  const longLived = resolveRowLongLived(row, data.fallbackTicketMeta)
  if (placement?.role) {
    if (data.state.has(`role_session_active:${ticketId}`)) {
      return 'working'
    }
    if (data.queuedHandbackTickets.has(ticketId)) {
      return 'working'
    }
    if (data.pendingProposals.has(ticketId)) {
      return 'person/review'
    }
    if (data.pendingQuestions.has(ticketId)) {
      return 'person/answer'
    }
    const finalVal = data.state.get(`role_final_report:${ticketId}`)
    if (finalVal !== undefined) {
      const rep = data.finalReports.get(Number(finalVal))
      const p = rep && reportPhaseFromFlags(longLived, rep)
      if (p) return p
    }
    if (data.state.has(`role_session_failed:${ticketId}`)) {
      return 'person/failed'
    }
    if (
      !a &&
      (data.state.has(backlogKey(ticketId)) || (data.unmetDeps.get(ticketId)?.length ?? 0) > 0)
    ) {
      return 'idle'
    }
    return a?.status === 'ended' ? 'idle' : 'working/queued'
  }
  const latest = a ? data.latestReportsByAssignment.get(a.id) : undefined
  const p = latest && reportPhaseFromFlags(longLived, latest)
  if (p) return p
  if (
    !a &&
    (data.state.has(backlogKey(ticketId)) || (data.unmetDeps.get(ticketId)?.length ?? 0) > 0)
  )
    return 'idle'
  if (!a || a.status === 'pending') return 'working/queued'
  if (a.status === 'ended') return 'idle'
  return 'working'
}

export function phasesOf(
  c: { db: Db; now: () => number },
  rows: readonly PhaseTicketInput[],
  preloaded?: BulkPhasePreload,
): Map<string, Phase> {
  const out = new Map<string, Phase>()
  if (rows.length === 0) return out
  const data = preloaded ?? loadBulkPhasePreload(c, rows)
  for (const row of rows) {
    out.set(row.id, derivePhaseFromPreload(row, data))
  }
  return out
}

// §7.1, first match wins.
export function phaseOf(
  c: { db: Db; now: () => number },
  ticketId: string,
  ended: string | null,
  archived: string | null = null,
): Phase {
  if (archived) return 'archived'
  if (ended) return 'ended'
  if (hasPendingRoleCardEffect(c.db, ticketId)) {
    return 'working'
  }
  const cycleStatus = getReviewCycleState(c.db, ticketId)?.status
  if (
    cycleStatus &&
    ['reviewing', 'verdict_given', 'reworking', 'wrapping_up'].includes(cycleStatus)
  )
    return 'working'
  const a = getLatestAssignmentSummary(c.db, ticketId)
  if (a?.role === 'review' && a.status === 'running') return 'working'
  if (hasAssignmentWithStatus(c.db, ticketId, 'running')) return 'working'
  if (hasAssignmentWithStatus(c.db, ticketId, 'pending')) return 'working/queued'
  if (hasState(c.db, `ticket_stopped:${ticketId}`)) return 'person/answer'
  if (a?.endedReason === 'unplaced') return a.role === 'review' ? 'person/review' : 'person/answer'
  const placement =
    getTicketPlacementRaw<{ role?: string; roleUnplaced?: string }>(c.db, ticketId) ?? undefined
  if (placement?.roleUnplaced && (!a || a.status === 'ended')) return 'person/answer'
  if (placement?.role) {
    if (hasState(c.db, `role_session_active:${ticketId}`)) {
      return 'working'
    }
    if (hasQueuedHandbackTrigger(c.db, ticketId)) {
      return 'working'
    }
    if (getPendingProposalForSourceTicket(c.db, ticketId, c.now())) {
      return 'person/review'
    }
    if (pendingQuestionForTicket(c.db, ticketId)) {
      return 'person/answer'
    }
    const finalVal = getState(c.db, `role_final_report:${ticketId}`)
    if (finalVal !== undefined) {
      const rep = getReportStatusAndData(c.db, Number(finalVal))
      const p = rep && reportPhase(c.db, ticketId, rep)
      if (p) return p
    }
    if (hasState(c.db, `role_session_failed:${ticketId}`)) {
      return 'person/failed'
    }
    if (!a && (isTicketBacklog(c.db, ticketId) || hasUnmetDependencies(c.db, ticketId))) {
      return 'idle'
    }
    return a?.status === 'ended' ? 'idle' : 'working/queued'
  }
  const latest = a ? getLatestReportForAssignment(c.db, a.id) : undefined
  const p = latest && reportPhase(c.db, ticketId, latest)
  if (p) return p
  if (!a && (isTicketBacklog(c.db, ticketId) || hasUnmetDependencies(c.db, ticketId))) return 'idle'
  if (!a || a.status === 'pending') return 'working/queued'
  if (a.status === 'ended') return 'idle'
  return 'working'
}
