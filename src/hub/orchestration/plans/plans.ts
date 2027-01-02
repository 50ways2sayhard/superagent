// Plan Mode core domain logic: SQLite CRUD, materialized INTEGER status transitions,
// DAG-validated structured steps (`plan_step` + `plan_step_dep`), atomic ticket expansion
// (`auto` / `backlog`), aggregated detail views, context injection, and Markdown export.
import { createHash, randomUUID } from 'node:crypto'
import {
  closeSync,
  constants as fsConstants,
  fstatSync,
  lstatSync,
  mkdirSync,
  openSync,
  realpathSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { realpath, stat } from 'node:fs/promises'
import { basename, resolve, sep } from 'node:path'
import { expandHome } from '../../../config/path.ts'
import type { ContextItem, DeliverableKind, Report } from '../../../protocol/assignment.ts'
import { diffTargetDedupeKey, type GitDiffTarget } from '../../../protocol/git-diff.ts'
import { verifyGitDiffTargets } from '../../shared/git-diff.ts'
import { isPathInside } from '../../shared/path-guard.ts'
import type {
  HookRunView,
  PlanTargetRecord,
  ResolvedPlanHookView,
} from '../../../protocol/hooks.ts'
import { PLAN_UPDATE_CHANGE_KINDS, type PlanUpdateChangeKind } from '../../../protocol/plans.ts'
import { tx, type Db } from '../../store/db.ts'
import {
  findActiveAssignmentId,
  getReportWithTicketPlan,
  listDeliverableCountReportRowsForTickets,
  listLatestNonProgressReportsForTickets,
  type ReportSummaryRow,
} from '../../repos/assignments.ts'
import {
  hasPendingPlanCardEffect,
  hasPendingRoleCardEffect,
  insertEffect,
  listPendingPlanCardPlanIds,
} from '../../repos/effects.ts'
import {
  getPlanEarliestExecJournalAt,
  getPlanLatestCompletedJournalAt,
  listPlanTimelineJournal,
} from '../../repos/journal.ts'
import {
  deleteState,
  getStatesByKeys,
  hasState,
  listStateByPrefixes,
  setState,
} from '../../repos/kv.ts'
import {
  backfillPlanProjectIdsRows,
  bindPlanStepTicket,
  countPlanSteps,
  deletePlanArtifact,
  deletePlanRow,
  findPlanIdById,
  findPlanIdBySlug,
  getPlanById,
  insertPlan,
  insertPlanActivity,
  listPlanActivityAfter,
  listPlanArtifactCountRowsForPlans,
  listPlanArtifacts,
  listPlanStepRolesAndTickets,
  listPlanStepRolesAndTicketsForPlans,
  listPlanStepsWithDeps,
  listPlanSummaryRows,
  markPlanExecutingAfterApproval,
  planSlugExists,
  renamePlanOrchestratorRoleRows,
  renamePlanProjectRows,
  replacePlanStepsAndDeps,
  setPlanArchiveState,
  setPlanPendingReapproval,
  submitPlanDraftRow,
  touchPlanUpdatedAt,
  updatePlanCompletion,
  updatePlanDraftReplace,
  updatePlanFull,
  updatePlanMetaAndBodyRow,
  updatePlanStatus,
  upsertPlanArtifact,
  type PlanArtifactCountRow,
  type PlanArtifactKind,
  type PlanArtifactRecord,
  type PlanRecord,
  type PlanStepRecord,
  type PlanSummaryRow,
} from '../../repos/plans.ts'
import {
  addSubscription,
  getPlanExecutionTicketCounts,
  getPlanModeTicketLifecycle,
  getTicketChannel,
  getTicketLifecycle,
  getTicketScopeRow,
  hasActiveUnstoppedPlanExecutionTicket,
  insertTicket,
  insertTicketDependenciesIgnore,
  insertTicketInput,
  listPlanTickets,
  listPlanTicketsForPlans,
  listTicketSubscriptionThreads,
  ticketExists,
  unlinkTicketsFromPlan,
} from '../../repos/tickets.ts'
import { bindPlanExternalChannel, bindPlanThread } from '../../store/plan-state.ts'
import { loadBulkPhasePreload, PHASE_STATE_PREFIXES } from '../../store/ticket-phase.ts'
import { enqueuePlanExternalReply } from './external-channel.ts'
import { activeSnoozeMap, activeSnoozeUntil, clearSnoozeInTx } from '../../services/snooze.ts'
import {
  enqueuePlanHooksInTx,
  listPlanHookRuns,
  resolveEffectivePlanHooks,
} from '../../services/hooks.ts'
import { getPlanHookVars, listPlanTargets } from '../../repos/hooks.ts'
import { endTicket, notePhase, type Ctx, type TicketPlacement } from '../../engine/context.ts'
import { journal } from '../../store/journal.ts'
import { archivePlanMemoriesInTx } from '../../services/memory.ts'
import {
  dismissPendingAgentQuestionsForPlanInTx,
  dismissPendingHumanQuestionsForPlanInTx,
  hasPendingQuestionForTicket,
} from '../questions.ts'
import {
  isTicketBacklog,
  saveDeferredStart,
  setTicketBacklog,
  tryStartDeferredTicket,
} from '../../engine/dependencies.ts'
import { stopTicket } from '../../engine/assignments.ts'
import {
  findRoleByRef,
  isPortable,
  type ProjectConfig,
  type RoleConfig,
} from '../../../config/defaults.ts'
import { findProjectByRef, projectWorkspaceOf } from '../../shared/projects.ts'
import {
  isPlanStatus,
  PLAN_STATUS_CODE,
  planStatusFromCode,
  planStatusToCode,
  type PlanStatus,
  type PlanStatusCode,
} from '../../shared/plan-status.ts'
import {
  combineCuratedAndTicketDeliverables,
  countPlanExecutionArtifactsFromBatch,
  deliverablesForTickets,
  extractDeliverableCountItemsByTicket,
  normalizePrUrl,
  phaseOf,
  phasesOf,
  planArtifactToDeliverableView,
  projectDeliverableViews,
  stepReportsForTickets,
  ticketsByIds,
  type DeliverableCountItem,
  type DeliverableView,
  type Phase,
  type TicketView,
} from '../../inspect/views.ts'
import {
  appendConversation,
  planConversationScope,
  readConversationPage,
  type PlanCardPayload,
  type PlanChangeReceiptPayload,
  type PlanNoticePayload,
} from '../../store/conversation.ts'

export {
  isPlanStatus,
  PLAN_STATUS_CODE,
  planStatusFromCode,
  planStatusToCode,
  type PlanStatus,
  type PlanStatusCode,
}

export interface PlanStepInput {
  stepKey: string
  title: string
  description?: string
  role?: string | null
  dependsOn?: string[]
}

export interface PlanStepView {
  id: number
  stepKey: string
  order: number
  title: string
  description: string
  role?: string
  dependsOn: string[]
  ticketId?: string
  ticketPhase?: Phase
  ticketTitle?: string
}

export interface PlanSummaryView {
  id: number
  sessionId: string
  sessionActive: boolean
  slug: string
  title: string
  summary: string
  status: PlanStatus
  projectId?: string
  project?: string
  authorRole?: string
  orchestratorRoleId?: string
  orchestratorRole?: string
  pendingReapprovalReason?: string
  planningTicketId?: string
  initiator: string
  version: number
  syncToProjectFile: boolean
  stepCount: number
  expandedStepCount: number
  completedTaskCount: number
  totalTaskCount: number
  backlogTaskCount: number
  needsAttentionCount: number
  artifactCount: number
  roles: string[]
  createdAt: number
  updatedAt: number
  archivedAt?: number
  snoozedUntil?: number
}

export interface PlanRoleSummary {
  role: string
  isAuthor: boolean
  isExecutor: boolean
  tasks: { ticketId: string; title: string; phase: Phase; stepKey?: string }[]
}

export interface PlanTimelineEntry {
  seq: number
  at: number
  kind: string
  ticketId?: string
  data: Record<string, unknown>
}

export interface PlanDetailView extends PlanSummaryView {
  bodyMarkdown: string
  completionSummary?: string
  completedAt?: number
  durationMs?: number
  steps: PlanStepView[]
  tasks: TicketView[]
  artifacts: DeliverableView[]
  stepReports: DeliverableView[]
  diffTargets?: GitDiffTarget[]
  roleDetails: PlanRoleSummary[]
  timeline: PlanTimelineEntry[]
  hooks?: ResolvedPlanHookView[]
  hookRuns?: HookRunView[]
  targets?: PlanTargetRecord[]
  hookVars?: Record<string, string>
}

export interface PlanExportResult {
  planId: number
  slug: string
  markdown: string
  suggestedFilename: string
  writtenPath?: string
}

export interface PlanExecuteResult {
  plan: PlanDetailView
  createdTicketIds: string[]
  startedTicketIds: string[]
  backlogTicketIds: string[]
}

const SLUG_RE = /^[a-z0-9][a-z0-9_-]{0,63}$/

export function resolvePlanId(db: Db, ref: number | string): number | undefined {
  if (typeof ref === 'number' && Number.isInteger(ref) && ref > 0) {
    return findPlanIdById(db, ref)
  }
  const s = String(ref ?? '').trim()
  if (!s) return undefined
  if (/^\d+$/.test(s)) {
    const id = Number(s)
    const found = findPlanIdById(db, id)
    if (found) return found
  }
  const cleanSlug = s.toLowerCase().startsWith('@plan:') ? s.slice(6).trim() : s
  return findPlanIdBySlug(db, cleanSlug)
}

export function slugifyText(raw: string): string {
  const ascii = raw
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .replace(/-{2,}/g, '-')
    .slice(0, 56)
  return ascii && SLUG_RE.test(ascii) ? ascii : 'plan'
}

export function generatePlanSlug(db: Db, preferredOrTitle: string, excludePlanId?: number): string {
  const base = slugifyText(preferredOrTitle)
  const exists = (candidate: string) => planSlugExists(db, candidate, excludePlanId)
  if (!exists(base)) return base
  for (let i = 2; i < 1000; i++) {
    const candidate = `${base.slice(0, 58)}-${i}`
    if (!exists(candidate)) return candidate
  }
  return `plan-${randomUUID().slice(0, 8)}`
}

export interface ValidatedPlanStep {
  stepKey: string
  title: string
  description: string
  role?: string
  dependsOn: string[]
}

export function validatePlanSteps(
  rawSteps: PlanStepInput[],
  validRoles?: ReadonlySet<string>,
): { ok: true; steps: ValidatedPlanStep[] } | { ok: false; error: string } {
  const out: ValidatedPlanStep[] = []
  const seen = new Set<string>()
  for (let i = 0; i < rawSteps.length; i++) {
    const raw = rawSteps[i]
    const stepKey = String(raw?.stepKey ?? `S${i + 1}`).trim()
    if (!stepKey || stepKey.length > 32 || /\s/.test(stepKey)) {
      return { ok: false, error: `invalid stepKey "${stepKey}"` }
    }
    if (seen.has(stepKey)) {
      return { ok: false, error: `duplicate stepKey "${stepKey}"` }
    }
    seen.add(stepKey)
    const title = String(raw?.title ?? '').trim()
    if (!title) {
      return { ok: false, error: `step ${stepKey}: title is required` }
    }
    const description = String(raw?.description ?? '').trim()
    const role = typeof raw?.role === 'string' && raw.role.trim() ? raw.role.trim() : undefined
    if (role && validRoles && validRoles.size > 0 && !validRoles.has(role)) {
      return { ok: false, error: `step ${stepKey}: unknown role "${role}"` }
    }
    const dependsOn = [
      ...new Set((raw?.dependsOn ?? []).map((d) => String(d).trim()).filter(Boolean)),
    ]
    out.push({ stepKey, title, description, ...(role ? { role } : {}), dependsOn })
  }

  for (const s of out) {
    for (const dep of s.dependsOn) {
      if (dep === s.stepKey)
        return { ok: false, error: `step ${s.stepKey} cannot depend on itself` }
      if (!seen.has(dep))
        return { ok: false, error: `step ${s.stepKey}: unknown dependency "${dep}"` }
    }
  }

  // Kahn's topological check for cycles.
  const inDegree = new Map<string, number>()
  const children = new Map<string, string[]>()
  for (const s of out) {
    inDegree.set(s.stepKey, s.dependsOn.length)
    for (const dep of s.dependsOn) {
      const list = children.get(dep) ?? []
      list.push(s.stepKey)
      children.set(dep, list)
    }
  }
  const queue = out.filter((s) => (inDegree.get(s.stepKey) ?? 0) === 0).map((s) => s.stepKey)
  let visited = 0
  while (queue.length > 0) {
    const cur = queue.shift()!
    visited++
    for (const next of children.get(cur) ?? []) {
      const rem = (inDegree.get(next) ?? 1) - 1
      inDegree.set(next, rem)
      if (rem === 0) queue.push(next)
    }
  }
  if (visited !== out.length) {
    return { ok: false, error: 'circular dependency detected in plan steps' }
  }
  return { ok: true, steps: out }
}

export function computePlanStatusCode(
  c: Pick<Ctx, 'db' | 'now'>,
  planId: number,
): PlanStatusCode | undefined {
  const plan = getPlanById(c.db, planId)
  if (!plan) return undefined
  if (plan.status === PLAN_STATUS_CODE.archived || plan.status === PLAN_STATUS_CODE.cancelled) {
    return plan.status as PlanStatusCode
  }
  // Major-pivot re-approval gate: never let running child tickets silently bypass pending_review.
  if (plan.status === PLAN_STATUS_CODE.pending_review && plan.pendingReapprovalReason) {
    return PLAN_STATUS_CODE.pending_review
  }

  // Execution starts at the first step expansion: before it, tickets merely bound to the
  // plan (a gui instruct mentioning @plan) are related work, not execution — counting them
  // would flip a plan whose steps never expanded to "executing", which the user reads as
  // "already started" while every step still waits. After expansion they legitimately
  // count: the acceptance-rework flow drives the plan through ad-hoc @plan tickets.
  const expandedCount = countPlanSteps(c.db, planId, 'expanded')
  const execTickets =
    expandedCount === 0
      ? []
      : listPlanTickets(c.db, planId, { excludeTicketId: plan.planningTicketId })

  if (plan.status === PLAN_STATUS_CODE.drafting && execTickets.length === 0) {
    if (plan.planningTicketId) {
      const pt = getPlanModeTicketLifecycle(c.db, plan.planningTicketId, planId)
      if (pt && !pt.ended && !pt.archived) {
        const phase = phaseOf(c, plan.planningTicketId, pt.ended, pt.archived)
        if (phase.startsWith('person/')) return PLAN_STATUS_CODE.needs_attention
      }
    }
    return PLAN_STATUS_CODE.drafting
  }

  if (execTickets.length === 0) {
    if (
      plan.status === PLAN_STATUS_CODE.executing ||
      plan.status === PLAN_STATUS_CODE.needs_attention ||
      plan.status === PLAN_STATUS_CODE.pending_acceptance ||
      plan.status === PLAN_STATUS_CODE.completed
    ) {
      return plan.status as PlanStatusCode
    }
    return PLAN_STATUS_CODE.pending_review
  }

  const preload = loadBulkPhasePreload(c, execTickets)
  const phases = phasesOf(c, execTickets, preload)

  let hasNeedsPerson = false
  let hasStartedOrDone = false
  let allEndedOrArchived = true

  for (const t of execTickets) {
    const phase = phases.get(t.id)
    if (phase?.startsWith('person/')) {
      hasNeedsPerson = true
    }
    if (t.ended || t.archived) {
      hasStartedOrDone = true
    } else {
      allEndedOrArchived = false
      if (!preload.state.has(`ticket_backlog:${t.id}`)) {
        hasStartedOrDone = true
      }
    }
  }

  if (hasNeedsPerson) return PLAN_STATUS_CODE.needs_attention

  const unexpandedSteps = countPlanSteps(c.db, planId, 'unexpanded')

  if (allEndedOrArchived) {
    if (plan.status === PLAN_STATUS_CODE.completed) {
      return PLAN_STATUS_CODE.completed
    }
    if (unexpandedSteps === 0 || plan.status === PLAN_STATUS_CODE.pending_acceptance) {
      return PLAN_STATUS_CODE.pending_acceptance
    }
  }
  if (hasStartedOrDone) {
    return PLAN_STATUS_CODE.executing
  }
  return PLAN_STATUS_CODE.pending_review
}

function formatDurationHuman(ms: number): string {
  const totalSeconds = Math.max(0, Math.round(ms / 1000))
  if (totalSeconds < 60) return `${totalSeconds}s`
  const hours = Math.floor(totalSeconds / 3600)
  const minutes = Math.floor((totalSeconds % 3600) / 60)
  const seconds = totalSeconds % 60
  if (hours > 0) {
    return `${hours}h ${String(minutes).padStart(2, '0')}m`
  }
  return `${minutes}m ${String(seconds).padStart(2, '0')}s`
}

function formatUtcTimestamp(ms: number): string {
  const d = new Date(ms)
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`
}

function summarizeReportData(raw: string): {
  summary?: string
  deliverableKind?: DeliverableKind
  deliverableTitle?: string
  deliverableBody?: string
  links: string[]
} {
  try {
    const parsed = JSON.parse(raw) as {
      summary?: string
      pr?: string
      deliverable?: { kind?: DeliverableKind; title?: string; body?: string; links?: string[] }
    }
    const links = [
      ...(typeof parsed.pr === 'string' && parsed.pr.trim() ? [parsed.pr.trim()] : []),
      ...(Array.isArray(parsed.deliverable?.links)
        ? parsed
            .deliverable!.links.filter(
              (l): l is string => typeof l === 'string' && l.trim().length > 0,
            )
            .map((l) => l.trim())
        : []),
    ]
    return {
      ...(typeof parsed.summary === 'string' && parsed.summary.trim()
        ? { summary: parsed.summary.trim() }
        : {}),
      ...(parsed.deliverable?.kind ? { deliverableKind: parsed.deliverable.kind } : {}),
      ...(typeof parsed.deliverable?.title === 'string' && parsed.deliverable.title.trim()
        ? { deliverableTitle: parsed.deliverable.title.trim() }
        : {}),
      ...(typeof parsed.deliverable?.body === 'string' && parsed.deliverable.body.trim()
        ? { deliverableBody: parsed.deliverable.body.trim() }
        : {}),
      links: [...new Set(links)],
    }
  } catch {
    return { links: [] }
  }
}

function computePlanCompletionTiming(
  db: Db,
  row: Pick<PlanRecord, 'id' | 'completedAt' | 'updatedAt'>,
  execTickets: readonly { createdAt: number }[],
  completedAtOverride?: number,
): { completedAt: number; durationMs?: number } {
  const execStartAt = getPlanEarliestExecJournalAt(db, row.id)
  const completedEventAt =
    completedAtOverride !== undefined || row.completedAt !== null
      ? undefined
      : getPlanLatestCompletedJournalAt(db, row.id)

  const completedAt = completedAtOverride ?? row.completedAt ?? completedEventAt ?? row.updatedAt
  const earliestTicketAt = execTickets.length > 0 ? execTickets[0].createdAt : undefined
  const startedAt = execStartAt ?? earliestTicketAt
  const durationMs =
    startedAt !== undefined && completedAt >= startedAt ? completedAt - startedAt : undefined

  return {
    completedAt,
    ...(durationMs !== undefined ? { durationMs } : {}),
  }
}

function buildPlanCompletionSummary(
  c: Pick<Ctx, 'db' | 'now'> & { projects?: ProjectConfig[] },
  row: PlanRecord,
  opts?: {
    completedAt?: number
    curatedRows?: PlanArtifactRecord[]
    stepRows?: PlanStepRecord[]
    ticketRows?: ReturnType<typeof listPlanTickets>
  },
): { markdown: string; completedAt: number; durationMs?: number } {
  const stepRows = opts?.stepRows ?? listPlanStepsWithDeps(c.db, row.id).rows
  const ticketRows = opts?.ticketRows ?? listPlanTickets(c.db, row.id)

  const execTickets = ticketRows.filter((t) => t.id !== row.planningTicketId)
  const stepTicketIds = new Set(stepRows.map((s) => s.ticketId).filter((id): id is string => !!id))
  const adhocTickets = execTickets.filter((t) => !stepTicketIds.has(t.id))

  const { completedAt, durationMs } = computePlanCompletionTiming(
    c.db,
    row,
    execTickets,
    opts?.completedAt,
  )

  const roles = new Set<string>()
  if (row.authorRole) roles.add(row.authorRole)
  for (const s of stepRows) {
    if (s.role) roles.add(s.role)
  }
  for (const t of execTickets) {
    try {
      const p = t.placement ? (JSON.parse(t.placement) as { role?: string }) : undefined
      if (p?.role) roles.add(p.role)
    } catch {
      // ignore malformed placement
    }
  }

  const allLinks = new Set<string>()
  const deliverableBullets: string[] = []
  const seenBulletTitles = new Set<string>()
  for (const art of opts?.curatedRows ?? listPlanArtifacts(c.db, row.id)) {
    if (art.pr) allLinks.add(art.pr)
    for (const l of art.links) allLinks.add(l)
    deliverableBullets.push(
      `- **${art.title}**（\`${art.kind}\`${art.role ? ` · @${art.role}` : ''}）`,
    )
    seenBulletTitles.add(art.title)
  }

  const reportTicketIds: string[] = []
  for (const s of stepRows) {
    if (s.ticketId) reportTicketIds.push(s.ticketId)
  }
  for (const t of adhocTickets) {
    reportTicketIds.push(t.id)
  }
  const latestReports = listLatestNonProgressReportsForTickets(c.db, reportTicketIds)
  const adhocTitleState =
    adhocTickets.length > 0
      ? getStatesByKeys(
          c.db,
          adhocTickets.map((t) => `ticket_title:${t.id}`),
        )
      : new Map<string, string>()

  const stepSections: string[] = []

  stepRows.forEach((s, idx) => {
    const repRow = s.ticketId ? latestReports.get(s.ticketId) : undefined
    const rep = repRow ? summarizeReportData(repRow.data) : { links: [] }
    for (const l of rep.links) allLinks.add(l)
    if (
      rep.deliverableTitle &&
      rep.deliverableKind !== 'handoff' &&
      !seenBulletTitles.has(rep.deliverableTitle)
    ) {
      deliverableBullets.push(
        `- **${rep.deliverableTitle}**（步骤 \`${s.stepKey}\`${s.role ? ` · @${s.role}` : ''}）`,
      )
      seenBulletTitles.add(rep.deliverableTitle)
    }
    const summaryText =
      rep.summary ??
      (rep.deliverableBody
        ? rep.deliverableBody.length > 360
          ? `${rep.deliverableBody.slice(0, 360)}…`
          : rep.deliverableBody
        : rep.deliverableTitle)
    const lines = [
      `### ${idx + 1}. \`${s.stepKey}\` — ${s.title}`,
      `- **状态**：已完成${s.role ? ` · **执行角色**：\`@${s.role}\`` : ''}${s.ticketId ? ` · **工单**：\`${s.ticketId}\`` : ''}`,
      ...(summaryText ? [`- **结果摘要**：${summaryText.replace(/\n+/g, '\n  ')}`] : []),
      ...(rep.links.length > 0 ? [`- **关联链接**：${rep.links.join(' · ')}`] : []),
    ]
    stepSections.push(lines.join('\n'))
  })

  const adhocSections: string[] = []
  for (const t of adhocTickets) {
    const repRow = latestReports.get(t.id)
    const rep = repRow ? summarizeReportData(repRow.data) : { links: [] }
    for (const l of rep.links) allLinks.add(l)
    const title = adhocTitleState.get(`ticket_title:${t.id}`) || t.shortName
    const summaryText = rep.summary ?? rep.deliverableTitle
    adhocSections.push(
      `- **${title}**（\`${t.id}\`）${summaryText ? `：${summaryText.replace(/\n+/g, ' ')}` : ''}`,
    )
  }

  const completedStepsCount = stepRows.length > 0 ? stepRows.length : execTickets.length
  const totalStepsCount = stepRows.length > 0 ? stepRows.length : execTickets.length

  const resolvedProj = resolvePlanProject(c, row)
  const overviewLines = [
    `- **状态**：已完成`,
    ...(resolvedProj.projectName ? [`- **关联项目**：\`${resolvedProj.projectName}\``] : []),
    ...(roles.size > 0 ? [`- **参与角色**：${[...roles].map((r) => `\`@${r}\``).join('、')}`] : []),
    `- **完成进度**：${completedStepsCount}/${totalStepsCount} 个步骤${adhocTickets.length > 0 ? `（另含 ${adhocTickets.length} 个补充任务）` : ''}`,
    ...(durationMs !== undefined ? [`- **执行耗时**：${formatDurationHuman(durationMs)}`] : []),
    `- **完成时间**：${formatUtcTimestamp(completedAt)}`,
  ]

  const parts: string[] = [
    `# 结项总结 · ${row.title}`,
    '',
    `> 计划 \`@plan:${row.slug}\` 已全部执行完毕${durationMs !== undefined ? `，总耗时 **${formatDurationHuman(durationMs)}**` : ''}。${row.summary.trim() ? `\n>\n> ${row.summary.trim()}` : ''}`,
    '',
    '## 执行概览',
    '',
    ...overviewLines,
  ]

  if (stepSections.length > 0) {
    parts.push('', '## 步骤完成明细', '', stepSections.join('\n\n'))
  }
  if (adhocSections.length > 0) {
    parts.push('', '## 补充任务', '', ...adhocSections)
  }
  if (deliverableBullets.length > 0 || allLinks.size > 0) {
    parts.push('', '## 关键产出与链接', '')
    if (deliverableBullets.length > 0) {
      parts.push(...deliverableBullets)
    }
    if (allLinks.size > 0) {
      parts.push(...[...allLinks].map((l) => `- ${l}`))
    }
  }

  return {
    markdown: parts.join('\n'),
    completedAt,
    ...(durationMs !== undefined ? { durationMs } : {}),
  }
}

/**
 * Materializes `plan.status` in SQLite (inside the caller's transaction) and journals
 * any status transition (`plan.status_changed`), mirroring `notePhase` for tickets.
 */
export function notePlanStatus(c: Ctx, planId: number): PlanStatus | undefined {
  const row = getPlanById(c.db, planId)
  if (!row) return undefined
  const nextCode = computePlanStatusCode(c, planId)
  if (nextCode === undefined) return undefined
  const nextStatus = planStatusFromCode(nextCode)
  if (nextCode !== row.status) {
    const now = c.now()
    if (
      nextCode === PLAN_STATUS_CODE.pending_acceptance ||
      nextCode === PLAN_STATUS_CODE.completed
    ) {
      const built = buildPlanCompletionSummary(c, row, { completedAt: now })
      updatePlanCompletion(c.db, planId, {
        status: nextCode,
        completionSummary: built.markdown,
        completedAt: now,
        updatedAt: now,
      })
      if (nextCode === PLAN_STATUS_CODE.pending_acceptance) {
        const counts = getPlanExecutionTicketCounts(c.db, planId, row.planningTicketId)
        const totalTaskCount = counts.total
        const completedTaskCount = counts.completed
        if (totalTaskCount > 0) {
          const resolvedProj = resolvePlanProject(c, row)
          const durationPart =
            built.durationMs !== undefined ? `，耗时 ${formatDurationHuman(built.durationMs)}` : ''
          const summaryHeadline = row.summary.trim()
            ? `${row.summary.trim().slice(0, 160)}${row.summary.trim().length > 160 ? '…' : ''}`
            : ''
          const noticeSummary = [
            `全部 ${completedTaskCount}/${totalTaskCount} 个任务已执行完毕${durationPart}，等待验收。`,
            ...(summaryHeadline ? [summaryHeadline] : []),
          ].join('\n')
          const planNotice: PlanNoticePayload = {
            planId: row.id,
            slug: row.slug,
            title: row.title,
            status: 'pending_acceptance',
            noticeKind: 'pending_acceptance',
            summary: noticeSummary,
            completedTaskCount,
            totalTaskCount,
            ...(resolvedProj.projectId ? { projectId: resolvedProj.projectId } : {}),
            ...(resolvedProj.projectName ? { project: resolvedProj.projectName } : {}),
          }
          const planDiffTargets = collectPlanDiffTargetsFromDb(c, row)
          const diffUiLink =
            planDiffTargets.length > 0
              ? {
                  kind: 'open_diff' as const,
                  label:
                    planDiffTargets.length === 1
                      ? `查看 Diff · ${planDiffTargets[0].label || basename(planDiffTargets[0].repoPath)}`
                      : `查看 Diff (${planDiffTargets.length} 个仓库)`,
                  payload: {
                    targets: planDiffTargets,
                    rootPath: planDiffTargets[0].repoPath,
                    planId: row.id,
                  },
                }
              : null
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'router',
              author: 'router',
              planId: row.id,
              to: 'main',
              origin: 'forwarded',
              originMeta: {
                sourceKind: 'plan',
                planId: row.id,
                planSlug: row.slug,
              },
              planNotice,
              uiLinks: [
                {
                  kind: 'open_plan',
                  label: '查看结项总结',
                  payload: { planId: row.id, slug: row.slug },
                },
                ...(diffUiLink ? [diffUiLink] : []),
              ],
              text: `计划「${row.title}」（@plan:${row.slug}）${noticeSummary}`,
            },
            c.notifyChange,
          )
          enqueuePlanExternalReply(
            c,
            row.id,
            `计划「${row.title}」（@plan:${row.slug}）${noticeSummary}\n\n请回复「验收通过」以结项，或直接回复需要调整的地方。`,
          )
        }
      }
    } else {
      updatePlanStatus(c.db, planId, nextCode, now)
    }
    if (
      nextStatus === 'pending_acceptance' ||
      nextStatus === 'completed' ||
      nextStatus === 'cancelled'
    ) {
      dismissPendingAgentQuestionsForPlanInTx(c, planId, `plan_${nextStatus}`)
    }
    if (nextStatus === 'completed' || nextStatus === 'cancelled' || nextStatus === 'archived') {
      dismissPendingHumanQuestionsForPlanInTx(c, planId, `plan_${nextStatus}`)
      archivePlanMemoriesInTx(c, planId, `plan_${nextStatus}`)
    }
    if (
      nextStatus === 'pending_review' ||
      nextStatus === 'needs_attention' ||
      nextStatus === 'pending_acceptance'
    ) {
      clearSnoozeInTx(c, 'plan', String(planId), { reason: 'plan_escalation' })
    } else if (
      nextStatus === 'completed' ||
      nextStatus === 'cancelled' ||
      nextStatus === 'archived'
    ) {
      clearSnoozeInTx(c, 'plan', String(planId), { reason: 'plan_closed' })
    }
    journal(
      c,
      'plan.status_changed',
      {},
      {
        planId,
        from: planStatusFromCode(row.status),
        to: nextStatus,
      },
    )
    c.notifyChange?.({ kind: 'plan', planId })
  }
  return nextStatus
}

function resolvePlanProject(
  c: Pick<Ctx, 'projects'> | { projects?: ProjectConfig[] },
  row: { projectId: string | null; projectName: string | null },
): { projectId?: string; projectName?: string } {
  const matched = c.projects?.length
    ? findProjectByRef(c.projects, { id: row.projectId, name: row.projectName })
    : undefined
  return {
    projectId: matched?.id ?? row.projectId ?? undefined,
    projectName: matched?.name ?? row.projectName ?? undefined,
  }
}

function resolvePlanProjectInput(
  c: Pick<Ctx, 'projects'>,
  input: { projectId?: string | null; project?: string | null },
):
  | { ok: true; projectId: string | null; projectName: string | null }
  | { ok: false; error: string } {
  const rawId = typeof input.projectId === 'string' ? input.projectId.trim() : ''
  const rawName = typeof input.project === 'string' ? input.project.trim() : ''
  if (!rawId && !rawName) return { ok: true, projectId: null, projectName: null }
  const matched = findProjectByRef(c.projects, {
    id: rawId || undefined,
    name: rawName || undefined,
  })
  if (c.projects.length > 0 && !matched) {
    return { ok: false, error: `unknown project "${rawId || rawName}"` }
  }
  return {
    ok: true,
    projectId: matched?.id ?? (rawId || null),
    projectName: matched?.name ?? (rawName || null),
  }
}

export function resolveEffectiveOrchestratorRole(
  c: Pick<Ctx, 'roles' | 'projects'>,
  row: Pick<
    PlanRecord,
    'orchestratorRoleId' | 'orchestratorRole' | 'authorRole' | 'projectId' | 'projectName'
  >,
): RoleConfig | undefined {
  if (!c.roles.length) return undefined
  if (row.orchestratorRoleId || row.orchestratorRole) {
    const matched = findRoleByRef(c.roles, {
      id: row.orchestratorRoleId,
      name: row.orchestratorRole,
    })
    if (matched) return matched
  }
  if (row.authorRole) {
    const byAuthor = findRoleByRef(c.roles, { name: row.authorRole })
    if (byAuthor) return byAuthor
  }
  const proj = findProjectByRef(c.projects, { id: row.projectId, name: row.projectName })
  if (proj?.ownerRole) {
    const byOwner = findRoleByRef(c.roles, { name: proj.ownerRole })
    if (byOwner) return byOwner
  }
  return undefined
}

function resolveOrchestratorRoleInput(
  c: Pick<Ctx, 'roles'>,
  input: { orchestratorRoleId?: string | null; orchestratorRole?: string | null },
): { ok: true; roleId: string | null; roleName: string | null } | { ok: false; error: string } {
  const rawId = typeof input.orchestratorRoleId === 'string' ? input.orchestratorRoleId.trim() : ''
  const rawName = typeof input.orchestratorRole === 'string' ? input.orchestratorRole.trim() : ''
  if (!rawId && !rawName) return { ok: true, roleId: null, roleName: null }
  const matched = findRoleByRef(c.roles, { id: rawId || undefined, name: rawName || undefined })
  if (c.roles.length > 0 && !matched) {
    return { ok: false, error: `unknown orchestrator role "${rawId || rawName}"` }
  }
  return {
    ok: true,
    roleId: matched?.id ?? (rawId || null),
    roleName: matched?.name ?? (rawName || null),
  }
}

export function buildPlanCard(
  c: Pick<Ctx, 'db'> & { projects?: ProjectConfig[] },
  planId: number,
): PlanCardPayload | undefined {
  const row = getPlanById(c.db, planId)
  if (!row) return undefined
  const steps = listPlanStepRolesAndTickets(c.db, planId)
  const roles = [
    ...new Set(
      [row.orchestratorRole, row.authorRole, ...steps.map((s) => s.role)].filter(
        (r): r is string => !!r && r.trim().length > 0,
      ),
    ),
  ]
  const resolvedProj = resolvePlanProject(c, row)
  return {
    planId: row.id,
    slug: row.slug,
    title: row.title,
    summary: row.summary,
    status: planStatusFromCode(row.status),
    version: row.version,
    stepCount: steps.length,
    roles,
    ...(resolvedProj.projectId ? { projectId: resolvedProj.projectId } : {}),
    ...(resolvedProj.projectName ? { project: resolvedProj.projectName } : {}),
    ...(row.pendingReapprovalReason ? { reapprovalReason: row.pendingReapprovalReason } : {}),
  }
}

export interface CreatePlanInput {
  title: string
  slug?: string
  summary?: string
  bodyMarkdown?: string
  projectId?: string
  project?: string
  authorRole?: string
  orchestratorRoleId?: string | null
  orchestratorRole?: string | null
  planningTicketId?: string
  initiator: string
  status?: 'drafting' | 'pending_review'
  syncToProjectFile?: boolean
  steps?: PlanStepInput[]
}

export function createPlanRecordInTx(
  c: Ctx,
  input: CreatePlanInput,
): { ok: true; planId: number; slug: string; sessionId: string } | { ok: false; error: string } {
  const title = String(input.title ?? '').trim()
  if (!title) return { ok: false, error: 'plan title is required' }
  const resolvedProj = resolvePlanProjectInput(c, {
    projectId: input.projectId,
    project: input.project,
  })
  if (!resolvedProj.ok) return resolvedProj
  const resolvedOrch = resolveOrchestratorRoleInput(c, {
    orchestratorRoleId: input.orchestratorRoleId,
    orchestratorRole: input.orchestratorRole ?? input.authorRole ?? undefined,
  })
  if (!resolvedOrch.ok) return resolvedOrch
  const validRoles = new Set(c.roles.map((r) => r.name))
  const validatedSteps = validatePlanSteps(input.steps ?? [], validRoles)
  if (!validatedSteps.ok) return validatedSteps

  const slug = generatePlanSlug(c.db, input.slug?.trim() || title)
  const sessionId = `plan_sess_${randomUUID().slice(0, 12)}`
  const now = c.now()
  const statusCode = planStatusToCode(input.status ?? 'pending_review')
  const planId = insertPlan(c.db, {
    sessionId,
    slug,
    title,
    summary: String(input.summary ?? '').trim(),
    bodyMarkdown: String(input.bodyMarkdown ?? ''),
    status: statusCode,
    projectId: resolvedProj.projectId,
    projectName: resolvedProj.projectName,
    authorRole: input.authorRole ?? resolvedOrch.roleName ?? null,
    orchestratorRoleId: resolvedOrch.roleId,
    orchestratorRole: resolvedOrch.roleName,
    planningTicketId: input.planningTicketId ?? null,
    initiator: input.initiator,
    syncToProjectFile: Boolean(input.syncToProjectFile),
    createdAt: now,
    updatedAt: now,
  })

  if (validatedSteps.steps.length > 0) {
    const written = replacePlanStepsAndDeps(c.db, planId, validatedSteps.steps, false)
    if (!written.ok) return written
  }

  journal(
    c,
    'plan.created',
    { ...(input.planningTicketId ? { ticketId: input.planningTicketId } : {}) },
    {
      planId,
      sessionId,
      slug,
      status: planStatusFromCode(statusCode),
      initiator: input.initiator,
      ...(resolvedProj.projectId ? { projectId: resolvedProj.projectId } : {}),
      ...(resolvedProj.projectName ? { project: resolvedProj.projectName } : {}),
      ...(input.authorRole ? { authorRole: input.authorRole } : {}),
      ...(resolvedOrch.roleId ? { orchestratorRoleId: resolvedOrch.roleId } : {}),
      ...(resolvedOrch.roleName ? { orchestratorRole: resolvedOrch.roleName } : {}),
    },
  )
  c.notifyChange?.({ kind: 'plan', planId })
  return { ok: true, planId, slug, sessionId }
}

export function createPlan(
  c: Ctx,
  input: CreatePlanInput,
): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string } {
  const res = tx(c.db, () => createPlanRecordInTx(c, input))
  if (!res.ok) return { ok: false, status: 400, error: res.error }
  const detail = getPlanDetail(c, res.planId)!
  if (detail.syncToProjectFile) {
    try {
      exportPlanToProjectFile(
        c,
        res.planId,
        { login: input.initiator, admin: true },
        { writeToProject: true },
      )
    } catch {
      // Non-fatal post-commit export; DB remains the source of truth.
    }
  }
  return { ok: true, plan: detail }
}

export interface UpdatePlanPatch {
  title?: string
  slug?: string
  summary?: string
  bodyMarkdown?: string
  projectId?: string | null
  project?: string | null
  orchestratorRoleId?: string | null
  orchestratorRole?: string | null
  syncToProjectFile?: boolean
  steps?: PlanStepInput[]
}

export function updatePlan(
  c: Ctx,
  planRef: number | string,
  patch: UpdatePlanPatch,
  by: { login: string; admin: boolean },
): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string } {
  const res = tx(
    c.db,
    (): { ok: true; planId: number } | { ok: false; status: number; error: string } => {
      const planId = resolvePlanId(c.db, planRef)
      if (!planId) return { ok: false, status: 404, error: `no such plan ${planRef}` }
      const row = getPlanById(c.db, planId)!
      if (!by.admin && row.initiator !== by.login) {
        return {
          ok: false,
          status: 403,
          error: 'only the plan initiator or an admin can edit this plan',
        }
      }

      const title = patch.title !== undefined ? String(patch.title).trim() : row.title
      if (!title) return { ok: false, status: 400, error: 'plan title cannot be empty' }
      const summary = patch.summary !== undefined ? String(patch.summary).trim() : row.summary
      const bodyMarkdown =
        patch.bodyMarkdown !== undefined ? String(patch.bodyMarkdown) : row.bodyMarkdown
      let projectId = row.projectId
      let projectName = row.projectName
      if (patch.projectId !== undefined || patch.project !== undefined) {
        const clearRequested =
          (patch.projectId === null || patch.project === null) &&
          !(typeof patch.projectId === 'string' && patch.projectId.trim()) &&
          !(typeof patch.project === 'string' && patch.project.trim())
        if (clearRequested) {
          projectId = null
          projectName = null
        } else {
          const resolvedProj = resolvePlanProjectInput(c, {
            projectId: patch.projectId,
            project: patch.project,
          })
          if (!resolvedProj.ok) return { ok: false, status: 400, error: resolvedProj.error }
          projectId = resolvedProj.projectId
          projectName = resolvedProj.projectName
        }
      }
      let slug = row.slug
      if (patch.slug !== undefined) {
        const rawSlug = String(patch.slug).trim().toLowerCase()
        if (!SLUG_RE.test(rawSlug))
          return { ok: false, status: 400, error: `invalid slug "${rawSlug}"` }
        if (planSlugExists(c.db, rawSlug, planId))
          return { ok: false, status: 409, error: `slug "${rawSlug}" is already in use` }
        slug = rawSlug
      }
      const syncToProjectFile =
        patch.syncToProjectFile !== undefined
          ? Boolean(patch.syncToProjectFile)
          : row.syncToProjectFile

      if (patch.steps !== undefined) {
        const validRoles = new Set(c.roles.map((r) => r.name))
        const validated = validatePlanSteps(patch.steps, validRoles)
        if (!validated.ok) return { ok: false, status: 400, error: validated.error }
        const written = replacePlanStepsAndDeps(c.db, planId, validated.steps, true)
        if (!written.ok) return { ok: false, status: 409, error: written.error }
      }

      let orchestratorRoleId = row.orchestratorRoleId
      let orchestratorRole = row.orchestratorRole
      if (patch.orchestratorRoleId !== undefined || patch.orchestratorRole !== undefined) {
        const clearOrch =
          (patch.orchestratorRoleId === null || patch.orchestratorRole === null) &&
          !(typeof patch.orchestratorRoleId === 'string' && patch.orchestratorRoleId.trim()) &&
          !(typeof patch.orchestratorRole === 'string' && patch.orchestratorRole.trim())
        if (clearOrch) {
          orchestratorRoleId = null
          orchestratorRole = null
        } else {
          const resolvedOrch = resolveOrchestratorRoleInput(c, {
            orchestratorRoleId: patch.orchestratorRoleId,
            orchestratorRole: patch.orchestratorRole,
          })
          if (!resolvedOrch.ok) return { ok: false, status: 400, error: resolvedOrch.error }
          orchestratorRoleId = resolvedOrch.roleId
          orchestratorRole = resolvedOrch.roleName
        }
      }

      const nextVersion = row.version + 1
      updatePlanFull(c.db, planId, {
        slug,
        title,
        summary,
        bodyMarkdown,
        projectId,
        projectName,
        orchestratorRoleId,
        orchestratorRole,
        syncToProjectFile,
        version: nextVersion,
        updatedAt: c.now(),
      })
      journal(c, 'plan.updated', {}, { planId, version: nextVersion, by: by.login })
      notePlanStatus(c, planId)
      c.notifyChange?.({ kind: 'plan', planId })
      return { ok: true, planId }
    },
  )

  if (!res.ok) return res
  const detail = getPlanDetail(c, res.planId)!
  if (detail.syncToProjectFile) {
    try {
      exportPlanToProjectFile(
        c,
        res.planId,
        { login: by.login, admin: true },
        { writeToProject: true },
      )
    } catch {
      // Non-fatal post-commit sync.
    }
  }
  return { ok: true, plan: detail }
}

function isPlaceholderPlanSlug(slug: string): boolean {
  return slug === 'plan' || /^plan-\d+$/.test(slug)
}

export function replacePlanDraftInTx(
  c: Ctx,
  planId: number,
  input: {
    title: string
    slug?: string
    summary?: string
    bodyMarkdown?: string
    projectId?: string
    project?: string
    authorRole?: string
    steps?: PlanStepInput[]
  },
): { ok: true; planId: number; slug: string } | { ok: false; error: string } {
  const row = getPlanById(c.db, planId)
  if (!row) return { ok: false, error: `no such plan ${planId}` }
  const title = String(input.title ?? '').trim()
  if (!title) return { ok: false, error: 'plan title is required' }
  let nextProjectId = row.projectId
  let nextProjectName = row.projectName
  if (input.projectId !== undefined || input.project !== undefined) {
    const resolvedProj = resolvePlanProjectInput(c, {
      projectId: input.projectId,
      project: input.project,
    })
    if (!resolvedProj.ok) return resolvedProj
    nextProjectId = resolvedProj.projectId
    nextProjectName = resolvedProj.projectName
  } else {
    const existingProj = resolvePlanProject(c, row)
    nextProjectId = existingProj.projectId ?? null
    nextProjectName = existingProj.projectName ?? null
  }
  let validatedSteps: ValidatedPlanStep[] | undefined
  if (input.steps !== undefined) {
    const validRoles = new Set(c.roles.map((r) => r.name))
    const validated = validatePlanSteps(input.steps, validRoles)
    if (!validated.ok) return validated
    validatedSteps = validated.steps
  }

  let slug = row.slug
  if (input.slug !== undefined && input.slug.trim()) {
    slug = generatePlanSlug(c.db, input.slug.trim(), planId)
  } else if (isPlaceholderPlanSlug(row.slug)) {
    slug = generatePlanSlug(c.db, title, planId)
  }

  const summary = input.summary !== undefined ? String(input.summary).trim() : row.summary
  const bodyMarkdown =
    input.bodyMarkdown !== undefined ? String(input.bodyMarkdown) : row.bodyMarkdown
  const authorRole = input.authorRole ?? row.authorRole ?? null
  const now = c.now()

  updatePlanDraftReplace(c.db, planId, {
    slug,
    title,
    summary,
    bodyMarkdown,
    projectId: nextProjectId,
    projectName: nextProjectName,
    authorRole,
    updatedAt: now,
  })

  if (validatedSteps !== undefined) {
    const written = replacePlanStepsAndDeps(c.db, planId, validatedSteps, true)
    if (!written.ok) return written
  }

  notePlanStatus(c, planId)
  c.notifyChange?.({ kind: 'plan', planId })
  return { ok: true, planId, slug }
}

// --- Granular Role-facing Plan Helpers ---

export function updatePlanMetaAndBody(
  c: Ctx,
  planId: number,
  patch: { title?: string; slug?: string; summary?: string; bodyMarkdown?: string },
  opts?: { requireDrafting?: boolean },
): { ok: true; planId: number; slug: string; version: number } | { ok: false; error: string } {
  return tx(c.db, () => {
    const row = getPlanById(c.db, planId)
    if (!row) return { ok: false, error: `no such plan ${planId}` }
    if (opts?.requireDrafting && row.status !== PLAN_STATUS_CODE.drafting) {
      return {
        ok: false,
        error: `plan "${row.slug}" (id=${row.id}) is in status "${planStatusFromCode(row.status)}"; only drafting plans can be mutated`,
      }
    }
    const title = patch.title !== undefined ? String(patch.title).trim() : row.title
    if (!title) return { ok: false, error: 'title cannot be empty' }
    const summary = patch.summary !== undefined ? String(patch.summary).trim() : row.summary
    const bodyMarkdown =
      patch.bodyMarkdown !== undefined ? String(patch.bodyMarkdown) : row.bodyMarkdown
    let slug = row.slug
    if (patch.slug !== undefined && patch.slug.trim()) {
      slug = generatePlanSlug(c.db, patch.slug.trim(), planId)
    } else if (
      patch.title !== undefined &&
      row.status === PLAN_STATUS_CODE.drafting &&
      isPlaceholderPlanSlug(row.slug)
    ) {
      slug = generatePlanSlug(c.db, title, planId)
    }
    updatePlanMetaAndBodyRow(c.db, planId, {
      slug,
      title,
      summary,
      bodyMarkdown,
      updatedAt: c.now(),
    })
    c.notifyChange?.({ kind: 'plan', planId })
    return { ok: true, planId, slug, version: row.version }
  })
}

export function setPlanSteps(
  c: Ctx,
  planId: number,
  steps: PlanStepInput[],
  opts?: { requireDrafting?: boolean; changeSummary?: string; byRole?: string },
):
  | { ok: true; stepCount: number; version: number; emittedReceipt?: boolean }
  | { ok: false; error: string } {
  return tx(c.db, () => {
    const row = getPlanById(c.db, planId)
    if (!row) return { ok: false, error: `no such plan ${planId}` }
    const status = planStatusFromCode(row.status)
    if (opts?.requireDrafting && row.status !== PLAN_STATUS_CODE.drafting) {
      return {
        ok: false,
        error: `plan "${row.slug}" (id=${row.id}) is in status "${status}"; only drafting plans can be mutated`,
      }
    }
    if (
      !opts?.requireDrafting &&
      (status === 'completed' || status === 'cancelled' || status === 'archived')
    ) {
      return { ok: false, error: `cannot set steps in ${status} status` }
    }
    const validRoles = new Set(c.roles.map((r) => r.name))
    const validated = validatePlanSteps(steps, validRoles)
    if (!validated.ok) return validated
    const unexpandedBefore =
      status === 'pending_acceptance' ? countPlanSteps(c.db, planId, 'unexpanded') : 0
    const written = replacePlanStepsAndDeps(c.db, planId, validated.steps, true)
    if (!written.ok) return written
    const isLive =
      status === 'executing' || status === 'needs_attention' || status === 'pending_acceptance'
    const cleanSummary = String(opts?.changeSummary ?? '').trim()
    const emittedReceipt = Boolean(isLive && cleanSummary)
    const nextVersion = emittedReceipt ? row.version + 1 : row.version
    const now = c.now()
    if (emittedReceipt) {
      touchPlanUpdatedAt(c.db, planId, now, nextVersion)
      journal(
        c,
        'plan.steps_updated',
        {},
        {
          planId,
          version: nextVersion,
          ...(opts?.byRole ? { byRole: opts.byRole } : {}),
          changeSummary: cleanSummary,
        },
      )
      appendPlanChangeReceiptInTx(c, row, {
        byRole: opts?.byRole,
        receipt: {
          planId,
          slug: row.slug,
          version: nextVersion,
          changeSummary: cleanSummary,
          updatedFields: ['steps'],
        },
        text: `计划步骤已更新至 v${nextVersion}：${cleanSummary}`,
      })
    } else {
      touchPlanUpdatedAt(c.db, planId, now)
    }
    if (
      status === 'pending_acceptance' &&
      countPlanSteps(c.db, planId, 'unexpanded') > unexpandedBefore
    ) {
      updatePlanStatus(c.db, planId, PLAN_STATUS_CODE.executing, now)
      journal(c, 'plan.status_changed', {}, { planId, from: 'pending_acceptance', to: 'executing' })
    }
    notePlanStatus(c, planId)
    c.notifyChange?.({ kind: 'plan', planId })
    return {
      ok: true,
      stepCount: validated.steps.length,
      version: nextVersion,
      ...(emittedReceipt ? { emittedReceipt: true } : {}),
    }
  })
}

export function patchPlanStep(
  c: Ctx,
  planId: number,
  op: { action: 'upsert' | 'remove'; step?: PlanStepInput; stepKey?: string },
  opts?: { requireDrafting?: boolean },
): { ok: true; stepCount: number } | { ok: false; error: string } {
  return tx(c.db, () => {
    const row = getPlanById(c.db, planId)
    if (!row) return { ok: false, error: `no such plan ${planId}` }
    if (opts?.requireDrafting && row.status !== PLAN_STATUS_CODE.drafting) {
      return {
        ok: false,
        error: `plan "${row.slug}" (id=${row.id}) is in status "${planStatusFromCode(row.status)}"; only drafting plans can be mutated`,
      }
    }
    const { rows, depsByStepId } = listPlanStepsWithDeps(c.db, planId)
    const current: PlanStepInput[] = rows.map((r) => ({
      stepKey: r.stepKey,
      title: r.title,
      description: r.description,
      ...(r.role ? { role: r.role } : {}),
      dependsOn: depsByStepId.get(r.id) ?? [],
    }))

    let next: PlanStepInput[]
    if (op.action === 'remove') {
      const targetKey = String(op.stepKey ?? op.step?.stepKey ?? '').trim()
      if (!targetKey) return { ok: false, error: 'stepKey is required to remove a step' }
      const existing = rows.find((r) => r.stepKey === targetKey)
      if (!existing) return { ok: false, error: `no such step ${targetKey}` }
      if (existing.ticketId) {
        return {
          ok: false,
          error: `cannot remove step ${targetKey}: already bound to ticket ${existing.ticketId}`,
        }
      }
      next = current
        .filter((s) => s.stepKey !== targetKey)
        .map((s) => ({ ...s, dependsOn: (s.dependsOn ?? []).filter((d) => d !== targetKey) }))
    } else {
      if (!op.step) return { ok: false, error: 'step payload is required for upsert' }
      const targetKey = String(op.step.stepKey ?? '').trim()
      if (!targetKey) return { ok: false, error: 'step.stepKey is required' }
      const idx = current.findIndex((s) => s.stepKey === targetKey)
      if (idx >= 0) {
        next = current.map((s, i) => (i === idx ? { ...s, ...op.step!, stepKey: targetKey } : s))
      } else {
        next = [...current, { ...op.step, stepKey: targetKey }]
      }
    }

    const validRoles = new Set(c.roles.map((r) => r.name))
    const validated = validatePlanSteps(next, validRoles)
    if (!validated.ok) return validated
    const written = replacePlanStepsAndDeps(c.db, planId, validated.steps, true)
    if (!written.ok) return written
    touchPlanUpdatedAt(c.db, planId, c.now())
    notePlanStatus(c, planId)
    c.notifyChange?.({ kind: 'plan', planId })
    return { ok: true, stepCount: validated.steps.length }
  })
}

export function submitPlanDraftInTx(
  c: Ctx,
  planId: number,
  byRole: string,
  fallback?: { bodyMarkdown?: string; summary?: string },
  opts?: { requireDrafting?: boolean },
): { ok: true; card: PlanCardPayload; syncToProjectFile: boolean } | { ok: false; error: string } {
  const row = getPlanById(c.db, planId)
  if (!row) return { ok: false, error: `no such plan ${planId}` }
  if (opts?.requireDrafting && row.status !== PLAN_STATUS_CODE.drafting) {
    return {
      ok: false,
      error: `plan "${row.slug}" (id=${row.id}) is in status "${planStatusFromCode(row.status)}"; only drafting plans can be mutated`,
    }
  }
  const body = row.bodyMarkdown.trim() || fallback?.bodyMarkdown?.trim() || ''
  if (!body)
    return {
      ok: false,
      error: 'cannot submit an empty plan; write bodyMarkdown with update_plan first',
    }
  const summary =
    row.summary.trim() ||
    fallback?.summary?.trim() ||
    body
      .split(/\r?\n/)
      .find((l) => l.trim())
      ?.slice(0, 160) ||
    row.title
  const wasSubmittedBefore = row.status !== PLAN_STATUS_CODE.drafting || row.version > 1
  const nextVersion = wasSubmittedBefore ? row.version + 1 : row.version
  const prevStatus = planStatusFromCode(row.status)
  submitPlanDraftRow(c.db, planId, {
    bodyMarkdown: body,
    summary,
    status: PLAN_STATUS_CODE.pending_review,
    authorRoleFallback: byRole,
    version: nextVersion,
    updatedAt: c.now(),
  })
  if (row.planningTicketId && ticketExists(c.db, row.planningTicketId)) {
    bindPlanExternalChannel(c, planId, getTicketChannel(c.db, row.planningTicketId))
    for (const threadId of listTicketSubscriptionThreads(c.db, row.planningTicketId)) {
      bindPlanThread(c, threadId, planId)
    }
  }
  journal(
    c,
    'plan.saved_by_role',
    { ...(row.planningTicketId ? { ticketId: row.planningTicketId } : {}) },
    {
      planId,
      role: byRole,
      version: nextVersion,
      from: prevStatus,
      to: 'pending_review',
    },
  )
  notePlanStatus(c, planId)
  clearSnoozeInTx(c, 'plan', String(planId), { reason: 'plan_escalation' })
  c.notifyChange?.({ kind: 'plan', planId })
  const card = buildPlanCard(c, planId)!
  return { ok: true, card, syncToProjectFile: row.syncToProjectFile }
}

export function submitPlanDraft(
  c: Ctx,
  planId: number,
  byRole: string,
  fallback?: { bodyMarkdown?: string; summary?: string },
  opts?: { requireDrafting?: boolean },
): { ok: true; card: PlanCardPayload; syncToProjectFile: boolean } | { ok: false; error: string } {
  return tx(c.db, () => submitPlanDraftInTx(c, planId, byRole, fallback, opts))
}

// --- Execution, Backlog Start, Cancel, Archive ---

function resolveStepRole(
  c: Ctx,
  explicitRole: string | undefined,
  projectOwnerRole: string | undefined,
): string | undefined {
  if (c.roles.length === 0) return undefined
  if (explicitRole && c.roles.some((r) => r.name === explicitRole)) return explicitRole
  if (projectOwnerRole && c.roles.some((r) => r.name === projectOwnerRole)) return projectOwnerRole
  if (c.settings.defaultRole && c.roles.some((r) => r.name === c.settings.defaultRole))
    return c.settings.defaultRole
  const rev = c.settings.review?.role ?? 'reviewer'
  return c.roles.find((r) => r.name !== rev)?.name ?? c.roles[0].name
}

function endLingeringPlanningTicketInTx(
  c: Ctx,
  plan: { id: number; planningTicketId: string | null },
  reason: string,
  opts?: { allowWithPendingQuestion?: boolean },
): boolean {
  const tid = plan.planningTicketId
  if (!tid) return false
  const row = getTicketLifecycle(c.db, tid)
  if (!row || row.ended || row.archived) return false
  // Never close a ticket that belongs to a different plan as an execution ticket.
  if (row.planId !== null && row.planId !== plan.id) return false
  // Never interrupt a live turn or running/pending assignment.
  if (
    findActiveAssignmentId(c.db, tid) ||
    hasState(c.db, `role_session_active:${tid}`) ||
    hasPendingRoleCardEffect(c.db, tid)
  ) {
    return false
  }
  const isPlanModeTicket = row.planId === plan.id
  if (
    !isPlanModeTicket &&
    !opts?.allowWithPendingQuestion &&
    hasPendingQuestionForTicket(c.db, tid)
  ) {
    return false
  }
  endTicket(c, tid, reason)
  return true
}

export function executePlan(
  c: Ctx,
  planRef: number | string,
  opts: {
    mode: 'auto' | 'backlog'
    stepKeys?: string[]
    roleOverrides?: Record<string, string>
    by: { login: string; admin: boolean }
    notifyPlanSession?: boolean
  },
): { ok: true; result: PlanExecuteResult } | { ok: false; status: number; error: string } {
  const txRes = tx(
    c.db,
    ():
      | {
          ok: true
          planId: number
          createdTicketIds: string[]
          startedTicketIds: string[]
          backlogTicketIds: string[]
        }
      | { ok: false; status: number; error: string } => {
      const planId = resolvePlanId(c.db, planRef)
      if (!planId) return { ok: false, status: 404, error: `no such plan ${planRef}` }
      const plan = getPlanById(c.db, planId)!
      if (!opts.by.admin && plan.initiator !== opts.by.login) {
        return {
          ok: false,
          status: 403,
          error: 'only the plan initiator or an admin can execute this plan',
        }
      }
      if (plan.status === PLAN_STATUS_CODE.archived || plan.status === PLAN_STATUS_CODE.cancelled) {
        return {
          ok: false,
          status: 409,
          error: `cannot execute a ${planStatusFromCode(plan.status)} plan`,
        }
      }

      const { rows: allSteps, depsByStepId } = listPlanStepsWithDeps(c.db, planId)
      const wasReapproval =
        plan.status === PLAN_STATUS_CODE.pending_review && Boolean(plan.pendingReapprovalReason)
      const requestedKeys = opts.stepKeys?.length
        ? new Set(opts.stepKeys.map((k) => k.trim()).filter(Boolean))
        : null
      if (requestedKeys) {
        const known = new Set(allSteps.map((s) => s.stepKey))
        for (const k of requestedKeys) {
          if (!known.has(k)) return { ok: false, status: 400, error: `unknown stepKey "${k}"` }
        }
      }

      const targetSteps = allSteps.filter(
        (s) => !s.ticketId && (!requestedKeys || requestedKeys.has(s.stepKey)),
      )
      if (allSteps.length === 0 && !wasReapproval && !c.planSessions) {
        return { ok: false, status: 400, error: 'plan has no structured steps to execute' }
      }
      if (
        targetSteps.length === 0 &&
        !wasReapproval &&
        !(c.planSessions && plan.status === PLAN_STATUS_CODE.pending_review)
      ) {
        return {
          ok: false,
          status: 409,
          error: 'all selected steps have already been expanded into tickets',
        }
      }

      if (opts.roleOverrides) {
        for (const [k, rName] of Object.entries(opts.roleOverrides)) {
          if (rName && c.roles.length > 0 && !c.roles.some((r) => r.name === rName)) {
            return {
              ok: false,
              status: 400,
              error: `role override for ${k}: unknown role "${rName}"`,
            }
          }
        }
      }

      const project = findProjectByRef(c.projects, { id: plan.projectId, name: plan.projectName })
      const effectiveScope = project?.name ?? plan.projectName ?? undefined
      const dataClass = c.settings.placement.dataClasses.levels[0] ?? 'personal'
      const now = c.now()

      const stepKeyToTicketId = new Map<string, string>()
      for (const s of allSteps) {
        if (s.ticketId) stepKeyToTicketId.set(s.stepKey, s.ticketId)
      }

      const createdTicketIds: string[] = []
      const createdByStepId = new Map<
        number,
        { ticketId: string; roleName?: string; prompt: string; context: ContextItem[] }
      >()

      for (const s of targetSteps) {
        const ticketId = `T-${randomUUID().slice(0, 8)}`
        const shortName = slugifyText(`${plan.slug}-${s.stepKey}`).slice(0, 48)
        const roleName = resolveStepRole(
          c,
          opts.roleOverrides?.[s.stepKey] ?? s.role ?? undefined,
          project?.ownerRole,
        )
        const isDirectReviewRole = roleName === (c.settings.review?.role ?? 'reviewer')
        const capability =
          isDirectReviewRole && c.settings.review?.capability
            ? c.settings.review.capability
            : c.settings.defaultClass

        const placement: TicketPlacement = {
          capability,
          dataClass,
          initiator: plan.initiator,
          source: 'gui',
          ...(roleName ? { role: roleName } : {}),
          ...(effectiveScope ? { scope: effectiveScope } : {}),
          ...(project
            ? {
                ...(project.id ? { projectId: project.id } : {}),
                project: project.name,
                workspace: projectWorkspaceOf(project),
              }
            : {}),
          portable: isPortable(c.settings, 'gui', effectiveScope),
          inPlace: true,
          mode: 'work',
          planId: plan.id,
          planStepId: s.id,
        }
        const mandate = {
          strength: 'explicit',
          basis: 'addressed',
          initiator: plan.initiator,
          planId: plan.id,
          planStepKey: s.stepKey,
        }
        const channel = { source: 'gui', thread: `gui:plan-${plan.id}-${s.stepKey}-${ticketId}` }
        const stepText = [
          `Plan: ${plan.title} (@plan:${plan.slug})`,
          `Step ${s.stepKey}: ${s.title}`,
          s.description ? `\n${s.description}` : '',
        ]
          .filter(Boolean)
          .join('\n')
        const inputItem: ContextItem = {
          source: 'gui',
          author: opts.by.login,
          url: `superagent://plan/${plan.slug}#${s.stepKey}`,
          title: `${s.stepKey}: ${s.title}`,
          text: stepText,
        }
        const prompt = `Execute step ${s.stepKey} ("${s.title}") of plan "${plan.title}" (@plan:${plan.slug}) for @${plan.initiator}.`

        insertTicket(c.db, {
          id: ticketId,
          shortName,
          mandate,
          channel,
          placement,
          planId: plan.id,
          planStepId: s.id,
          createdAt: now,
        })
        setState(c.db, `ticket_title:${ticketId}`, s.title)
        addSubscription(c.db, ticketId, channel.thread)
        insertTicketInput(c.db, ticketId, null, inputItem)
        bindPlanStepTicket(c.db, s.id, ticketId)
        journal(
          c,
          'ticket.created',
          { ticketId },
          {
            initiator: plan.initiator,
            planId: plan.id,
            stepKey: s.stepKey,
            ...(roleName ? { role: roleName } : {}),
            ...(project ? { project: project.name } : {}),
          },
        )

        stepKeyToTicketId.set(s.stepKey, ticketId)
        createdTicketIds.push(ticketId)
        createdByStepId.set(s.id, { ticketId, roleName, prompt, context: [inputItem] })
      }

      // Wire ticket_dep from plan_step_dep for all newly created tickets.
      for (const s of targetSteps) {
        const entry = createdByStepId.get(s.id)!
        const depKeys = depsByStepId.get(s.id) ?? []
        const depTicketIds = depKeys
          .map((depKey) => stepKeyToTicketId.get(depKey))
          .filter(
            (depTicketId): depTicketId is string => !!depTicketId && depTicketId !== entry.ticketId,
          )
        insertTicketDependenciesIgnore(c.db, entry.ticketId, depTicketIds, now)
      }

      // Schedule deferred starts (backlog or dependency-aware auto start).
      const startedTicketIds: string[] = []
      const backlogTicketIds: string[] = []
      for (const s of targetSteps) {
        const entry = createdByStepId.get(s.id)!
        saveDeferredStart(
          c.db,
          entry.ticketId,
          entry.roleName
            ? { mode: 'role', role: entry.roleName }
            : { mode: 'assignment', prompt: entry.prompt, context: entry.context, depth: 0 },
        )
        if (opts.mode === 'backlog') {
          setTicketBacklog(c.db, entry.ticketId, true)
          journal(c, 'ticket.backlogged', { ticketId: entry.ticketId }, { planId: plan.id })
          backlogTicketIds.push(entry.ticketId)
        } else {
          const started = tryStartDeferredTicket(c, entry.ticketId, 'unblocked')
          if (started) startedTicketIds.push(entry.ticketId)
        }
        notePhase(c, entry.ticketId)
      }

      markPlanExecutingAfterApproval(c.db, plan.id, PLAN_STATUS_CODE.executing, now)
      endLingeringPlanningTicketInTx(c, plan, 'plan_executed')
      journal(
        c,
        'plan.executed',
        {},
        {
          planId: plan.id,
          mode: opts.mode,
          by: opts.by.login,
          ...(wasReapproval ? { reapproved: true } : {}),
          createdCount: createdTicketIds.length,
          startedCount: startedTicketIds.length,
          backlogCount: backlogTicketIds.length,
        },
      )
      notePlanStatus(c, plan.id)
      if (c.planSessions && opts.notifyPlanSession !== false) {
        insertEffect(
          c.db,
          'plan_card',
          {
            kind: 'approval_granted',
            planId: plan.id,
            actor: opts.by.login,
            approvalKind: wasReapproval ? 'reapprove' : 'execute',
            mode: opts.mode,
            ...(opts.stepKeys?.length ? { stepKeys: opts.stepKeys } : {}),
            ...(opts.roleOverrides ? { roleOverrides: opts.roleOverrides } : {}),
            version: plan.version,
            at: now,
          },
          now,
        )
      }
      c.notifyChange?.({ kind: 'plan', planId: plan.id })
      return { ok: true, planId: plan.id, createdTicketIds, startedTicketIds, backlogTicketIds }
    },
  )

  if (!txRes.ok) return txRes
  return {
    ok: true,
    result: {
      plan: getPlanDetail(c, txRes.planId)!,
      createdTicketIds: txRes.createdTicketIds,
      startedTicketIds: txRes.startedTicketIds,
      backlogTicketIds: txRes.backlogTicketIds,
    },
  }
}

export function startPlanBacklog(
  c: Ctx,
  planRef: number | string,
  opts: { ticketIds?: string[]; by: { login: string; admin: boolean } },
):
  | { ok: true; plan: PlanDetailView; startedTicketIds: string[] }
  | { ok: false; status: number; error: string } {
  const txRes = tx(
    c.db,
    ():
      | { ok: true; planId: number; startedTicketIds: string[] }
      | { ok: false; status: number; error: string } => {
      const planId = resolvePlanId(c.db, planRef)
      if (!planId) return { ok: false, status: 404, error: `no such plan ${planRef}` }
      const plan = getPlanById(c.db, planId)!
      if (!opts.by.admin && plan.initiator !== opts.by.login) {
        return {
          ok: false,
          status: 403,
          error: 'only the plan initiator or an admin can start backlog tasks',
        }
      }
      const rows = listPlanTickets(c.db, planId, {
        excludeTicketId: plan.planningTicketId,
        onlyLive: true,
      })
      const filter = opts.ticketIds?.length ? new Set(opts.ticketIds) : null
      const startedTicketIds: string[] = []
      for (const r of rows) {
        if (filter && !filter.has(r.id)) continue
        if (!isTicketBacklog(c.db, r.id)) continue
        setTicketBacklog(c.db, r.id, false)
        journal(c, 'ticket.started_from_backlog', { ticketId: r.id }, { by: opts.by.login, planId })
        if (tryStartDeferredTicket(c, r.id, 'started_from_backlog')) {
          startedTicketIds.push(r.id)
        }
        notePhase(c, r.id)
      }
      journal(
        c,
        'plan.backlog_started',
        {},
        { planId, by: opts.by.login, startedCount: startedTicketIds.length },
      )
      notePlanStatus(c, planId)
      c.notifyChange?.({ kind: 'plan', planId })
      return { ok: true, planId, startedTicketIds }
    },
  )
  if (!txRes.ok) return txRes
  return {
    ok: true,
    plan: getPlanDetail(c, txRes.planId)!,
    startedTicketIds: txRes.startedTicketIds,
  }
}

export function acceptPlan(
  c: Ctx,
  planRef: number | string,
  opts: {
    by: { login: string; admin: boolean }
    skipHookIds?: string[]
    approvedPlanHookIds?: string[]
  },
): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string } {
  const res = tx(
    c.db,
    (): { ok: true; id: number } | { ok: false; status: number; error: string } => {
      const id = resolvePlanId(c.db, planRef)
      if (!id) return { ok: false, status: 404, error: `no such plan ${planRef}` }
      const plan = getPlanById(c.db, id)!
      if (!opts.by.admin && plan.initiator !== opts.by.login) {
        return {
          ok: false,
          status: 403,
          error: 'only the plan initiator or an admin can accept this plan',
        }
      }
      const approvedPlanHookIds = (opts.approvedPlanHookIds ?? [])
        .map((s) => s.trim())
        .filter(Boolean)
      if (approvedPlanHookIds.length > 0 && !opts.by.admin) {
        return {
          ok: false,
          status: 403,
          error: 'only an admin can approve plan hooks',
        }
      }
      if (plan.status === PLAN_STATUS_CODE.cancelled || plan.status === PLAN_STATUS_CODE.archived) {
        return {
          ok: false,
          status: 409,
          error: `cannot accept a ${planStatusFromCode(plan.status)} plan`,
        }
      }
      if (plan.status === PLAN_STATUS_CODE.completed) {
        endLingeringPlanningTicketInTx(c, plan, 'plan_accepted', { allowWithPendingQuestion: true })
        return { ok: true, id }
      }
      const computed = computePlanStatusCode(c, id)
      if (
        plan.status !== PLAN_STATUS_CODE.pending_acceptance &&
        computed !== PLAN_STATUS_CODE.pending_acceptance
      ) {
        return { ok: false, status: 409, error: 'plan is not ready for acceptance yet' }
      }
      const now = c.now()
      const prev = planStatusFromCode(plan.status)
      const built = buildPlanCompletionSummary(c, plan, { completedAt: now })
      updatePlanCompletion(c.db, id, {
        status: PLAN_STATUS_CODE.completed,
        completionSummary: built.markdown,
        completedAt: now,
        updatedAt: now,
      })
      endLingeringPlanningTicketInTx(c, plan, 'plan_accepted', { allowWithPendingQuestion: true })
      dismissPendingAgentQuestionsForPlanInTx(c, id, 'plan_completed')
      dismissPendingHumanQuestionsForPlanInTx(c, id, 'plan_completed')
      archivePlanMemoriesInTx(c, id, 'plan_completed')
      const updatedPlan = getPlanById(c.db, id)!
      enqueuePlanHooksInTx(c, updatedPlan, 'plan.completed', {
        by: opts.by.login,
        skipHookIds: opts.skipHookIds,
        approvedPlanHookIds,
        allowApprove: opts.by.admin,
      })
      c.hooks?.onPlanClosed?.(c, id)
      journal(c, 'plan.accepted', {}, { planId: id, by: opts.by.login, from: prev })
      journal(c, 'plan.status_changed', {}, { planId: id, from: prev, to: 'completed' })
      c.notifyChange?.({ kind: 'plan', planId: id })
      return { ok: true, id }
    },
  )
  if (!res.ok) return res
  return { ok: true, plan: getPlanDetail(c, res.id)! }
}

export function cancelPlan(
  c: Ctx,
  planRef: number | string,
  opts: {
    stopRunningTickets?: boolean
    reason?: string
    by: { login: string; admin: boolean }
    skipHookIds?: string[]
    approvedPlanHookIds?: string[]
  },
): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string } {
  let liveTicketIds: string[] = []
  const txRes = tx(
    c.db,
    (): { ok: true; id: number } | { ok: false; status: number; error: string } => {
      const id = resolvePlanId(c.db, planRef)
      if (!id) return { ok: false, status: 404, error: `no such plan ${planRef}` }
      const plan = getPlanById(c.db, id)!
      if (!opts.by.admin && plan.initiator !== opts.by.login) {
        return {
          ok: false,
          status: 403,
          error: 'only the plan initiator or an admin can cancel this plan',
        }
      }
      const approvedPlanHookIds = (opts.approvedPlanHookIds ?? [])
        .map((s) => s.trim())
        .filter(Boolean)
      if (approvedPlanHookIds.length > 0 && !opts.by.admin) {
        return {
          ok: false,
          status: 403,
          error: 'only an admin can approve plan hooks',
        }
      }
      const prev = planStatusFromCode(plan.status)
      updatePlanStatus(c.db, id, PLAN_STATUS_CODE.cancelled, c.now())
      dismissPendingAgentQuestionsForPlanInTx(c, id, 'plan_cancelled')
      dismissPendingHumanQuestionsForPlanInTx(c, id, 'plan_cancelled')
      archivePlanMemoriesInTx(c, id, 'plan_cancelled')
      const updatedPlan = getPlanById(c.db, id)!
      enqueuePlanHooksInTx(c, updatedPlan, 'plan.cancelled', {
        by: opts.by.login,
        skipHookIds: opts.skipHookIds,
        approvedPlanHookIds,
        allowApprove: opts.by.admin,
      })
      c.hooks?.onPlanClosed?.(c, id)
      journal(
        c,
        'plan.cancelled',
        {},
        {
          planId: id,
          by: opts.by.login,
          from: prev,
          ...(opts.reason ? { reason: opts.reason } : {}),
        },
      )
      if (opts.stopRunningTickets) {
        liveTicketIds = listPlanTickets(c.db, id, { onlyLive: true }).map((r) => r.id)
      }
      c.notifyChange?.({ kind: 'plan', planId: id })
      return { ok: true, id }
    },
  )
  if (!txRes.ok) return txRes
  const planId = txRes.id
  for (const tid of liveTicketIds) {
    stopTicket(c, tid, opts.by, opts.reason ?? 'plan cancelled')
  }
  return { ok: true, plan: getPlanDetail(c, planId)! }
}

export function archivePlan(
  c: Ctx,
  planRef: number | string,
  by: { login: string; admin: boolean },
): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string } {
  const res = tx(
    c.db,
    (): { ok: true; id: number } | { ok: false; status: number; error: string } => {
      const id = resolvePlanId(c.db, planRef)
      if (!id) return { ok: false, status: 404, error: `no such plan ${planRef}` }
      const plan = getPlanById(c.db, id)!
      if (!by.admin && plan.initiator !== by.login) {
        return {
          ok: false,
          status: 403,
          error: 'only the plan initiator or an admin can archive this plan',
        }
      }
      const now = c.now()
      setPlanArchiveState(c.db, id, {
        status: PLAN_STATUS_CODE.archived,
        archivedAt: now,
        updatedAt: now,
      })
      dismissPendingAgentQuestionsForPlanInTx(c, id, 'plan_archived')
      dismissPendingHumanQuestionsForPlanInTx(c, id, 'plan_archived')
      archivePlanMemoriesInTx(c, id, 'plan_archived')
      c.hooks?.onPlanClosed?.(c, id)
      journal(c, 'plan.archived', {}, { planId: id, by: by.login })
      c.notifyChange?.({ kind: 'plan', planId: id })
      return { ok: true, id }
    },
  )
  if (!res.ok) return res
  return { ok: true, plan: getPlanDetail(c, res.id)! }
}

export function unarchivePlan(
  c: Ctx,
  planRef: number | string,
  by: { login: string; admin: boolean },
): { ok: true; plan: PlanDetailView } | { ok: false; status: number; error: string } {
  const res = tx(
    c.db,
    (): { ok: true; id: number } | { ok: false; status: number; error: string } => {
      const id = resolvePlanId(c.db, planRef)
      if (!id) return { ok: false, status: 404, error: `no such plan ${planRef}` }
      const plan = getPlanById(c.db, id)!
      if (!by.admin && plan.initiator !== by.login) {
        return {
          ok: false,
          status: 403,
          error: 'only the plan initiator or an admin can unarchive this plan',
        }
      }
      setPlanArchiveState(c.db, id, {
        status: PLAN_STATUS_CODE.pending_review,
        archivedAt: null,
        updatedAt: c.now(),
      })
      journal(c, 'plan.unarchived', {}, { planId: id, by: by.login })
      notePlanStatus(c, id)
      c.notifyChange?.({ kind: 'plan', planId: id })
      return { ok: true, id }
    },
  )
  if (!res.ok) return res
  return { ok: true, plan: getPlanDetail(c, res.id)! }
}

export function deletePlan(
  c: Ctx,
  planRef: number | string,
  opts: { by: { login: string; admin: boolean } },
):
  | { ok: true; deletedPlanId: number; slug: string }
  | { ok: false; status: number; error: string } {
  let livePlanningTicketId: string | undefined
  const res = tx(
    c.db,
    ():
      | { ok: true; deletedPlanId: number; slug: string }
      | { ok: false; status: number; error: string } => {
      const id = resolvePlanId(c.db, planRef)
      if (!id) return { ok: false, status: 404, error: `no such plan ${planRef}` }
      const plan = getPlanById(c.db, id)!
      if (!opts.by.admin && plan.initiator !== opts.by.login) {
        return {
          ok: false,
          status: 403,
          error: 'only the plan initiator or an admin can delete this plan',
        }
      }
      if (plan.status !== PLAN_STATUS_CODE.cancelled && plan.status !== PLAN_STATUS_CODE.archived) {
        if (hasActiveUnstoppedPlanExecutionTicket(c.db, id, plan.planningTicketId)) {
          return {
            ok: false,
            status: 409,
            error: 'cannot delete plan with active execution tickets; cancel it first',
          }
        }
      }

      if (plan.planningTicketId) {
        const pt = getPlanModeTicketLifecycle(c.db, plan.planningTicketId, id)
        if (pt && !pt.ended && !pt.archived) livePlanningTicketId = pt.id
      }

      // Clear FK references from tickets before deleting plan (PRAGMA foreign_keys = ON).
      unlinkTicketsFromPlan(c.db, id)

      deleteState(c.db, `plan_session_active:${id}`)
      deletePlanRow(c.db, id)
      journal(
        c,
        'plan.deleted',
        {},
        { planId: id, slug: plan.slug, title: plan.title, by: opts.by.login },
      )
      c.notifyChange?.({ kind: 'plan', planId: id })
      return { ok: true, deletedPlanId: id, slug: plan.slug }
    },
  )
  if (!res.ok) return res
  if (livePlanningTicketId) {
    stopTicket(c, livePlanningTicketId, opts.by, 'plan deleted')
  }
  return res
}

export function backfillPlanProjectIds(db: Db, projects: ProjectConfig[]): number {
  const pairs = projects
    .filter((p): p is ProjectConfig & { id: string } => Boolean(p.id))
    .map((p) => ({ id: p.id, name: p.name }))
  return backfillPlanProjectIdsRows(db, pairs)
}

export function renamePlanProject(
  db: Db,
  fromName: string,
  toName: string,
  projectId?: string,
): number {
  return renamePlanProjectRows(db, fromName, toName, projectId)
}

export function renamePlanOrchestratorRole(
  db: Db,
  fromName: string,
  toName: string,
  roleId?: string,
): number {
  return renamePlanOrchestratorRoleRows(db, fromName, toName, roleId)
}

export interface PlanActivityEntry {
  id: number
  planId: number
  turnId: string
  kind: string
  text: string
  at: number
}

export function appendPlanActivity(
  c: Ctx,
  planId: number,
  turnId: string,
  kind: string,
  text: string,
): number | undefined {
  const clean = text.trim()
  if (!clean) return undefined
  const id = insertPlanActivity(c.db, {
    planId,
    turnId,
    kind,
    text: clean.slice(0, 4000),
    at: c.now(),
  })
  c.notifyChange?.({ kind: 'plan_activity', planId })
  return id
}

export function readPlanActivity(db: Db, planId: number, after = 0): PlanActivityEntry[] {
  return listPlanActivityAfter(db, planId, after, 200)
}

const DECISION_HEADING = '## 决策记录'
const DECISION_HEADING_RE = /^## 决策记录(?:\s|$)/m

function isPlanUpdateChangeKind(raw: unknown): raw is PlanUpdateChangeKind {
  return typeof raw === 'string' && (PLAN_UPDATE_CHANGE_KINDS as readonly string[]).includes(raw)
}

function extractDecisionLogSpan(body: string): { start: number; end: number; text: string } | null {
  const match = DECISION_HEADING_RE.exec(body)
  if (!match) return null
  const start = match.index
  const tail = body.slice(start)
  const nextHeading = /\n##\s+/.exec(tail.slice(DECISION_HEADING.length))
  const end = nextHeading ? start + DECISION_HEADING.length + nextHeading.index : body.length
  const text = body.slice(start, end).trim()
  return text ? { start, end, text } : null
}

export function stripDecisionLogSection(body: string): string {
  const span = extractDecisionLogSpan(body)
  if (!span) return body
  const before = body.slice(0, span.start).replace(/\s+$/, '')
  const after = body.slice(span.end).replace(/^\s+/, '')
  if (before && after) return `${before}\n\n${after}`
  return before || after
}

export function preserveDecisionLogSection(prevBody: string, nextBody: string): string {
  if (DECISION_HEADING_RE.test(nextBody)) return nextBody
  const span = extractDecisionLogSpan(prevBody)
  if (!span) return nextBody
  const base = nextBody.replace(/\s+$/, '')
  return `${base}${base ? '\n\n' : ''}${span.text}\n`
}

function appendPlanChangeReceiptInTx(
  c: Ctx,
  row: Pick<PlanRecord, 'id' | 'slug' | 'orchestratorRole'>,
  opts: {
    slug?: string
    byRole?: string
    receipt: PlanChangeReceiptPayload
    text: string
    status?: 'waiting'
  },
): void {
  const slug = opts.slug ?? row.slug
  const speakerRole = opts.byRole ?? row.orchestratorRole ?? undefined
  appendConversation(
    c.db,
    c.now,
    {
      speaker: 'role',
      author: speakerRole ?? 'orchestrator',
      ...(speakerRole ? { role: speakerRole } : {}),
      planId: row.id,
      to: planConversationScope(row.id),
      origin: 'system',
      originMeta: {
        sourceKind: 'system',
        planId: row.id,
        planSlug: slug,
      },
      planChangeReceipt: opts.receipt,
      ...(opts.status ? { status: opts.status } : {}),
      text: opts.text,
    },
    c.notifyChange,
  )
}

export function updatePlanInExecution(
  c: Ctx,
  planId: number,
  patch: {
    title?: string
    slug?: string
    summary?: string
    bodyMarkdown?: string
    changeKind?: PlanUpdateChangeKind
    changeSummary?: string
    replaceBody?: boolean
  },
  byRole?: string,
): { ok: true; planId: number; version: number } | { ok: false; error: string } {
  return tx(c.db, () => {
    const row = getPlanById(c.db, planId)
    if (!row) return { ok: false, error: `no such plan ${planId}` }
    const status = planStatusFromCode(row.status)
    if (status === 'completed' || status === 'cancelled' || status === 'archived') {
      return { ok: false, error: `cannot modify plan in ${status} status` }
    }
    if (status === 'pending_acceptance') {
      return {
        ok: false,
        error:
          'cannot call update_plan while plan is in pending_acceptance awaiting human acceptance; do not mutate the plan document for post-execution replies, file cleanup/reverts, or status notes. Use notify() to reply, publish_artifact() for deliverables, save_memory() for notes, or patch_plan_step() + execute_steps()/continue_task() if the human requested rework (which returns the plan to executing).',
      }
    }
    const isLive = status === 'executing' || status === 'needs_attention'
    const changeSummary = String(patch.changeSummary ?? '').trim()
    if (isLive) {
      if (!isPlanUpdateChangeKind(patch.changeKind)) {
        return {
          ok: false,
          error: `changeKind is required when updating an executing/needs_attention plan (valid: ${PLAN_UPDATE_CHANGE_KINDS.join(', ')}). Do not call update_plan for progress/status syncs, step completions, file reverts/cleanups, or Q&A replies — use notify(), save_memory(), publish_artifact(), or patch_plan_step() instead.`,
        }
      }
      if (!changeSummary) {
        return {
          ok: false,
          error: 'changeSummary is required when updating an executing or needs_attention plan',
        }
      }
    }
    const updatedFields: string[] = []
    const title = patch.title !== undefined ? String(patch.title).trim() : row.title
    if (!title) return { ok: false, error: 'plan title cannot be empty' }
    if (patch.title !== undefined && title !== row.title) updatedFields.push('title')
    const summary = patch.summary !== undefined ? String(patch.summary).trim() : row.summary
    if (patch.summary !== undefined && summary !== row.summary) updatedFields.push('summary')
    const bodyMarkdown =
      patch.bodyMarkdown !== undefined
        ? preserveDecisionLogSection(row.bodyMarkdown, String(patch.bodyMarkdown))
        : row.bodyMarkdown
    if (patch.bodyMarkdown !== undefined && bodyMarkdown !== row.bodyMarkdown)
      updatedFields.push('bodyMarkdown')
    let slug = row.slug
    if (patch.slug !== undefined && patch.slug.trim()) {
      slug = generatePlanSlug(c.db, patch.slug.trim(), planId)
      if (slug !== row.slug) updatedFields.push('slug')
    }
    if (isLive && updatedFields.length === 0) {
      return {
        ok: false,
        error:
          'no plan fields changed; pass at least one modified title, slug, summary, or bodyMarkdown (do not call update_plan for status notes)',
      }
    }
    if (isLive && patch.bodyMarkdown !== undefined && !patch.replaceBody) {
      const prevCoreLen = stripDecisionLogSection(row.bodyMarkdown).trim().length
      const nextCoreLen = stripDecisionLogSection(bodyMarkdown).trim().length
      if (prevCoreLen >= 300 && nextCoreLen < Math.floor(prevCoreLen * 0.5)) {
        return {
          ok: false,
          error: `bodyMarkdown would shrink the approved Plan specification from ${prevCoreLen} to ${nextCoreLen} chars; do not overwrite the Plan specification with a brief status note (use notify() for replies and save_memory() for notes). Revise the relevant sections in place, or pass replaceBody: true only for an intentional full rewrite.`,
        }
      }
    }
    const nextVersion = isLive ? row.version + 1 : row.version
    const now = c.now()
    updatePlanMetaAndBodyRow(c.db, planId, {
      slug,
      title,
      summary,
      bodyMarkdown,
      version: nextVersion,
      updatedAt: now,
    })
    journal(
      c,
      'plan.updated',
      {},
      {
        planId,
        version: nextVersion,
        ...(byRole ? { byRole } : {}),
        ...(isLive && patch.changeKind ? { changeKind: patch.changeKind } : {}),
        ...(changeSummary ? { changeSummary } : {}),
      },
    )
    if (isLive && changeSummary) {
      appendPlanChangeReceiptInTx(c, row, {
        slug,
        byRole,
        receipt: {
          planId,
          slug,
          version: nextVersion,
          changeSummary,
          updatedFields,
        },
        text: `计划已更新至 v${nextVersion}：${changeSummary}`,
      })
    }
    c.notifyChange?.({ kind: 'plan', planId })
    return { ok: true, planId, version: nextVersion }
  })
}

export function patchPlanStepInExecution(
  c: Ctx,
  planId: number,
  stepKey: string,
  patch: { title?: string; description?: string; role?: string | null; dependsOn?: string[] },
  changeSummary?: string,
  byRole?: string,
): { ok: true; planId: number; version: number } | { ok: false; error: string } {
  return tx(c.db, () => {
    const row = getPlanById(c.db, planId)
    if (!row) return { ok: false, error: `no such plan ${planId}` }
    const status = planStatusFromCode(row.status)
    if (status === 'completed' || status === 'cancelled' || status === 'archived') {
      return { ok: false, error: `cannot patch steps in ${status} status` }
    }
    const isLive =
      status === 'executing' || status === 'needs_attention' || status === 'pending_acceptance'
    const cleanSummary = String(changeSummary ?? '').trim()
    if (isLive && !cleanSummary) {
      return {
        ok: false,
        error: 'changeSummary is required when patching plan steps during execution',
      }
    }
    const { rows, depsByStepId } = listPlanStepsWithDeps(c.db, planId)
    const existing = rows.find((r) => r.stepKey === stepKey)
    if (existing?.ticketId) {
      return {
        ok: false,
        error: `step "${stepKey}" is already expanded into ticket ${existing.ticketId}; cannot mutate expanded step`,
      }
    }
    let nextSteps: PlanStepInput[]
    let stepChangeLabel: string
    if (existing) {
      nextSteps = rows.map((r) => {
        const curDeps = depsByStepId.get(r.id) ?? []
        if (r.stepKey !== stepKey) {
          return {
            stepKey: r.stepKey,
            title: r.title,
            description: r.description,
            role: r.role,
            dependsOn: curDeps,
          }
        }
        return {
          stepKey: r.stepKey,
          title: patch.title !== undefined ? patch.title : r.title,
          description: patch.description !== undefined ? patch.description : r.description,
          role: patch.role !== undefined ? patch.role : r.role,
          dependsOn: patch.dependsOn !== undefined ? patch.dependsOn : curDeps,
        }
      })
      stepChangeLabel = `~ ${stepKey}: ${patch.title ?? existing.title}`
    } else {
      if (!patch.title?.trim())
        return {
          ok: false,
          error: `step "${stepKey}" not found; provide title to append a new step`,
        }
      nextSteps = [
        ...rows.map((r) => ({
          stepKey: r.stepKey,
          title: r.title,
          description: r.description,
          role: r.role,
          dependsOn: depsByStepId.get(r.id) ?? [],
        })),
        {
          stepKey,
          title: patch.title.trim(),
          description: patch.description ?? '',
          role: patch.role ?? null,
          dependsOn: patch.dependsOn ?? [],
        },
      ]
      stepChangeLabel = `+ ${stepKey}: ${patch.title.trim()}`
    }

    const validRoles = new Set(c.roles.map((r) => r.name))
    const validated = validatePlanSteps(nextSteps, validRoles)
    if (!validated.ok) return validated
    const written = replacePlanStepsAndDeps(c.db, planId, validated.steps, true)
    if (!written.ok) return written
    const nextVersion = isLive ? row.version + 1 : row.version
    const now = c.now()
    touchPlanUpdatedAt(c.db, planId, now, nextVersion)
    if (status === 'pending_acceptance' && countPlanSteps(c.db, planId, 'unexpanded') > 0) {
      updatePlanStatus(c.db, planId, PLAN_STATUS_CODE.executing, now)
      journal(c, 'plan.status_changed', {}, { planId, from: 'pending_acceptance', to: 'executing' })
    }
    notePlanStatus(c, planId)
    journal(
      c,
      'plan.step_patched',
      {},
      {
        planId,
        stepKey,
        version: nextVersion,
        ...(cleanSummary ? { changeSummary: cleanSummary } : {}),
      },
    )
    if (isLive && cleanSummary) {
      appendPlanChangeReceiptInTx(c, row, {
        byRole,
        receipt: {
          planId,
          slug: row.slug,
          version: nextVersion,
          changeSummary: cleanSummary,
          updatedFields: ['steps'],
          stepsChanged: [stepChangeLabel],
        },
        text: `计划步骤已更新至 v${nextVersion}：${cleanSummary}`,
      })
    }
    c.notifyChange?.({ kind: 'plan', planId })
    return { ok: true, planId, version: nextVersion }
  })
}

export function requestPlanReapproval(
  c: Ctx,
  planId: number,
  args: { reason: string; changeSummary?: string; byRole?: string },
): { ok: true; planId: number; version: number } | { ok: false; error: string } {
  const reason = String(args.reason ?? '').trim()
  if (!reason) return { ok: false, error: 'reason is required for request_plan_reapproval' }
  const changeSummary = String(args.changeSummary ?? reason).trim()
  return tx(c.db, () => {
    const row = getPlanById(c.db, planId)
    if (!row) return { ok: false, error: `no such plan ${planId}` }
    const status = planStatusFromCode(row.status)
    if (status !== 'executing' && status !== 'needs_attention' && status !== 'pending_acceptance') {
      return { ok: false, error: `cannot request re-approval from ${status} status` }
    }
    const nextVersion = row.version + 1
    const now = c.now()
    setPlanPendingReapproval(c.db, planId, {
      status: PLAN_STATUS_CODE.pending_review,
      reason,
      version: nextVersion,
      updatedAt: now,
    })
    clearSnoozeInTx(c, 'plan', String(planId), {
      ...(args.byRole ? { by: args.byRole } : {}),
      reason: 'plan_escalation',
    })
    journal(
      c,
      'plan.reapproval_requested',
      {},
      {
        planId,
        version: nextVersion,
        reason,
        ...(args.byRole ? { byRole: args.byRole } : {}),
      },
    )
    const speakerRole = args.byRole ?? row.orchestratorRole ?? undefined
    appendPlanChangeReceiptInTx(c, row, {
      byRole: args.byRole,
      receipt: {
        planId,
        slug: row.slug,
        version: nextVersion,
        changeSummary,
        updatedFields: ['status', 'bodyMarkdown'],
        reapprovalRequired: true,
      },
      status: 'waiting',
      text: `重大变更待重审（v${nextVersion}）：${reason}`,
    })
    const card = buildPlanCard(c, planId)
    appendConversation(
      c.db,
      c.now,
      {
        speaker: 'role',
        author: speakerRole ?? 'orchestrator',
        ...(speakerRole ? { role: speakerRole } : {}),
        planId,
        to: 'main',
        origin: 'forwarded',
        originMeta: {
          sourceKind: 'plan',
          planId,
          planSlug: row.slug,
          ...(speakerRole ? { role: speakerRole } : {}),
        },
        status: 'waiting',
        ...(card ? { planCard: card } : {}),
        text: `计划「${row.title}」（@plan:${row.slug}）出现重大变更，需要重新审批后继续：${reason}`,
      },
      c.notifyChange,
    )
    enqueuePlanExternalReply(
      c,
      planId,
      `计划「${row.title}」（@plan:${row.slug}）出现重大变更（v${nextVersion}），需要重新审批后继续：${reason}\n\n请回复「批准执行」以继续，或直接回复修改意见。`,
    )
    c.notifyChange?.({ kind: 'plan', planId })
    return { ok: true, planId, version: nextVersion }
  })
}

export function completePlanForAcceptance(
  c: Ctx,
  planId: number,
  args: { completionSummary: string; byRole?: string },
): { ok: true; planId: number } | { ok: false; error: string } {
  const summary = String(args.completionSummary ?? '').trim()
  if (!summary) return { ok: false, error: 'completionSummary is required' }
  return tx(c.db, () => {
    const row = getPlanById(c.db, planId)
    if (!row) return { ok: false, error: `no such plan ${planId}` }
    const status = planStatusFromCode(row.status)
    if (status !== 'executing' && status !== 'needs_attention') {
      return { ok: false, error: `cannot submit for acceptance from ${status} status` }
    }
    const now = c.now()
    updatePlanCompletion(c.db, planId, {
      status: PLAN_STATUS_CODE.pending_acceptance,
      completionSummary: summary,
      completedAt: now,
      updatedAt: now,
    })
    dismissPendingAgentQuestionsForPlanInTx(c, planId, 'plan_pending_acceptance')
    clearSnoozeInTx(c, 'plan', String(planId), {
      ...(args.byRole ? { by: args.byRole } : {}),
      reason: 'plan_escalation',
    })
    journal(c, 'plan.status_changed', {}, { planId, from: status, to: 'pending_acceptance' })
    const speakerRole = args.byRole ?? row.orchestratorRole ?? undefined
    const card = buildPlanCard(c, planId)
    const planDiffTargets = collectPlanDiffTargetsFromDb(c, row)
    const diffUiLinks =
      planDiffTargets.length > 0
        ? [
            {
              kind: 'open_diff' as const,
              label:
                planDiffTargets.length === 1
                  ? `查看 Diff · ${planDiffTargets[0].label || basename(planDiffTargets[0].repoPath)}`
                  : `查看 Diff (${planDiffTargets.length} 个仓库)`,
              payload: {
                targets: planDiffTargets,
                rootPath: planDiffTargets[0].repoPath,
                planId,
              },
            },
          ]
        : []
    appendConversation(
      c.db,
      c.now,
      {
        speaker: 'role',
        author: speakerRole ?? 'orchestrator',
        ...(speakerRole ? { role: speakerRole } : {}),
        planId,
        to: 'main',
        origin: 'forwarded',
        originMeta: {
          sourceKind: 'plan',
          planId,
          planSlug: row.slug,
          ...(speakerRole ? { role: speakerRole } : {}),
        },
        status: 'waiting',
        ...(card ? { planCard: card } : {}),
        ...(diffUiLinks.length > 0 ? { uiLinks: diffUiLinks } : {}),
        text: `计划「${row.title}」（@plan:${row.slug}）已就绪等待验收：${summary.slice(0, 260)}`,
      },
      c.notifyChange,
    )
    enqueuePlanExternalReply(
      c,
      planId,
      `计划「${row.title}」（@plan:${row.slug}）已就绪等待验收：${summary.slice(0, 600)}\n\n请回复「验收通过」以结项，或直接回复需要调整的地方。`,
    )
    c.notifyChange?.({ kind: 'plan', planId })
    return { ok: true, planId }
  })
}

export const PLAN_ARTIFACT_KINDS: PlanArtifactKind[] = [
  'document',
  'report',
  'pr',
  'diff',
  'file',
  'link',
]

export interface PublishPlanArtifactInput {
  key?: string
  kind?: PlanArtifactKind
  title?: string
  body?: string
  pr?: string
  filePath?: string
  links?: string[]
  diff?: GitDiffTarget
  diffs?: GitDiffTarget[]
  ticketId?: string
  reportId?: number
}

function mergeDiffTargets(
  curatedRows: readonly PlanArtifactRecord[],
  executionArtifacts: readonly DeliverableView[],
): GitDiffTarget[] {
  const out: GitDiffTarget[] = []
  const seen = new Set<string>()
  const push = (t: GitDiffTarget) => {
    const k = diffTargetDedupeKey(t)
    if (seen.has(k)) return
    seen.add(k)
    out.push(t)
  }
  for (const row of curatedRows) {
    for (const t of row.diffTargets ?? []) push(t)
  }
  for (const art of executionArtifacts) {
    for (const t of art.diffTargets ?? []) push(t)
  }
  return out
}

function collectPlanDiffTargetsFromDb(
  c: Pick<Ctx, 'db' | 'now'>,
  row: Pick<PlanRecord, 'id' | 'slug' | 'title' | 'projectName' | 'projectId' | 'planningTicketId'>,
): GitDiffTarget[] {
  const curatedRows = listPlanArtifacts(c.db, row.id)
  const ticketRows = listPlanTickets(c.db, row.id)
  const execTicketIds = (
    row.planningTicketId ? ticketRows.filter((t) => t.id !== row.planningTicketId) : ticketRows
  ).map((t) => t.id)
  const executionArtifacts = collectPlanExecutionArtifacts(c, row, execTicketIds, curatedRows)
  return mergeDiffTargets(curatedRows, executionArtifacts)
}

export async function publishPlanArtifact(
  c: Ctx,
  planId: number,
  args: PublishPlanArtifactInput & { byRole?: string },
): Promise<{ ok: true; artifact: PlanArtifactRecord } | { ok: false; error: string }> {
  const plan = getPlanById(c.db, planId)
  if (!plan) return { ok: false, error: `no such plan ${planId}` }
  const planStatus = planStatusFromCode(plan.status)
  if (planStatus === 'cancelled' || planStatus === 'archived') {
    return { ok: false, error: `cannot publish artifact on ${planStatus} plan ${planId}` }
  }
  if (args.kind !== undefined && !PLAN_ARTIFACT_KINDS.includes(args.kind)) {
    return {
      ok: false,
      error: `invalid artifact kind "${args.kind}"; valid kinds: ${PLAN_ARTIFACT_KINDS.join(', ')}`,
    }
  }

  let sourceTicketId = args.ticketId?.trim() || undefined
  const sourceReportId =
    typeof args.reportId === 'number' && Number.isFinite(args.reportId)
      ? Math.floor(args.reportId)
      : undefined
  let reportTitle: string | undefined
  let reportBody: string | undefined
  let reportPr: string | undefined
  let reportLinks: string[] = []
  let reportDiffTargets: GitDiffTarget[] = []

  if (sourceReportId !== undefined) {
    const repRow = getReportWithTicketPlan(c.db, sourceReportId)
    if (!repRow) return { ok: false, error: `no such report ${sourceReportId}` }
    if (repRow.planId !== planId) {
      return { ok: false, error: `report ${sourceReportId} does not belong to plan ${planId}` }
    }
    if (sourceTicketId && sourceTicketId !== repRow.ticketId) {
      return {
        ok: false,
        error: `report ${sourceReportId} belongs to ticket ${repRow.ticketId}, not ${sourceTicketId}`,
      }
    }
    sourceTicketId = repRow.ticketId
    try {
      const parsed = JSON.parse(repRow.data) as Report
      reportTitle =
        typeof parsed.deliverable?.title === 'string'
          ? parsed.deliverable.title.trim() || undefined
          : undefined
      reportBody =
        (typeof parsed.deliverable?.body === 'string' && parsed.deliverable.body.trim()) ||
        (typeof parsed.summary === 'string' && parsed.summary.trim()) ||
        undefined
      reportPr = typeof parsed.pr === 'string' ? parsed.pr.trim() || undefined : undefined
      reportLinks = Array.isArray(parsed.deliverable?.links)
        ? parsed.deliverable!.links.map((x) => String(x).trim()).filter(Boolean)
        : []
      reportDiffTargets = Array.isArray(parsed.diffTargets) ? parsed.diffTargets : []
    } catch {
      // Ignore malformed JSON; caller fields may still supply explicit metadata.
    }
  } else if (sourceTicketId !== undefined) {
    const tRow = getTicketScopeRow(c.db, sourceTicketId)
    if (!tRow) return { ok: false, error: `no such ticket ${sourceTicketId}` }
    if (tRow.planId !== planId) {
      return { ok: false, error: `ticket ${sourceTicketId} does not belong to plan ${planId}` }
    }
  }

  let ticketRole: string | undefined
  let ticketWorkspacePath: string | undefined
  if (sourceTicketId) {
    const ticketRow = getTicketScopeRow(c.db, sourceTicketId)
    if (ticketRow?.placement) {
      try {
        const p = JSON.parse(ticketRow.placement) as TicketPlacement
        ticketRole = p.role
        if (p.workspace?.kind === 'local' && p.workspace.path) {
          ticketWorkspacePath = p.workspace.path
        }
      } catch {
        // ignore malformed placement
      }
    }
  }

  let resolvedFilePath: string | undefined
  if (args.filePath?.trim()) {
    const allowedRoots: string[] = []
    const resolvedProj = resolvePlanProject(c, plan)
    const proj = findProjectByRef(c.projects, {
      id: resolvedProj.projectId,
      name: resolvedProj.projectName,
    })
    if (proj?.kind === 'local' && proj.path) {
      allowedRoots.push(resolve(expandHome(proj.path)))
    }
    if (ticketWorkspacePath) {
      allowedRoots.push(resolve(expandHome(ticketWorkspacePath)))
    }
    if (allowedRoots.length === 0) {
      return {
        ok: false,
        error: 'filePath cannot be resolved: plan/ticket has no local workspace root',
      }
    }
    const rawFile = expandHome(args.filePath.trim())
    const candidate = rawFile.startsWith('/') ? resolve(rawFile) : resolve(allowedRoots[0], rawFile)
    let isRegularFile = false
    try {
      isRegularFile = (await stat(candidate)).isFile()
    } catch {
      isRegularFile = false
    }
    if (!isRegularFile) {
      return { ok: false, error: `file not found or not a regular file: ${args.filePath.trim()}` }
    }
    let realTarget: string
    try {
      realTarget = await realpath(candidate)
    } catch {
      return { ok: false, error: `file not found or not a regular file: ${args.filePath.trim()}` }
    }
    let contained = false
    for (const root of allowedRoots) {
      try {
        const realRoot = await realpath(root)
        if (realTarget === realRoot || realTarget.startsWith(realRoot + sep)) {
          contained = true
          break
        }
      } catch {
        // Ignore missing root.
      }
    }
    if (!contained) {
      return {
        ok: false,
        error: `filePath "${args.filePath.trim()}" is outside allowed project/workspace roots`,
      }
    }
    resolvedFilePath = realTarget
  }

  const rawDiffList = [
    ...(args.diff ? [args.diff] : []),
    ...(Array.isArray(args.diffs) ? args.diffs : []),
    ...reportDiffTargets,
  ]
  const verifiedDiffRes = await verifyGitDiffTargets(rawDiffList)
  const verifiedDiffs = verifiedDiffRes.verified
  if (rawDiffList.length > 0 && verifiedDiffs.length === 0) {
    return {
      ok: false,
      error: `invalid diff targets: ${verifiedDiffRes.errors.join('; ') || 'check repoPath and branch refs'}`,
    }
  }
  if (verifiedDiffRes.errors.length > 0 && (args.diff || args.diffs?.length)) {
    return {
      ok: false,
      error: `invalid diff targets: ${verifiedDiffRes.errors.join('; ')}`,
    }
  }

  const diffTitleFallback =
    verifiedDiffs.length === 1
      ? verifiedDiffs[0].label || basename(verifiedDiffs[0].repoPath)
      : verifiedDiffs.length > 1
        ? `代码变更 (${verifiedDiffs.length} 个仓库)`
        : ''
  const title = (
    args.title?.trim() ||
    reportTitle ||
    (resolvedFilePath ? basename(resolvedFilePath) : '') ||
    diffTitleFallback
  ).trim()
  const body = args.body !== undefined ? args.body.trim() || null : (reportBody ?? null)
  const pr = args.pr !== undefined ? args.pr.trim() || null : (reportPr ?? null)
  const links = [
    ...new Set(
      [...(args.links ?? []), ...reportLinks].map((s) => String(s).trim()).filter(Boolean),
    ),
  ]

  if (!title) {
    return {
      ok: false,
      error: 'title is required (or provide reportId/filePath/diff/diffs with a title)',
    }
  }
  if (!body && !pr && !resolvedFilePath && links.length === 0 && verifiedDiffs.length === 0) {
    return {
      ok: false,
      error: 'artifact must provide at least one of body, pr, diff/diffs, filePath, or links',
    }
  }

  const kind: PlanArtifactKind =
    args.kind ??
    (pr
      ? 'pr'
      : verifiedDiffs.length > 0
        ? 'diff'
        : resolvedFilePath
          ? 'file'
          : !body && links.length > 0
            ? 'link'
            : 'document')

  let key: string
  if (args.key !== undefined) {
    const trimmed = args.key.trim()
    if (!trimmed || trimmed.length > 128) {
      return { ok: false, error: 'artifact key must be 1..128 characters' }
    }
    key = trimmed
  } else if (pr) {
    key = `pr:${normalizePrUrl(pr)}`
  } else if (verifiedDiffs.length > 0) {
    key = `diff:${slugifyText(verifiedDiffs[0].key || verifiedDiffs[0].label || basename(verifiedDiffs[0].repoPath))}`
  } else if (sourceReportId !== undefined) {
    key = `report:${sourceReportId}`
  } else if (resolvedFilePath) {
    key = `file:${resolvedFilePath}`
  } else {
    const ascii = title
      .toLowerCase()
      .replace(/[^a-z0-9_-]+/g, '-')
      .replace(/^-+|-+$/g, '')
      .replace(/-{2,}/g, '-')
      .slice(0, 64)
    key = ascii || `artifact-${createHash('sha1').update(title).digest('hex').slice(0, 8)}`
  }

  const role = ticketRole ?? args.byRole ?? plan.orchestratorRole ?? plan.authorRole ?? null
  return tx(c.db, () => {
    const latestPlan = getPlanById(c.db, planId)
    if (!latestPlan) return { ok: false as const, error: `no such plan ${planId}` }
    const latestStatus = planStatusFromCode(latestPlan.status)
    if (latestStatus === 'cancelled' || latestStatus === 'archived') {
      return {
        ok: false as const,
        error: `cannot publish artifact on ${latestStatus} plan ${planId}`,
      }
    }
    const at = c.now()
    const record = upsertPlanArtifact(c.db, {
      planId,
      key,
      kind,
      title,
      body,
      pr,
      filePath: resolvedFilePath ?? null,
      links,
      ...(verifiedDiffs.length > 0 ? { diffTargets: verifiedDiffs } : {}),
      sourceTicketId: sourceTicketId ?? null,
      sourceReportId: sourceReportId ?? null,
      role,
      at,
    })
    journal(
      c,
      'plan.artifact_published',
      { ...(sourceTicketId ? { ticketId: sourceTicketId } : {}) },
      { planId, key, kind, ...(sourceReportId !== undefined ? { reportId: sourceReportId } : {}) },
    )
    c.notifyChange?.({ kind: 'plan', planId })
    return { ok: true as const, artifact: record }
  })
}

export function removePlanArtifact(
  c: Ctx,
  planId: number,
  key: string,
): { ok: true; planId: number; key: string } | { ok: false; error: string } {
  const plan = getPlanById(c.db, planId)
  if (!plan) return { ok: false, error: `no such plan ${planId}` }
  const trimmedKey = key.trim()
  if (!trimmedKey) return { ok: false, error: 'artifact key is required' }
  const removed = tx(c.db, () => {
    const ok = deletePlanArtifact(c.db, planId, trimmedKey)
    if (!ok) return false
    journal(c, 'plan.artifact_removed', {}, { planId, key: trimmedKey })
    c.notifyChange?.({ kind: 'plan', planId })
    return true
  })
  if (!removed) {
    return { ok: false, error: `no curated artifact with key "${trimmedKey}" in plan ${planId}` }
  }
  return { ok: true, planId, key: trimmedKey }
}

// --- Read Views & Context Injection ---

function collectPlanExecutionArtifacts(
  c: Pick<Ctx, 'db' | 'now'>,
  row: Pick<PlanRecord, 'id' | 'slug' | 'title' | 'projectName' | 'projectId'>,
  execTicketIds: string[],
  curatedRowsArg?: PlanArtifactRecord[],
  opts?: { includeBody?: boolean },
): DeliverableView[] {
  const includeBody = opts?.includeBody !== false
  const curatedRows = curatedRowsArg ?? listPlanArtifacts(c.db, row.id, { includeBody })
  const titleKeys = curatedRows
    .map((r) => r.sourceTicketId)
    .filter((id): id is string => Boolean(id))
    .map((id) => `ticket_title:${id}`)
  const titleState =
    titleKeys.length > 0 ? getStatesByKeys(c.db, titleKeys) : new Map<string, string>()
  const curatedViews = curatedRows.map((r) =>
    planArtifactToDeliverableView(
      c.db,
      r,
      {
        id: row.id,
        slug: row.slug,
        title: row.title,
        project: row.projectName,
        projectId: row.projectId,
      },
      titleState,
    ),
  )
  const ticketDeliverables = deliverablesForTickets(c, execTicketIds, { includeBody })
  return projectDeliverableViews(
    combineCuratedAndTicketDeliverables(curatedRows, curatedViews, ticketDeliverables, {
      curatedHidesUntyped: true,
      db: includeBody ? undefined : c.db,
    }),
    includeBody,
  )
}

function hasPlanCompletionSummary(
  hasCompletionSummary: boolean,
  status: PlanStatus,
  totalExecTasks: number,
  completedExecTasks: number,
): boolean {
  return Boolean(
    hasCompletionSummary ||
    status === 'pending_acceptance' ||
    status === 'completed' ||
    (status === 'archived' && totalExecTasks > 0 && completedExecTasks === totalExecTasks),
  )
}

function planRecordToSummaryRow(row: PlanRecord): PlanSummaryRow {
  return {
    id: row.id,
    sessionId: row.sessionId,
    slug: row.slug,
    title: row.title,
    summary: row.summary,
    hasBodyMarkdown: Boolean(row.bodyMarkdown.trim()),
    status: row.status,
    projectId: row.projectId,
    projectName: row.projectName,
    authorRole: row.authorRole,
    orchestratorRoleId: row.orchestratorRoleId,
    orchestratorRole: row.orchestratorRole,
    pendingReapprovalReason: row.pendingReapprovalReason,
    planningTicketId: row.planningTicketId,
    initiator: row.initiator,
    version: row.version,
    syncToProjectFile: row.syncToProjectFile,
    hasCompletionSummary: Boolean(row.completionSummary?.trim()),
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
    archivedAt: row.archivedAt,
  }
}

interface PlanSummaryPreload {
  stepsByPlan: Map<number, { id: number; role: string | null; ticketId: string | null }[]>
  ticketsByPlan: Map<number, ReturnType<typeof listPlanTickets>>
  phases: Map<string, Phase>
  state: Map<string, string>
  pendingPlanCardIds: Set<number>
  activeSnoozes: Map<string, number>
  curatedByPlan: Map<number, PlanArtifactCountRow[]>
  ticketDeliverableItems: Map<string, DeliverableCountItem[]>
  ticketArtifactCountByPlan?: Map<number, number>
}

function buildPlanSummary(
  c: Pick<Ctx, 'db' | 'now'> & { projects?: ProjectConfig[]; roles?: RoleConfig[] },
  row: PlanSummaryRow,
  preload?: PlanSummaryPreload,
): PlanSummaryView {
  const steps = preload
    ? (preload.stepsByPlan.get(row.id) ?? [])
    : listPlanStepRolesAndTickets(c.db, row.id)
  const execRows = preload
    ? (preload.ticketsByPlan.get(row.id) ?? [])
    : listPlanTickets(c.db, row.id, { excludeTicketId: row.planningTicketId })

  let completedTaskCount = 0
  let backlogTaskCount = 0
  let needsAttentionCount = 0
  const roleSet = new Set<string>()
  if (row.authorRole) roleSet.add(row.authorRole)
  for (const s of steps) {
    if (s.role) roleSet.add(s.role)
  }

  for (const t of execRows) {
    const phase = preload
      ? (preload.phases.get(t.id) ?? phaseOf(c, t.id, t.ended, t.archived))
      : phaseOf(c, t.id, t.ended, t.archived)
    if (t.ended || t.archived) completedTaskCount++
    else if (preload ? preload.state.has(`ticket_backlog:${t.id}`) : isTicketBacklog(c.db, t.id))
      backlogTaskCount++
    if (phase.startsWith('person/')) needsAttentionCount++
    const p = t.placement ? (JSON.parse(t.placement) as { role?: string }) : undefined
    if (p?.role) roleSet.add(p.role)
  }
  const status = planStatusFromCode(row.status)
  const hasSummary = hasPlanCompletionSummary(
    row.hasCompletionSummary,
    status,
    execRows.length,
    completedTaskCount,
  )
  const execTicketIds = execRows.map((t) => t.id)
  const ticketArtifactCount =
    preload?.ticketArtifactCountByPlan?.get(row.id) ??
    (preload
      ? countPlanExecutionArtifactsFromBatch(
          preload.curatedByPlan.get(row.id) ?? [],
          execTicketIds,
          preload.ticketDeliverableItems,
          { db: c.db },
        )
      : collectPlanExecutionArtifacts(c, row, execTicketIds).length)
  const artifactCount = (hasSummary ? 1 : 0) + (row.hasBodyMarkdown ? 1 : 0) + ticketArtifactCount

  const resolvedProj = resolvePlanProject(c, row)
  const resolvedOrch = c.roles?.length
    ? findRoleByRef(c.roles, { id: row.orchestratorRoleId, name: row.orchestratorRole })
    : undefined
  const effectiveOrchId = resolvedOrch?.id ?? row.orchestratorRoleId ?? undefined
  const effectiveOrchName = resolvedOrch?.name ?? row.orchestratorRole ?? undefined
  const sessionActive = preload
    ? preload.state.has(`plan_session_active:${row.id}`) || preload.pendingPlanCardIds.has(row.id)
    : Boolean(
        hasState(c.db, `plan_session_active:${row.id}`) || hasPendingPlanCardEffect(c.db, row.id),
      )
  const snoozedUntil = preload
    ? preload.activeSnoozes.get(`plan:${row.id}`)
    : activeSnoozeUntil(c.db, c.now(), 'plan', String(row.id))
  return {
    id: row.id,
    sessionId: row.sessionId ?? `plan_sess_${row.id}`,
    sessionActive,
    slug: row.slug,
    title: row.title,
    summary: row.summary,
    status,
    ...(resolvedProj.projectId ? { projectId: resolvedProj.projectId } : {}),
    ...(resolvedProj.projectName ? { project: resolvedProj.projectName } : {}),
    ...(row.authorRole ? { authorRole: row.authorRole } : {}),
    ...(effectiveOrchId ? { orchestratorRoleId: effectiveOrchId } : {}),
    ...(effectiveOrchName ? { orchestratorRole: effectiveOrchName } : {}),
    ...(row.pendingReapprovalReason
      ? { pendingReapprovalReason: row.pendingReapprovalReason }
      : {}),
    ...(row.planningTicketId ? { planningTicketId: row.planningTicketId } : {}),
    initiator: row.initiator,
    version: row.version,
    syncToProjectFile: row.syncToProjectFile,
    stepCount: steps.length,
    expandedStepCount: steps.filter((s) => !!s.ticketId).length,
    completedTaskCount,
    totalTaskCount: execRows.length,
    backlogTaskCount,
    needsAttentionCount,
    artifactCount,
    roles: [...roleSet],
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
    ...(typeof row.archivedAt === 'number' ? { archivedAt: row.archivedAt } : {}),
    ...(typeof snoozedUntil === 'number' ? { snoozedUntil } : {}),
  }
}

export function listPlans(
  c: Pick<Ctx, 'db' | 'now'> & { projects?: ProjectConfig[]; roles?: RoleConfig[] },
  opts?: {
    projectId?: string
    project?: string
    status?: PlanStatus
    includeArchived?: boolean
    initiator?: string
  },
): PlanSummaryView[] {
  let matchedProjectId: string | undefined
  let matchedProjectName: string | undefined
  if (opts?.projectId || opts?.project) {
    const matched = c.projects?.length
      ? findProjectByRef(c.projects, { id: opts.projectId, name: opts.project })
      : undefined
    if (matched?.id) {
      matchedProjectId = matched.id
      matchedProjectName = matched.name
    }
  }
  const rows = listPlanSummaryRows(c.db, {
    ...(matchedProjectId && matchedProjectName
      ? { matchedProjectId, matchedProjectName }
      : {
          ...(opts?.projectId ? { projectId: opts.projectId } : {}),
          ...(opts?.project ? { projectName: opts.project } : {}),
        }),
    ...(opts?.status
      ? { statusCode: planStatusToCode(opts.status) }
      : !opts?.includeArchived
        ? { excludeStatusCode: PLAN_STATUS_CODE.archived }
        : {}),
    ...(opts?.initiator !== undefined ? { initiator: opts.initiator } : {}),
  })
  if (rows.length === 0) return []

  const planIds = rows.map((r) => r.id)
  const stepsByPlan = listPlanStepRolesAndTicketsForPlans(c.db, planIds)
  const rawTicketsByPlan = listPlanTicketsForPlans(c.db, planIds)
  const ticketsByPlan = new Map<number, ReturnType<typeof listPlanTickets>>()
  const allExecTickets: ReturnType<typeof listPlanTickets> = []
  const allExecTicketIds: string[] = []
  for (const row of rows) {
    const raw = rawTicketsByPlan.get(row.id) ?? []
    const execRows = row.planningTicketId ? raw.filter((t) => t.id !== row.planningTicketId) : raw
    ticketsByPlan.set(row.id, execRows)
    for (const t of execRows) {
      allExecTickets.push(t)
      allExecTicketIds.push(t.id)
    }
  }
  const state = listStateByPrefixes(c.db, [
    'plan_session_active:',
    'ticket_backlog:',
    ...PHASE_STATE_PREFIXES,
  ])
  const phases =
    allExecTickets.length > 0
      ? phasesOf(c, allExecTickets, loadBulkPhasePreload(c, allExecTickets, { state }))
      : new Map<string, Phase>()
  const pendingPlanCardIds = listPendingPlanCardPlanIds(c.db)
  const activeSnoozes = activeSnoozeMap(c.db, c.now())
  const curatedByPlan = listPlanArtifactCountRowsForPlans(c.db, planIds)
  const ticketDeliverableItems =
    allExecTicketIds.length > 0
      ? extractDeliverableCountItemsByTicket(
          listDeliverableCountReportRowsForTickets(c.db, allExecTicketIds),
          { db: c.db },
        )
      : new Map<string, DeliverableCountItem[]>()
  const preload: PlanSummaryPreload = {
    stepsByPlan,
    ticketsByPlan,
    phases,
    state,
    pendingPlanCardIds,
    activeSnoozes,
    curatedByPlan,
    ticketDeliverableItems,
  }
  return rows.map((r) => buildPlanSummary(c, r, preload))
}

export interface PlanDetailOptions {
  includeArtifactBodies?: boolean
}

export function getPlanDetail(
  c: Pick<Ctx, 'db' | 'now' | 'lifecycleHooks' | 'hubDir'> & { projects?: ProjectConfig[] },
  planRef: number | string,
  opts?: PlanDetailOptions,
): PlanDetailView | null {
  const includeArtifactBodies = opts?.includeArtifactBodies !== false
  const planId = resolvePlanId(c.db, planRef)
  if (!planId) return null
  const row = getPlanById(c.db, planId)
  if (!row) return null

  const { rows: stepRows, depsByStepId } = listPlanStepsWithDeps(c.db, planId)
  const ticketRows = listPlanTickets(c.db, planId)
  const tasks = ticketsByIds(
    c,
    ticketRows.map((tr) => tr.id),
  )
  const taskById = new Map<string, TicketView>()
  const phases = new Map<string, Phase>()
  for (const tv of tasks) {
    taskById.set(tv.id, tv)
    phases.set(tv.id, tv.phase)
  }

  const execRows = row.planningTicketId
    ? ticketRows.filter((t) => t.id !== row.planningTicketId)
    : ticketRows
  const execTicketIds = execRows.map((t) => t.id)
  const curatedRows = listPlanArtifacts(c.db, planId, { includeBody: includeArtifactBodies })
  const executionArtifacts = collectPlanExecutionArtifacts(c, row, execTicketIds, curatedRows, {
    includeBody: includeArtifactBodies,
  })

  const planState = getStatesByKeys(c.db, [
    `plan_session_active:${planId}`,
    ...execTicketIds.map((id) => `ticket_backlog:${id}`),
  ])
  const pendingPlanCardIds = hasPendingPlanCardEffect(c.db, planId)
    ? new Set<number>([planId])
    : new Set<number>()
  const planSnooze = activeSnoozeUntil(c.db, c.now(), 'plan', String(planId))
  const activeSnoozes = new Map<string, number>()
  if (typeof planSnooze === 'number') activeSnoozes.set(`plan:${planId}`, planSnooze)

  const summary = buildPlanSummary(c, planRecordToSummaryRow(row), {
    stepsByPlan: new Map([
      [planId, stepRows.map((s) => ({ id: s.id, role: s.role, ticketId: s.ticketId }))],
    ]),
    ticketsByPlan: new Map([[planId, execRows]]),
    phases,
    state: planState,
    pendingPlanCardIds,
    activeSnoozes,
    curatedByPlan: new Map(),
    ticketDeliverableItems: new Map(),
    ticketArtifactCountByPlan: new Map([[planId, executionArtifacts.length]]),
  })

  const stepKeyByTicketId = new Map<string, string>()
  const steps: PlanStepView[] = stepRows.map((s) => {
    const bound = s.ticketId ? taskById.get(s.ticketId) : undefined
    if (s.ticketId) stepKeyByTicketId.set(s.ticketId, s.stepKey)
    return {
      id: s.id,
      stepKey: s.stepKey,
      order: s.sortOrder,
      title: s.title,
      description: s.description,
      ...(s.role ? { role: s.role } : {}),
      dependsOn: depsByStepId.get(s.id) ?? [],
      ...(s.ticketId ? { ticketId: s.ticketId } : {}),
      ...(bound ? { ticketPhase: bound.phase, ticketTitle: bound.title } : {}),
    }
  })

  // Completion summary (persisted on acceptance/completion, or synthesized on demand for already-completed plans).
  const persistedCompletionSummary = row.completionSummary?.trim()
  const hasSummary = hasPlanCompletionSummary(
    Boolean(persistedCompletionSummary),
    summary.status,
    summary.totalTaskCount,
    summary.completedTaskCount,
  )
  let completionSummary: string | undefined
  let completedAt: number | undefined
  let durationMs: number | undefined
  if (hasSummary) {
    if (persistedCompletionSummary) {
      const timing = computePlanCompletionTiming(c.db, row, execRows)
      completionSummary = persistedCompletionSummary
      completedAt = timing.completedAt
      durationMs = timing.durationMs
    } else {
      const built = buildPlanCompletionSummary(c, row, {
        curatedRows,
        stepRows,
        ticketRows,
      })
      completionSummary = built.markdown
      completedAt = row.completedAt ?? built.completedAt
      durationMs = built.durationMs
    }
  }

  // Artifacts: pinned completion summary (when completed), pinned plan document, + merged deliverables from execution tickets.
  const artifacts: DeliverableView[] = []
  if (completionSummary) {
    artifacts.push({
      reportId: -(row.id * 1000 + 1),
      ticketId: row.planningTicketId ?? `plan:${row.slug}`,
      ticketTitle: row.title,
      assignmentId: `plan:${row.id}:summary`,
      ...(row.authorRole ? { role: row.authorRole } : {}),
      status: summary.status,
      kind: 'summary',
      title: `结项总结 · ${row.title}`,
      ...(includeArtifactBodies ? { body: completionSummary } : { hasBody: true }),
      links: [],
      at: completedAt ?? row.updatedAt,
    })
  }
  if (row.bodyMarkdown.trim()) {
    artifacts.push({
      reportId: -row.id,
      ticketId: row.planningTicketId ?? `plan:${row.slug}`,
      ticketTitle: row.title,
      assignmentId: `plan:${row.id}:v${row.version}`,
      ...(row.authorRole ? { role: row.authorRole } : {}),
      status: summary.status,
      kind: 'plan_doc',
      title: `计划文档 · ${row.title} (v${row.version})`,
      ...(includeArtifactBodies ? { body: row.bodyMarkdown } : { hasBody: true }),
      links: [],
      at: row.updatedAt,
    })
  }
  artifacts.push(...executionArtifacts)
  const excludeReportIds = new Set<number>()
  const excludePrUrls = new Set<string>()
  for (const art of artifacts) {
    if (art.reportId > 0) excludeReportIds.add(art.reportId)
    if (art.pr) excludePrUrls.add(normalizePrUrl(art.pr))
  }
  for (const curatedRow of curatedRows) {
    if (typeof curatedRow.sourceReportId === 'number') {
      excludeReportIds.add(curatedRow.sourceReportId)
    }
  }
  const stepReports = stepReportsForTickets(c, execTicketIds, {
    excludeReportIds,
    excludePrUrls,
    includeBody: includeArtifactBodies,
  })

  // Roles aggregation: author + step roles + task roles.
  const roleMap = new Map<string, PlanRoleSummary>()
  const ensureRole = (name: string): PlanRoleSummary => {
    let entry = roleMap.get(name)
    if (!entry) {
      entry = { role: name, isAuthor: false, isExecutor: false, tasks: [] }
      roleMap.set(name, entry)
    }
    return entry
  }
  if (row.authorRole) ensureRole(row.authorRole).isAuthor = true
  for (const s of steps) {
    if (s.role) ensureRole(s.role).isExecutor = true
  }
  for (const t of tasks) {
    if (!t.role) continue
    const entry = ensureRole(t.role)
    if (t.id === row.planningTicketId) {
      entry.isAuthor = true
    } else {
      entry.isExecutor = true
    }
    entry.tasks.push({
      ticketId: t.id,
      title: t.title ?? t.shortName,
      phase: t.phase,
      ...(stepKeyByTicketId.get(t.id) ? { stepKey: stepKeyByTicketId.get(t.id) } : {}),
    })
  }

  // Timeline from journal entries referencing this planId.
  const timeline: PlanTimelineEntry[] = listPlanTimelineJournal(c.db, planId, 100)
  const hooks = resolveEffectivePlanHooks(c.db, c.lifecycleHooks ?? [], c.projects ?? [], row, {
    hubDir: c.hubDir,
  })
  const hookRuns = listPlanHookRuns(c, planId, 50)
  const targets = listPlanTargets(c.db, planId)
  const hookVars = getPlanHookVars(c.db, planId)
  const diffTargets = mergeDiffTargets(curatedRows, executionArtifacts)

  return {
    ...summary,
    bodyMarkdown: row.bodyMarkdown,
    ...(completionSummary ? { completionSummary } : {}),
    ...(completedAt !== undefined ? { completedAt } : {}),
    ...(durationMs !== undefined ? { durationMs } : {}),
    steps,
    tasks,
    artifacts,
    stepReports,
    ...(diffTargets.length > 0 ? { diffTargets } : {}),
    roleDetails: [...roleMap.values()],
    timeline,
    hooks,
    hookRuns,
    targets,
    hookVars,
  }
}

function formatRecentPlanConversation(db: Db, planId: number, excludeTicketId?: string): string {
  const page = readConversationPage(db, { to: planConversationScope(planId), limit: 12 })
  const filtered = page.items.filter(
    (item) => !(excludeTicketId && item.ticketId === excludeTicketId),
  )
  if (filtered.length === 0) return ''
  const recent = filtered.slice(-8)
  const lines: string[] = []
  let total = 0
  for (const item of recent) {
    const raw = (item.taskCard?.summary || item.planNotice?.summary || item.text || '')
      .replace(/\s+/g, ' ')
      .trim()
    const imageCount = item.images?.length ?? 0
    const body = raw || (imageCount ? `[${imageCount} image(s)]` : '')
    if (!body) continue
    const snippet = body.length > 300 ? `${body.slice(0, 299)}…` : body
    const speakerLabel = item.speaker === 'role' ? (item.role ?? item.author) : item.author
    const line = `- [${speakerLabel}${item.ticketId ? ` · ${item.ticketId}` : ''}]: ${snippet}`
    if (total + line.length + 1 > 2000 && lines.length > 0) break
    lines.push(line)
    total += line.length + 1
  }
  return lines.join('\n')
}

export function planConversationContextItem(
  c: Pick<Ctx, 'db' | 'now'>,
  planId: number,
  excludeTicketId?: string,
): ContextItem | null {
  const formatted = formatRecentPlanConversation(c.db, planId, excludeTicketId)
  if (!formatted) return null
  return {
    source: 'superagent',
    author: 'plan',
    url: `superagent://plan/${planId}`,
    title: 'Recent Plan Conversation',
    text: `## Recent Plan Conversation\n${formatted}`,
  }
}

export function planContextItemsForTicket(
  c: Pick<Ctx, 'db' | 'now'>,
  ticketId: string,
): ContextItem[] {
  const tRow = getTicketScopeRow(c.db, ticketId)
  if (!tRow || typeof tRow.planId !== 'number') return []
  const row = getPlanById(c.db, tRow.planId)
  if (!row) return []
  const planStatus = planStatusFromCode(row.status)
  const { rows: stepRows, depsByStepId } = listPlanStepsWithDeps(c.db, row.id)
  const currentStep =
    typeof tRow.planStepId === 'number' ? stepRows.find((s) => s.id === tRow.planStepId) : undefined
  const currentStepDeps = currentStep ? (depsByStepId.get(currentStep.id) ?? []) : []
  const prereqSummaries: string[] = []
  if (currentStep && currentStepDeps.length > 0) {
    const stepByKey = new Map<string, PlanStepRecord>()
    for (const s of stepRows) stepByKey.set(s.stepKey, s)
    const depSteps: PlanStepRecord[] = []
    for (const depKey of currentStepDeps) {
      const depStep = stepByKey.get(depKey)
      if (depStep?.ticketId) depSteps.push(depStep)
    }
    if (depSteps.length > 0) {
      const depTicketIds = depSteps.map((s) => s.ticketId!)
      const latestDeliverableByTicket = new Map<string, DeliverableView>()
      for (const d of deliverablesForTickets(c, depTicketIds)) {
        if (d.kind === 'handoff') continue
        if (!latestDeliverableByTicket.has(d.ticketId)) {
          latestDeliverableByTicket.set(d.ticketId, d)
        }
      }
      const fallbackTicketIds = depTicketIds.filter((id) => !latestDeliverableByTicket.has(id))
      const fallbackReports: Map<string, ReportSummaryRow> =
        fallbackTicketIds.length > 0
          ? listLatestNonProgressReportsForTickets(c.db, fallbackTicketIds)
          : new Map()
      for (const depStep of depSteps) {
        const latest = latestDeliverableByTicket.get(depStep.ticketId!)
        if (latest) {
          prereqSummaries.push(
            `- ${depStep.stepKey} (${depStep.title}): ${latest.title ?? latest.status}${latest.body ? `\n  ${latest.body.slice(0, 600)}` : ''}`,
          )
        } else {
          const repRow = fallbackReports.get(depStep.ticketId!)
          const rep = repRow ? summarizeReportData(repRow.data) : undefined
          if (rep) {
            const label = rep.deliverableTitle ?? repRow!.status
            const body = rep.deliverableBody ?? rep.summary
            prereqSummaries.push(
              `- ${depStep.stepKey} (${depStep.title}): ${label}${body ? `\n  ${body.slice(0, 600)}` : ''}`,
            )
          }
        }
      }
    }
  } else if (!currentStep) {
    // Ad-hoc / acceptance rework ticket under this plan: inject completed step outcomes
    // so the Role immediately knows both the original plan AND what was already implemented.
    const reworkSteps = stepRows.filter((s) => Boolean(s.ticketId) && s.ticketId !== ticketId)
    if (reworkSteps.length > 0) {
      const reworkTicketIds = reworkSteps.map((s) => s.ticketId!)
      const reworkTicketIdSet = new Set(reworkTicketIds)
      const planTicketRows = listPlanTickets(c.db, row.id).filter((t) =>
        reworkTicketIdSet.has(t.id),
      )
      const stepPhases = phasesOf(c, planTicketRows)
      const latestReports = listLatestNonProgressReportsForTickets(c.db, reworkTicketIds)
      for (const step of reworkSteps) {
        const repRow = latestReports.get(step.ticketId!)
        const rep = repRow ? summarizeReportData(repRow.data) : undefined
        const summaryLine =
          rep?.summary ??
          (rep?.deliverableBody
            ? `${rep.deliverableTitle ? `${rep.deliverableTitle}: ` : ''}${rep.deliverableBody.slice(0, 500)}`
            : rep?.deliverableTitle)
        const linksSuffix = rep && rep.links.length > 0 ? ` (links: ${rep.links.join(', ')})` : ''
        const ticketPhase = stepPhases.get(step.ticketId!)
        prereqSummaries.push(
          `- ${step.stepKey} (${step.title}, phase=${ticketPhase ?? 'unknown'}): ${summaryLine ?? 'completed'}${linksSuffix}`,
        )
      }
    }
  }
  let completionSummary = row.completionSummary?.trim()
  if (
    !currentStep &&
    !prereqSummaries.length &&
    !completionSummary &&
    (planStatus === 'pending_acceptance' || planStatus === 'completed')
  ) {
    completionSummary = buildPlanCompletionSummary(c, row, { stepRows }).markdown
  }
  const recentConv = formatRecentPlanConversation(c.db, row.id, ticketId)
  const sections = [
    `# Plan: ${row.title} (@plan:${row.slug}, v${row.version}, status=${planStatus})`,
    row.summary ? `Summary: ${row.summary}` : '',
    currentStep
      ? `Current Step: ${currentStep.stepKey} — ${currentStep.title}`
      : 'Task Type: Follow-up / acceptance rework under this plan',
    row.bodyMarkdown.trim() ? `\n## Plan Document\n${row.bodyMarkdown.trim()}` : '',
    prereqSummaries.length
      ? `\n## ${currentStep ? 'Completed Prerequisite Deliverables' : 'Completed Steps & Previous Execution Results'}\n${prereqSummaries.join('\n')}`
      : '',
    !currentStep && !prereqSummaries.length && completionSummary
      ? `\n## Completion Summary\n${completionSummary.slice(0, 2000)}`
      : '',
    recentConv ? `\n## Recent Plan Conversation\n${recentConv}` : '',
  ]
    .filter(Boolean)
    .join('\n')

  return [
    {
      source: 'plan',
      author: row.authorRole ?? row.initiator,
      url: `superagent://plan/${row.slug}`,
      title: `Plan @plan:${row.slug} (v${row.version})`,
      text: sections,
    },
  ]
}

// --- Markdown Export ---

export function renderPlanMarkdown(detail: PlanDetailView): string {
  const frontmatter = [
    '---',
    `id: ${detail.id}`,
    `slug: ${detail.slug}`,
    `title: ${JSON.stringify(detail.title)}`,
    `status: ${detail.status}`,
    ...(detail.project ? [`project: ${detail.project}`] : []),
    ...(detail.authorRole ? [`author_role: ${detail.authorRole}`] : []),
    `version: ${detail.version}`,
    ...(detail.completedAt ? [`completed_at: ${new Date(detail.completedAt).toISOString()}`] : []),
    `updated_at: ${new Date(detail.updatedAt).toISOString()}`,
    '---',
  ].join('\n')

  const stepLines = detail.steps.length
    ? [
        '## Tasks',
        '',
        '| Step | Title | Role | Depends On | Ticket | Phase |',
        '| :--- | :--- | :--- | :--- | :--- | :--- |',
        ...detail.steps.map(
          (s) =>
            `| ${s.stepKey} | ${s.title.replace(/\|/g, '\\|')} | ${s.role ?? '-'} | ${s.dependsOn.join(', ') || '-'} | ${s.ticketId ?? '-'} | ${s.ticketPhase ?? 'unexpanded'} |`,
        ),
      ].join('\n')
    : ''

  return [
    frontmatter,
    '',
    detail.bodyMarkdown.trim() || `# ${detail.title}`,
    ...(stepLines ? ['', stepLines] : []),
    ...(detail.completionSummary?.trim() ? ['', '---', '', detail.completionSummary.trim()] : []),
    '',
  ].join('\n')
}

function fsErrorCode(err: unknown): string | undefined {
  return typeof err === 'object' && err !== null && 'code' in err
    ? String((err as { code?: unknown }).code)
    : undefined
}

function ensureSafeExportSubdir(
  canonicalRoot: string,
  parentDir: string,
  segment: string,
): { ok: true; dir: string } | { ok: false; status: number; error: string } {
  const dirPath = resolve(parentDir, segment)
  if (!isPathInside(dirPath, canonicalRoot) || dirPath === canonicalRoot) {
    return { ok: false, status: 403, error: 'plan export directory resolves outside project root' }
  }

  let exists = false
  try {
    const st = lstatSync(dirPath)
    if (st.isSymbolicLink()) {
      return { ok: false, status: 403, error: `symlink rejected in plan export path: ${segment}` }
    }
    if (!st.isDirectory()) {
      return {
        ok: false,
        status: 400,
        error: `plan export path is not a directory: ${segment}`,
      }
    }
    exists = true
  } catch (err) {
    if (fsErrorCode(err) !== 'ENOENT') {
      return { ok: false, status: 400, error: `failed to inspect plan export path: ${segment}` }
    }
  }

  if (!exists) {
    try {
      mkdirSync(dirPath)
    } catch (err) {
      if (fsErrorCode(err) !== 'EEXIST') {
        return {
          ok: false,
          status: 400,
          error: `failed to create plan export directory: ${segment}`,
        }
      }
    }
  }

  try {
    const stAfter = lstatSync(dirPath)
    if (stAfter.isSymbolicLink()) {
      return { ok: false, status: 403, error: `symlink rejected in plan export path: ${segment}` }
    }
    if (!stAfter.isDirectory()) {
      return {
        ok: false,
        status: 400,
        error: `plan export path is not a directory: ${segment}`,
      }
    }
    const realDir = realpathSync(dirPath)
    if (!isPathInside(realDir, canonicalRoot) || realDir !== dirPath) {
      return {
        ok: false,
        status: 403,
        error: 'plan export directory resolves outside project root',
      }
    }
    return { ok: true, dir: realDir }
  } catch {
    return { ok: false, status: 400, error: `failed to verify plan export directory: ${segment}` }
  }
}

function writeExportFileNoFollow(
  plansDir: string,
  filename: string,
  content: string,
): { ok: true; dest: string } | { ok: false; status: number; error: string } {
  const dest = resolve(plansDir, filename)
  if (!isPathInside(dest, plansDir) || dest === plansDir) {
    return { ok: false, status: 400, error: 'path traversal rejected' }
  }

  try {
    const st = lstatSync(dest)
    if (st.isSymbolicLink()) {
      return { ok: false, status: 403, error: 'symlink rejected at plan export destination' }
    }
    if (!st.isFile()) {
      return { ok: false, status: 400, error: 'plan export destination is not a regular file' }
    }
  } catch (err) {
    if (fsErrorCode(err) !== 'ENOENT') {
      return { ok: false, status: 400, error: 'failed to inspect plan export destination' }
    }
  }

  const openFlags =
    fsConstants.O_WRONLY | fsConstants.O_CREAT | fsConstants.O_TRUNC | (fsConstants.O_NOFOLLOW ?? 0)
  let fd: number
  try {
    fd = openSync(dest, openFlags, 0o666)
  } catch (err) {
    const code = fsErrorCode(err)
    if (code === 'ELOOP' || code === 'EMLINK') {
      return { ok: false, status: 403, error: 'symlink rejected at plan export destination' }
    }
    return { ok: false, status: 400, error: 'failed to open plan export destination' }
  }

  try {
    const fst = fstatSync(fd)
    if (!fst.isFile()) {
      return { ok: false, status: 400, error: 'plan export destination is not a regular file' }
    }
    writeFileSync(fd, content, 'utf8')
  } catch {
    return { ok: false, status: 400, error: 'failed to write plan export file' }
  } finally {
    closeSync(fd)
  }

  return { ok: true, dest }
}

export function exportPlanToProjectFile(
  c: Ctx,
  planRef: number | string,
  by: { login: string; admin: boolean },
  opts?: { writeToProject?: boolean },
): { ok: true; result: PlanExportResult } | { ok: false; status: number; error: string } {
  const detail = getPlanDetail(c, planRef)
  if (!detail) return { ok: false, status: 404, error: `no such plan ${planRef}` }
  if (!by.admin && detail.initiator !== by.login) {
    return {
      ok: false,
      status: 403,
      error: 'only the plan initiator or an admin can export this plan',
    }
  }
  const markdown = renderPlanMarkdown(detail)
  const suggestedFilename = `${detail.slug}.md`

  if (!opts?.writeToProject) {
    return {
      ok: true,
      result: { planId: detail.id, slug: detail.slug, markdown, suggestedFilename },
    }
  }

  if (!SLUG_RE.test(detail.slug)) {
    return { ok: false, status: 400, error: `unsafe plan slug "${detail.slug}"` }
  }
  if (!detail.project && !detail.projectId) {
    return { ok: false, status: 400, error: 'plan is not bound to a local project' }
  }
  const project = findProjectByRef(c.projects, { id: detail.projectId, name: detail.project })
  if (!project || project.kind !== 'local' || !project.path) {
    return {
      ok: false,
      status: 400,
      error: `project "${detail.project ?? detail.projectId}" is not a configured local project`,
    }
  }
  const rawProjectRoot = resolve(expandHome(project.path))
  let canonicalRoot: string
  try {
    canonicalRoot = realpathSync(rawProjectRoot)
    if (!statSync(canonicalRoot).isDirectory()) {
      return {
        ok: false,
        status: 400,
        error: `project "${detail.project ?? detail.projectId}" path is not a directory`,
      }
    }
  } catch {
    return {
      ok: false,
      status: 400,
      error: `project "${detail.project ?? detail.projectId}" path is not accessible`,
    }
  }

  const superagentDir = ensureSafeExportSubdir(canonicalRoot, canonicalRoot, '.superagent')
  if (!superagentDir.ok) return superagentDir
  const plansDir = ensureSafeExportSubdir(canonicalRoot, superagentDir.dir, 'plans')
  if (!plansDir.ok) return plansDir
  const written = writeExportFileNoFollow(plansDir.dir, suggestedFilename, markdown)
  if (!written.ok) return written

  tx(c.db, () => {
    journal(c, 'plan.exported', {}, { planId: detail.id, slug: detail.slug, by: by.login })
  })
  return {
    ok: true,
    result: {
      planId: detail.id,
      slug: detail.slug,
      markdown,
      suggestedFilename,
      writtenPath: written.dest,
    },
  }
}
