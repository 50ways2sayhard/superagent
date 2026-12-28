// Shared scoped orchestration & unified human-facing `notify` engine.
// Used by both Global Router (`scope: { kind: 'global' }`) and per-Plan `PlanSession`
// (`scope: { kind: 'plan', planId }`) with strict scope enforcement at every boundary.
import { randomUUID } from 'node:crypto'
import type { ChannelAddress } from '../../../domain/trigger.ts'
import type {
  ActivityKind,
  ActivityStatus,
  ActivityView,
  ContextItem,
} from '../../../protocol/assignment.ts'
import { tx } from '../../store/db.ts'
import {
  getLatestNonProgressReport,
  listLatestNonProgressReportsForTicket,
  listRecentTicketActivities,
} from '../../repos/assignments.ts'
import { getPendingProposalForSourceTicket } from '../../repos/control-proposals.ts'
import { cancelPendingEffectsForTicket } from '../../repos/effects.ts'
import { deleteStates, getState, setState } from '../../repos/kv.ts'
import {
  bindPlanStepTicket,
  getPlanById,
  getPlanStepByKey,
  getPlanStepSummary,
} from '../../repos/plans.ts'
import {
  addSubscription,
  bindPendingInputsToAssignment,
  getPlanAllTicketCounts,
  getTicketScopeRow,
  insertTicket,
  insertTicketDependenciesIgnore,
  insertTicketInput,
  isTicketLive,
  listRecentTicketInputs,
  reopenTicketRow,
} from '../../repos/tickets.ts'
import { endTicket, notePhase, type Ctx, type TicketPlacement } from '../../engine/context.ts'
import { createAssignment, deliverFollowUp, stopTicket } from '../../engine/assignments.ts'
import { saveDeferredStart, setTicketBacklog } from '../../engine/dependencies.ts'
import { journal } from '../../store/journal.ts'
import { providerAllowed } from '../../engine/placement.ts'
import { enqueueRoleCard } from '../roles.ts'
import { dataClassOf, findRoleByRef, isPortable } from '../../../config/defaults.ts'
import { findProjectByRef, projectWorkspaceOf } from '../../shared/projects.ts'
import { phaseOf } from '../../inspect/views.ts'
import {
  appendConversation,
  planConversationScope,
  type PlanNoticePayload,
} from '../../store/conversation.ts'
import { planStatusFromCode, type PlanStatus } from '../../shared/plan-status.ts'
import { enqueuePlanExternalReply } from './external-channel.ts'

export type NotifyTarget =
  | { kind: 'main' }
  | { kind: 'plan'; planId: number }
  | { kind: 'ticket'; ticketId: string }

export type NotifyKind = 'reply' | 'attention' | 'milestone' | 'info'

export type OrchestrationScope = { kind: 'global' } | { kind: 'plan'; planId: number }

export function formatNotifyChannel(target: NotifyTarget): string {
  switch (target.kind) {
    case 'main':
      return 'main'
    case 'plan':
      return planConversationScope(target.planId)
    case 'ticket':
      return target.ticketId
  }
}

export function formatNotifyTargetLabel(target: NotifyTarget): string {
  switch (target.kind) {
    case 'main':
      return '{ kind: "main" }'
    case 'plan':
      return `{ kind: "plan", planId: ${target.planId} }`
    case 'ticket':
      return `{ kind: "ticket", ticketId: "${target.ticketId}" }`
  }
}

export function isNotifyTargetAllowed(
  target: NotifyTarget,
  allowed: readonly NotifyTarget[],
): boolean {
  if (!target || typeof target !== 'object') return false
  for (const a of allowed) {
    if (a.kind !== target.kind) continue
    if (a.kind === 'main') return true
    if (a.kind === 'plan' && target.kind === 'plan' && a.planId === target.planId) return true
    if (a.kind === 'ticket' && target.kind === 'ticket' && a.ticketId === target.ticketId)
      return true
  }
  return false
}

export function sendScopedNotification(
  c: Ctx,
  opts: {
    target: NotifyTarget | undefined | null
    allowedTargets: readonly NotifyTarget[]
    kind: NotifyKind
    text: string
    speaker: 'router' | 'role'
    author: string
    role?: string
    planId?: number
    ticketId?: string
    needsPerson?: boolean
    triggerId?: string
    mirrorToExternal?: boolean
  },
): { ok: true; channel: string; conversationId?: number } | { ok: false; error: string } {
  const validList = opts.allowedTargets.map(formatNotifyTargetLabel).join(', ')
  if (!opts.target || typeof opts.target !== 'object') {
    return {
      ok: false,
      error: `target is required (no implicit default); allowed targets: [${validList}]`,
    }
  }
  if (!isNotifyTargetAllowed(opts.target, opts.allowedTargets)) {
    return {
      ok: false,
      error: `target ${formatNotifyTargetLabel(opts.target)} is not allowed in this scope; allowed targets: [${validList}]`,
    }
  }
  const text = String(opts.text ?? '').trim()
  if (!text) return { ok: false, error: 'notification text cannot be empty' }

  const channel = formatNotifyChannel(opts.target)
  const needsPerson = opts.needsPerson === true || opts.kind === 'attention'

  if (opts.target.kind === 'main' && typeof opts.planId === 'number') {
    const planRow = getPlanById(c.db, opts.planId)
    if (!planRow) return { ok: false, error: `no such plan ${opts.planId}` }
    const counts = getPlanAllTicketCounts(c.db, opts.planId)
    const matchedProj = findProjectByRef(c.projects, {
      id: planRow.projectId,
      name: planRow.projectName,
    })
    const cleanedNotice = text
      .replace(/\r\n?/g, '\n')
      .split('\n')
      .map((line) => line.trim())
      .filter(
        (line) =>
          line.length > 0 &&
          !/^\|?[\s:-]+(?:\|[\s:-]+)+\|?$/.test(line) &&
          !/^[-=_*]{3,}$/.test(line),
      )
      .map((line) => line.replace(/^#{1,6}\s+/, ''))
      .join('\n')
      .trim()
    const summarySource = cleanedNotice || text
    const summary =
      summarySource.length > 420 ? `${summarySource.slice(0, 419).trimEnd()}…` : summarySource
    const noticeKind: PlanNoticePayload['noticeKind'] = planRow.pendingReapprovalReason
      ? 'reapproval_required'
      : opts.kind === 'attention'
        ? 'attention'
        : opts.kind === 'milestone'
          ? 'milestone'
          : 'info'
    const planNotice: PlanNoticePayload = {
      planId: planRow.id,
      slug: planRow.slug,
      title: planRow.title,
      status: planStatusFromCode(planRow.status),
      noticeKind,
      summary,
      completedTaskCount: counts.completed,
      totalTaskCount: counts.total,
      ...((matchedProj?.id ?? planRow.projectId)
        ? { projectId: matchedProj?.id ?? planRow.projectId! }
        : {}),
      ...((matchedProj?.name ?? planRow.projectName)
        ? { project: matchedProj?.name ?? planRow.projectName! }
        : {}),
      ...(opts.ticketId ? { ticketId: opts.ticketId } : {}),
      ...(needsPerson ? { needsPerson: true } : {}),
      ...(planRow.pendingReapprovalReason
        ? { reapprovalReason: planRow.pendingReapprovalReason }
        : {}),
    }
    const conversationId = appendConversation(
      c.db,
      c.now,
      {
        speaker: opts.speaker,
        author: opts.author,
        ...(opts.role ? { role: opts.role } : {}),
        planId: planRow.id,
        ...(opts.ticketId ? { ticketId: opts.ticketId } : {}),
        ...(opts.triggerId ? { triggerId: opts.triggerId } : {}),
        to: 'main',
        origin: 'forwarded',
        originMeta: {
          sourceKind: 'plan',
          planId: planRow.id,
          planSlug: planRow.slug,
          ...(opts.role ? { role: opts.role } : {}),
          ...(opts.ticketId ? { ticketId: opts.ticketId } : {}),
        },
        status: needsPerson ? 'waiting' : 'ready',
        planNotice,
        text: summary,
      },
      c.notifyChange,
    )
    enqueuePlanExternalReply(c, planRow.id, text)
    return { ok: true, channel, ...(conversationId !== undefined ? { conversationId } : {}) }
  }

  const conversationId = appendConversation(
    c.db,
    c.now,
    {
      speaker: opts.speaker,
      author: opts.author,
      ...(opts.role ? { role: opts.role } : {}),
      ...(opts.target.kind === 'plan'
        ? { planId: opts.target.planId }
        : opts.planId
          ? { planId: opts.planId }
          : {}),
      ...(opts.target.kind === 'ticket'
        ? { ticketId: opts.target.ticketId }
        : opts.ticketId
          ? { ticketId: opts.ticketId }
          : {}),
      ...(opts.triggerId ? { triggerId: opts.triggerId } : {}),
      to: channel,
      origin: 'direct',
      status: needsPerson ? 'waiting' : 'ready',
      text,
    },
    c.notifyChange,
  )
  if (typeof opts.planId === 'number' && (needsPerson || opts.mirrorToExternal === true)) {
    enqueuePlanExternalReply(c, opts.planId, text)
  }
  return { ok: true, channel, ...(conversationId !== undefined ? { conversationId } : {}) }
}

function assertTicketInScope(
  c: Ctx,
  scope: OrchestrationScope,
  ticketId: string,
):
  | { ok: true; row: NonNullable<ReturnType<typeof getTicketScopeRow>> }
  | { ok: false; error: string } {
  const row = getTicketScopeRow(c.db, ticketId)
  if (!row) return { ok: false, error: `no such ticket ${ticketId}` }
  if (scope.kind === 'plan' && row.planId !== scope.planId) {
    return { ok: false, error: `ticket ${ticketId} does not belong to plan ${scope.planId}` }
  }
  return { ok: true, row }
}

export function dispatchScopedTicket(
  c: Ctx,
  scope: OrchestrationScope,
  args: {
    role?: string
    title: string
    instructions: string
    projectId?: string
    project?: string
    stepKey?: string
    dependsOn?: string[]
    initiator: string
    triggerId?: string
    startMode?: 'auto' | 'backlog'
  },
): { ok: true; ticketId: string } | { ok: false; error: string } {
  const title = String(args.title ?? '').trim()
  const instructions = String(args.instructions ?? '').trim()
  if (!title) return { ok: false, error: 'title is required' }
  if (!instructions) return { ok: false, error: 'instructions are required' }

  return tx(c.db, () => {
    let planId: number | undefined
    let planStepId: number | undefined
    let projectId = args.projectId
    let projectName = args.project

    if (scope.kind === 'plan') {
      planId = scope.planId
      const planRow = getPlanById(c.db, planId)
      if (!planRow) return { ok: false, error: `no such plan ${planId}` }
      if (!projectId && !projectName) {
        projectId = planRow.projectId ?? undefined
        projectName = planRow.projectName ?? undefined
      }
      if (args.stepKey?.trim()) {
        const stepRow = getPlanStepByKey(c.db, planId, args.stepKey.trim())
        if (!stepRow)
          return { ok: false, error: `unknown stepKey "${args.stepKey.trim()}" in plan ${planId}` }
        if (stepRow.ticketId) {
          return {
            ok: false,
            error: `step "${args.stepKey.trim()}" is already linked to ticket ${stepRow.ticketId}; use continue_task instead`,
          }
        }
        planStepId = stepRow.id
      }
    }

    const project = findProjectByRef(c.projects, { id: projectId, name: projectName })
    const effectiveScope = project?.name ?? projectName
    const requestedRole = args.role?.trim()
    let roleCfg = requestedRole
      ? findRoleByRef(c.roles, { id: requestedRole, name: requestedRole })
      : undefined
    if (requestedRole && c.roles.length > 0 && !roleCfg) {
      return { ok: false, error: `unknown role "${requestedRole}"` }
    }
    if (!roleCfg && c.roles.length > 0) {
      const ownerRole = project?.ownerRole
        ? findRoleByRef(c.roles, { name: project.ownerRole })
        : undefined
      roleCfg =
        ownerRole ??
        (c.settings.defaultRole
          ? findRoleByRef(c.roles, { name: c.settings.defaultRole })
          : undefined) ??
        c.roles.find((r) => r.name !== (c.settings.review?.role ?? 'reviewer')) ??
        c.roles[0]
    }
    const roleName = roleCfg?.name
    const dataClass = dataClassOf(c.settings, 'gui', effectiveScope)
    const roleUnplaced =
      roleCfg && !providerAllowed(roleCfg.model.provider, dataClass, c.settings.placement)
        ? 'provider_not_allowed'
        : undefined
    const ticketId = `T-${randomUUID().slice(0, 8)}`
    const shortName = `task-${ticketId.slice(2).toLowerCase()}`
    const thread = `gui:${ticketId}`
    const channel: ChannelAddress = { source: 'gui', thread }
    const mandate = {
      strength: 'explicit',
      basis: scope.kind === 'plan' ? 'plan_orchestrator' : 'addressed',
      initiator: args.initiator,
      ...(args.triggerId ? { triggerId: args.triggerId } : {}),
    }
    const placement: TicketPlacement = {
      capability: c.settings.defaultClass,
      dataClass,
      initiator: args.initiator,
      source: 'gui',
      ...(roleName ? { role: roleName } : {}),
      ...(roleUnplaced ? { roleUnplaced } : {}),
      ...(effectiveScope ? { scope: effectiveScope } : {}),
      ...(project
        ? {
            ...(project.id ? { projectId: project.id } : {}),
            project: project.name,
            workspace: projectWorkspaceOf(project),
          }
        : {}),
      ...(planId !== undefined ? { planId } : {}),
      ...(planStepId !== undefined ? { planStepId } : {}),
      portable: isPortable(c.settings, 'gui', effectiveScope),
      inPlace: true,
    }

    insertTicket(c.db, {
      id: ticketId,
      shortName,
      mandate,
      channel,
      placement,
      planId,
      planStepId,
      createdAt: c.now(),
    })
    if (planStepId !== undefined) {
      bindPlanStepTicket(c.db, planStepId, ticketId)
    }
    setState(c.db, `ticket_title:${ticketId}`, title)
    addSubscription(c.db, ticketId, thread)

    const item: ContextItem = {
      source: 'superagent',
      author: scope.kind === 'plan' ? `plan:${scope.planId}` : args.initiator,
      url: `superagent://${thread}`,
      text: instructions,
    }
    insertTicketInput(c.db, ticketId, args.triggerId ?? null, item)

    const deps = (args.dependsOn ?? []).map((d) => d.trim()).filter(Boolean)
    insertTicketDependenciesIgnore(c.db, ticketId, deps, c.now())

    journal(
      c,
      'ticket.created',
      { ticketId },
      {
        shortName,
        ...(planId !== undefined ? { planId } : {}),
        ...(roleName ? { role: roleName } : {}),
        via: scope.kind === 'plan' ? 'plan_orchestrator' : 'orchestration',
      },
    )

    const hasUnmetDeps = deps.some((depId) => isTicketLive(c.db, depId))

    if (args.startMode === 'backlog' || hasUnmetDeps) {
      if (args.startMode === 'backlog') setTicketBacklog(c.db, ticketId, true)
      saveDeferredStart(
        c.db,
        ticketId,
        roleName && !roleUnplaced && c.roleSessions
          ? { mode: 'role', role: roleName }
          : { mode: 'assignment', prompt: instructions, context: [item], depth: 0 },
      )
    } else if (roleName && !roleUnplaced && c.roleSessions) {
      enqueueRoleCard(c, { kind: 'dispatch', ticketId, role: roleName })
    } else if (!roleUnplaced) {
      const assignmentId = createAssignment(c, ticketId, instructions, [item], {
        cause: 'accept',
        depth: 0,
      })
      bindPendingInputsToAssignment(c.db, ticketId, assignmentId)
    }

    notePhase(c, ticketId)
    c.notifyChange?.({ kind: 'ticket', ticketId, ...(planId !== undefined ? { planId } : {}) })
    return { ok: true, ticketId }
  })
}

export function continueScopedTicket(
  c: Ctx,
  scope: OrchestrationScope,
  args: {
    ticketId: string
    instructions: string
    actor: string
    reopen?: boolean
    triggerId?: string
  },
): { ok: true; ticketId: string; reopened: boolean } | { ok: false; error: string } {
  const instructions = String(args.instructions ?? '').trim()
  if (!instructions) return { ok: false, error: 'instructions are required' }

  return tx(c.db, () => {
    const check = assertTicketInScope(c, scope, args.ticketId)
    if (!check.ok) return check
    const { row } = check

    let reopened = false
    if (row.ended || row.archived) {
      if (args.reopen === false) {
        return { ok: false, error: `ticket ${args.ticketId} is ended/archived and reopen=false` }
      }
      reopenTicketRow(c.db, args.ticketId)
      deleteStates(c.db, [
        `ticket_stopped:${args.ticketId}`,
        `role_final_report:${args.ticketId}`,
        `role_session_failed:${args.ticketId}`,
      ])
      journal(
        c,
        'ticket.reopened',
        { ticketId: args.ticketId },
        {
          by: args.actor,
          ...(row.archived ? { fromArchived: true } : {}),
          via: scope.kind === 'plan' ? 'plan_orchestrator' : 'orchestration',
        },
      )
      reopened = true
    }

    const item: ContextItem = {
      source: 'superagent',
      author: args.actor,
      url: `superagent://ticket/${args.ticketId}`,
      text: instructions,
    }
    insertTicketInput(c.db, args.ticketId, args.triggerId ?? null, item)

    deliverFollowUp(c, args.ticketId)
    notePhase(c, args.ticketId)
    c.notifyChange?.({
      kind: 'ticket',
      ticketId: args.ticketId,
      ...(typeof row.planId === 'number' ? { planId: row.planId } : {}),
    })
    return { ok: true, ticketId: args.ticketId, reopened }
  })
}

export function stopScopedTicket(
  c: Ctx,
  scope: OrchestrationScope,
  args: { ticketId: string; reason: string; actor: string },
): { ok: true; ticketId: string } | { ok: false; error: string } {
  const check = assertTicketInScope(c, scope, args.ticketId)
  if (!check.ok) return check
  const res = stopTicket(c, args.ticketId, { login: args.actor, admin: true }, args.reason)
  if (res === 'not_found') return { ok: false, error: `no such ticket ${args.ticketId}` }
  if (res === 'forbidden') return { ok: false, error: `forbidden to stop ${args.ticketId}` }
  return { ok: true, ticketId: args.ticketId }
}

export function closeScopedTicket(
  c: Ctx,
  scope: OrchestrationScope,
  args: { ticketId: string; reason: string; actor: string },
):
  | { ok: true; ticketId: string; unlockedTicketIds: string[]; planStatus?: PlanStatus }
  | { ok: false; error: string } {
  const res = tx(
    c.db,
    ():
      | { ok: true; ticketId: string; unlockedTicketIds: string[]; planStatus?: PlanStatus }
      | { ok: false; error: string } => {
      const reason = String(args.reason ?? '').trim()
      if (!reason) return { ok: false, error: 'reason is required' }
      const check = assertTicketInScope(c, scope, args.ticketId)
      if (!check.ok) return check
      const { row } = check
      if (scope.kind === 'plan') {
        const planRow = getPlanById(c.db, scope.planId)
        if (planRow?.planningTicketId === args.ticketId) {
          return { ok: false, error: "cannot close_task on the plan's originating planning ticket" }
        }
      }
      if (row.ended || row.archived) {
        return { ok: false, error: `ticket ${args.ticketId} has already ended` }
      }
      const phase = phaseOf(c, args.ticketId, row.ended, row.archived)
      if (phase === 'working' || phase === 'working/queued') {
        return {
          ok: false,
          error: `ticket ${args.ticketId} is currently ${phase}; wait for it to finish or call stop_task first`,
        }
      }
      if (phase !== 'person/review') {
        return {
          ok: false,
          error: `close_task can only accept and close a child ticket waiting in person/review (ready); ticket ${args.ticketId} is in ${phase} (use continue_task to resume/fix, stop_task to halt, or escalate to the human)`,
        }
      }
      const pendingProp = getPendingProposalForSourceTicket(c.db, args.ticketId, c.now())
      if (pendingProp) {
        return {
          ok: false,
          error: `ticket ${args.ticketId} is waiting for human approval on control proposal ${pendingProp.id}; cannot close via close_task`,
        }
      }
      const latestRep = getLatestNonProgressReport(c.db, args.ticketId)
      if (!latestRep || latestRep.status !== 'ready') {
        return {
          ok: false,
          error: `ticket ${args.ticketId} has no ready report to accept; use continue_task or escalate to the human`,
        }
      }
      cancelPendingEffectsForTicket(c.db, args.ticketId, [
        'role_card',
        'retry',
        'review_deadline',
        'relay_deadline',
      ])
      deleteStates(c.db, [
        `ticket_stopped:${args.ticketId}`,
        `review_cycle:${args.ticketId}`,
        `role_session_active:${args.ticketId}`,
        `plan_lead_attempts:${args.ticketId}`,
      ])
      journal(
        c,
        'ticket.closed',
        { ticketId: args.ticketId },
        {
          by: args.actor,
          via: scope.kind === 'plan' ? 'plan_orchestrator' : 'orchestration',
          ...(typeof row.planId === 'number' ? { planId: row.planId } : {}),
          reason,
        },
      )
      const unlockedTicketIds = endTicket(c, args.ticketId, 'plan_accepted')
      const planStatus =
        typeof row.planId === 'number'
          ? (() => {
              const p = getPlanById(c.db, row.planId)
              return p ? planStatusFromCode(p.status) : undefined
            })()
          : undefined
      c.notifyChange?.({
        kind: 'ticket',
        ticketId: args.ticketId,
        ...(typeof row.planId === 'number' ? { planId: row.planId } : {}),
      })
      if (typeof row.planId === 'number') {
        c.notifyChange?.({ kind: 'plan', planId: row.planId })
      }
      return {
        ok: true,
        ticketId: args.ticketId,
        unlockedTicketIds,
        ...(planStatus ? { planStatus } : {}),
      }
    },
  )
  if (res.ok) {
    void Promise.resolve(c.roleSessions?.cancel?.(args.ticketId)).catch(() => {})
  }
  return res
}

export interface RecentActivitySummary {
  id: number
  kind: ActivityKind
  summary: string
  status?: ActivityStatus
  durationMs?: number
  at: number
}

function summarizeActivityForInspect(a: ActivityView): RecentActivitySummary {
  let summary: string
  if (a.kind === 'thinking') {
    summary = 'thinking'
  } else if (a.kind === 'tool') {
    const tool = a.meta?.tool ?? a.text
    const base = [tool, a.meta?.target]
      .filter(Boolean)
      .join(' ')
      .replace(/\s+/g, ' ')
      .trim()
      .slice(0, 160)
    const err =
      a.meta?.status === 'error' && a.meta.detail
        ? ` — ${a.meta.detail.replace(/\s+/g, ' ').trim().slice(0, 120)}`
        : ''
    summary = `${base}${err}`
  } else {
    summary = a.text.replace(/\s+/g, ' ').trim().slice(0, 200)
  }
  return {
    id: a.id,
    kind: a.kind,
    summary,
    ...(a.meta?.status ? { status: a.meta.status } : {}),
    ...(typeof a.meta?.durationMs === 'number' ? { durationMs: a.meta.durationMs } : {}),
    at: a.at,
  }
}

export function inspectScopedTicket(
  c: Ctx,
  scope: OrchestrationScope,
  ticketId: string,
):
  | {
      ok: true
      ticket: {
        id: string
        title: string
        shortName: string
        phase: string
        role?: string
        project?: string
        stepKey?: string
        recentReports: { id: number; status: string; summary?: string; at: number }[]
        recentInputs: { id: number; author: string; text: string }[]
        recentActivity: RecentActivitySummary[]
      }
    }
  | { ok: false; error: string } {
  const check = assertTicketInScope(c, scope, ticketId)
  if (!check.ok) return check
  const { row } = check
  const placement = row.placement ? (JSON.parse(row.placement) as TicketPlacement) : undefined
  const titleValue = getState(c.db, `ticket_title:${ticketId}`)
  const stepRow =
    typeof row.planStepId === 'number' ? getPlanStepSummary(c.db, row.planStepId) : undefined
  const reports = [...listLatestNonProgressReportsForTicket(c.db, ticketId, 5)]
    .reverse()
    .map((r) => {
      const parsed = JSON.parse(r.data) as {
        summary?: string
        deliverable?: { title?: string; body?: string }
      }
      const summary = parsed.deliverable
        ? [parsed.deliverable.title, parsed.deliverable.body]
            .filter(Boolean)
            .join(': ')
            .slice(0, 600)
        : parsed.summary?.slice(0, 600)
      return { id: r.id, status: r.status, ...(summary ? { summary } : {}), at: r.at }
    })
  const inputs = listRecentTicketInputs(c.db, ticketId, 5).map((i) => {
    const parsed = JSON.parse(i.item) as ContextItem
    return { id: i.id, author: parsed.author, text: parsed.text.slice(0, 400) }
  })
  const recentActivity = listRecentTicketActivities(c.db, ticketId, 5).map(
    summarizeActivityForInspect,
  )

  return {
    ok: true,
    ticket: {
      id: row.id,
      title: titleValue ?? row.shortName,
      shortName: row.shortName,
      phase: phaseOf(c, row.id, row.ended, row.archived),
      ...(placement?.role ? { role: placement.role } : {}),
      ...(placement?.project ? { project: placement.project } : {}),
      ...(stepRow?.stepKey ? { stepKey: stepRow.stepKey } : {}),
      recentReports: reports,
      recentInputs: inputs,
      recentActivity,
    },
  }
}
