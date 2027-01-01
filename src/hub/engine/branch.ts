// Ticket branching: clone parent metadata, placement, and conversation history up to a
// checkpoint (or latest state) into a parallel child ticket with an isolated git worktree.
import { randomUUID } from 'node:crypto'
import type { Trigger } from '../../domain/trigger.ts'
import type { ContextItem, ProjectWorkspace } from '../../protocol/assignment.ts'
import {
  getLastLaunchedProfile,
  getLatestWriterSession,
  hasActiveAssignment,
  insertReport,
  listNonProgressReportsForTicket,
  listTicketAssignmentOrder,
} from '../repos/assignments.ts'
import { getTicketCheckpoint, listTicketCheckpoints } from '../repos/checkpoints.ts'
import { insertConversationEntry, listTicketConversationRows } from '../repos/conversations.ts'
import { getState, setState, setStateJson } from '../repos/kv.ts'
import {
  getTicketChannel,
  getTicketMandateRaw,
  getTicketMeta,
  getTicketPlacementRaw,
  insertClonedTicketInput,
  insertTicket,
  insertTicketInput,
  listTicketInputsWithTriggers,
  ticketShortNameExists,
  type TicketPlacement,
} from '../repos/tickets.ts'
import { getTriggerDataAndReceivedAt } from '../repos/triggers.ts'
import { findProjectByRef, projectWorkspaceOf } from '../shared/projects.ts'
import { tx } from '../store/db.ts'
import { journal } from '../store/journal.ts'
import { deliverFollowUp } from './assignments.ts'
import { BRANCH_SEED_KEY_PREFIX, notePhase, type Ctx, type TicketBranchSeed } from './context.ts'

export { BRANCH_SEED_KEY_PREFIX, type TicketBranchSeed }

export interface BranchTicketInput {
  ticketId: string
  checkpointId?: string
  name?: string
  prompt?: string
  by: { login: string; admin: boolean }
}

export type BranchTicketResult =
  | {
      ok: true
      ticketId: string
      shortName: string
      parentTicketId: string
      branchedFromCheckpointId?: string
    }
  | { ok: false; status: number; error: string; code?: string }

function sanitizeBranchShortName(raw: string): string {
  const cleaned = raw
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9._-]+/g, '-')
    .replace(/\.{2,}/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 48)
  return cleaned || 'branch'
}

function resolveBranchWorkspace(
  c: Ctx,
  placement: TicketPlacement | undefined,
): ProjectWorkspace | undefined {
  if (placement?.workspace) return placement.workspace
  if (placement && (placement.projectId || placement.project) && c.projects) {
    const project = findProjectByRef(c.projects, {
      id: placement.projectId,
      name: placement.project,
    })
    if (project) return projectWorkspaceOf(project)
  }
  return undefined
}

function formatReportContextText(status: string, data: Record<string, unknown>): string {
  const parts: string[] = []
  const summary = typeof data.summary === 'string' ? data.summary.trim() : ''
  if (summary) parts.push(summary)
  const deliverable = data.deliverable as
    | { title?: unknown; body?: unknown; links?: unknown }
    | undefined
  if (deliverable && typeof deliverable === 'object') {
    const title = typeof deliverable.title === 'string' ? deliverable.title.trim() : ''
    const body = typeof deliverable.body === 'string' ? deliverable.body.trim() : ''
    if (title || body) {
      parts.push([title ? `## ${title}` : '', body].filter(Boolean).join('\n\n'))
    }
  }
  const pr = typeof data.pr === 'string' ? data.pr.trim() : ''
  if (pr) parts.push(`PR: ${pr}`)
  return parts.length > 0 ? `[${status}] ${parts.join('\n\n')}` : `[${status}]`
}

function sanitizeClonedConversationEntry(
  body: Record<string, unknown>,
  childTicketId: string,
): Record<string, unknown> | null {
  const speaker = typeof body.speaker === 'string' && body.speaker.trim() ? body.speaker : undefined
  if (!speaker) return null
  const text = typeof body.text === 'string' ? body.text : ''
  const images = Array.isArray(body.images) && body.images.length > 0 ? body.images : undefined
  if (!text.trim() && !images) return null
  const cloned: Record<string, unknown> = {
    speaker,
    ticketId: childTicketId,
    to: childTicketId,
    text,
  }
  if (typeof body.author === 'string' && body.author.trim()) {
    cloned.author = body.author
  }
  if (typeof body.role === 'string' && body.role.trim()) {
    cloned.role = body.role
  }
  if (images) {
    cloned.images = images
  }
  return cloned
}

export async function branchTicket(c: Ctx, input: BranchTicketInput): Promise<BranchTicketResult> {
  const precheck = tx(c.db, () => {
    const parentMeta = getTicketMeta(c.db, input.ticketId)
    if (!parentMeta) {
      return { ok: false as const, status: 404, error: 'no such ticket' }
    }
    const placement = getTicketPlacementRaw<TicketPlacement>(c.db, input.ticketId) ?? undefined
    if (!input.by.admin && placement?.initiator !== input.by.login) {
      return {
        ok: false as const,
        status: 403,
        error: 'only the person who asked or an admin can branch it',
      }
    }
    if (hasActiveAssignment(c.db, input.ticketId)) {
      return {
        ok: false as const,
        status: 409,
        code: 'TICKET_RUNNING',
        error: 'cannot branch while an assignment is running; stop the ticket first',
      }
    }
    const targetCheckpoint = input.checkpointId
      ? getTicketCheckpoint(c.db, input.ticketId, input.checkpointId)
      : undefined
    if (input.checkpointId && !targetCheckpoint) {
      return {
        ok: false as const,
        status: 404,
        error: `checkpoint not found: ${input.checkpointId}`,
      }
    }
    const latestCheckpoint = targetCheckpoint ?? listTicketCheckpoints(c.db, input.ticketId, 1)[0]
    const childTicketId = `T-${randomUUID().slice(0, 8)}`
    const baseShort = input.name?.trim()
      ? sanitizeBranchShortName(input.name)
      : sanitizeBranchShortName(`${parentMeta.shortName}-branch`)
    let childShortName = baseShort
    if (ticketShortNameExists(c.db, childShortName)) {
      childShortName = `${baseShort}-${childTicketId.slice(2, 6).toLowerCase()}`
    }
    const channel = getTicketChannel(c.db, input.ticketId)
    const mandate = getTicketMandateRaw<Record<string, unknown>>(c.db, input.ticketId) ?? {}
    const parentTitle = getState(c.db, `ticket_title:${input.ticketId}`)
    const writerSessionRef = getLatestWriterSession(c.db, input.ticketId)
    const lastProfile = getLastLaunchedProfile(c.db, { ticketId: input.ticketId, role: 'work' })
    return {
      ok: true as const,
      parentMeta,
      placement,
      channel,
      mandate,
      targetCheckpoint,
      latestWorkspaceDir: latestCheckpoint?.workspaceDir,
      childTicketId,
      childShortName,
      parentTitle,
      writerSessionRef,
      lastProfile,
    }
  })

  if (!precheck.ok) return precheck

  const workspace = resolveBranchWorkspace(c, precheck.placement)
  const childWorkspace: ProjectWorkspace | undefined = workspace
    ? workspace.kind === 'local'
      ? { ...workspace, isolation: 'worktree' }
      : { ...workspace }
    : precheck.placement?.workspace
  let workspaceProvisioned = false
  if (c.executor.branchWorkspace) {
    const wsRes = await c.executor.branchWorkspace({
      parentShortName: precheck.parentMeta.shortName,
      ...(precheck.targetCheckpoint?.workspaceDir
        ? { parentWorkspaceDir: precheck.targetCheckpoint.workspaceDir }
        : precheck.latestWorkspaceDir
          ? { parentWorkspaceDir: precheck.latestWorkspaceDir }
          : {}),
      childShortName: precheck.childShortName,
      ...(workspace ? { workspace } : {}),
      ...(precheck.targetCheckpoint ? { checkpointRef: precheck.targetCheckpoint.ref } : {}),
    })
    if (!wsRes.ok) {
      return { ok: false, status: 500, error: wsRes.error }
    }
    workspaceProvisioned = wsRes.isolated
  }

  const cleanupProvisionedWorkspace = async () => {
    if (!workspaceProvisioned || !c.executor.cleanupWorkspace) return
    await Promise.resolve(
      c.executor.cleanupWorkspace({
        ticketId: precheck.childTicketId,
        shortName: precheck.childShortName,
        ...(childWorkspace ? { workspace: childWorkspace } : {}),
      }),
    ).catch(() => {})
  }

  let commitRes: { ok: true } | { ok: false; status: number; code?: string; error: string }
  try {
    commitRes = tx(c.db, () => {
      if (hasActiveAssignment(c.db, input.ticketId)) {
        return {
          ok: false as const,
          status: 409,
          code: 'TICKET_RUNNING',
          error: 'cannot branch while an assignment is running; stop the ticket first',
        }
      }

      const now = c.now()
      const basePlacement: TicketPlacement = precheck.placement
        ? { ...precheck.placement }
        : {
            capability: c.settings.defaultClass,
            dataClass: c.settings.placement.dataClasses.levels[0],
            initiator: input.by.login,
            source: 'gui',
          }
      // Branched tickets are standalone explorations, not bound to the parent Plan's execution
      // graph or read-only drafting mode (keeping placement.planId without SQL plan_id/plan_step_id
      // would also silently disable PR follows).
      delete basePlacement.planId
      delete basePlacement.planStepId
      if (basePlacement.mode === 'plan') {
        delete basePlacement.mode
      }
      const childPlacement: TicketPlacement = {
        ...basePlacement,
        ...(childWorkspace ? { workspace: childWorkspace } : {}),
        parentTicketId: input.ticketId,
        ...(precheck.targetCheckpoint
          ? { branchedFromCheckpointId: precheck.targetCheckpoint.id }
          : {}),
      }

      const childMandate: Record<string, unknown> = { ...precheck.mandate }
      delete childMandate.triggerId
      delete childMandate.longLived
      delete childMandate.planId
      delete childMandate.planStepId
      childMandate.parentTicketId = input.ticketId
      if (precheck.targetCheckpoint) {
        childMandate.branchedFromCheckpointId = precheck.targetCheckpoint.id
      }

      insertTicket(c.db, {
        id: precheck.childTicketId,
        shortName: precheck.childShortName,
        mandate: childMandate,
        channel: precheck.channel,
        placement: childPlacement,
        createdAt: now,
      })

      const explicitName = input.name?.trim()
      if (explicitName) {
        setState(c.db, `ticket_title:${precheck.childTicketId}`, explicitName)
      } else if (precheck.parentTitle?.trim()) {
        setState(
          c.db,
          `ticket_title:${precheck.childTicketId}`,
          `${precheck.parentTitle.trim()} (branch)`,
        )
      }

      // Determine cutoff for historical cloning when branching from a specific checkpoint.
      const targetCp = precheck.targetCheckpoint
      const cutoffAt = targetCp?.createdAt
      const excludedAssignmentIds = new Set<string>()
      if (targetCp?.assignmentId) {
        const order = listTicketAssignmentOrder(c.db, input.ticketId)
        const idx = order.findIndex((a) => a.id === targetCp.assignmentId)
        if (idx >= 0) {
          for (let i = idx; i < order.length; i++) {
            excludedAssignmentIds.add(order[i].id)
          }
        }
      }

      const historyContext: ContextItem[] = []
      let clonedInputs = 0
      let clonedReports = 0
      let clonedConversations = 0

      // 1. Clone parent's origin trigger (if stored in mandate.triggerId) as a historical input.
      const originTriggerId =
        typeof precheck.mandate.triggerId === 'string' ? precheck.mandate.triggerId : undefined
      if (originTriggerId) {
        const origin = getTriggerDataAndReceivedAt(c.db, originTriggerId)
        if (origin && (cutoffAt === undefined || origin.receivedAt <= cutoffAt)) {
          try {
            const trig = JSON.parse(origin.data) as Trigger
            if (trig.text?.trim()) {
              const item: ContextItem = {
                source: trig.source || 'gui',
                author: trig.actor?.login || basePlacement.initiator,
                url: String(trig.meta?.url ?? trig.threadUrl ?? `branch://${input.ticketId}`),
                ...(typeof trig.meta?.title === 'string' ? { title: trig.meta.title } : {}),
                text: trig.text,
              }
              insertClonedTicketInput(c.db, precheck.childTicketId, item, 'branch-seed')
              historyContext.push(item)
              clonedInputs++
            }
          } catch {
            // Ignore malformed origin trigger data.
          }
        }
      }

      // 2. Clone parent's input rows up to the branch point.
      const parentInputs = listTicketInputsWithTriggers(c.db, input.ticketId)
      for (const row of parentInputs) {
        if (row.assignmentId && excludedAssignmentIds.has(row.assignmentId)) continue
        if (cutoffAt !== undefined && row.receivedAt !== null && row.receivedAt > cutoffAt) continue
        insertClonedTicketInput(c.db, precheck.childTicketId, row.item, 'branch-seed')
        historyContext.push(row.item)
        clonedInputs++
      }

      // 3. Clone parent's non-progress report rows up to the branch point.
      const parentReports = listNonProgressReportsForTicket(c.db, input.ticketId)
      for (const rep of parentReports) {
        if (excludedAssignmentIds.has(rep.assignmentId)) continue
        if (cutoffAt !== undefined && rep.at > cutoffAt) continue
        let parsedData: Record<string, unknown> = {}
        try {
          const parsed = JSON.parse(rep.data) as unknown
          if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
            parsedData = parsed as Record<string, unknown>
          }
        } catch {
          // leave empty
        }
        insertReport(c.db, {
          ticketId: precheck.childTicketId,
          assignmentId: 'branch-seed',
          status: rep.status,
          data: parsedData,
          at: rep.at,
        })
        historyContext.push({
          source: 'branch_history',
          author: 'assistant',
          url: `ticket://${input.ticketId}/report/${rep.id}`,
          text: formatReportContextText(rep.status, parsedData),
        })
        clonedReports++
      }

      // 4. Clone plain conversation entries for the parent ticket up to the branch point,
      // stripping interactive card payloads and cross-ticket references (questionId, planId,
      // originMeta, triggerId, etc.).
      const parentConvRows = listTicketConversationRows(
        c.db,
        input.ticketId,
        cutoffAt !== undefined ? { upToAt: cutoffAt } : undefined,
      )
      for (const row of parentConvRows) {
        const clonedEntry = sanitizeClonedConversationEntry(row.body, precheck.childTicketId)
        if (!clonedEntry) continue
        insertConversationEntry(c.db, clonedEntry, row.at)
        clonedConversations++
      }

      // Persist branch seed for the first assignment on this child ticket.
      // Only fork native Claude Code session when branching from the latest turn (no historical checkpoint).
      const seed: TicketBranchSeed = {
        parentTicketId: input.ticketId,
        ...(targetCp ? { branchedFromCheckpointId: targetCp.id } : {}),
        historyContext,
        ...(!targetCp && precheck.writerSessionRef
          ? {
              forkFromSessionRef: precheck.writerSessionRef,
              ...(precheck.lastProfile ? { forkFromProfile: precheck.lastProfile } : {}),
            }
          : {}),
      }
      setStateJson(c.db, `${BRANCH_SEED_KEY_PREFIX}${precheck.childTicketId}`, seed)

      journal(
        c,
        'ticket.branched',
        { ticketId: precheck.childTicketId },
        {
          parentTicketId: input.ticketId,
          ...(targetCp ? { checkpointId: targetCp.id } : {}),
          by: input.by.login,
          clonedInputs,
          clonedReports,
          clonedConversations,
        },
      )

      const initialPrompt = input.prompt?.trim()
      if (initialPrompt) {
        insertTicketInput(c.db, precheck.childTicketId, null, {
          source: childPlacement.source || 'gui',
          author: input.by.login,
          url: `branch://${precheck.childTicketId}`,
          text: initialPrompt,
        })
        insertConversationEntry(
          c.db,
          {
            speaker: 'person',
            author: input.by.login,
            ticketId: precheck.childTicketId,
            to: precheck.childTicketId,
            text: initialPrompt,
          },
          now,
        )
        deliverFollowUp(c, precheck.childTicketId)
      }

      notePhase(c, precheck.childTicketId)
      return { ok: true as const }
    })
  } catch (err) {
    await cleanupProvisionedWorkspace()
    throw err
  }

  if (!commitRes.ok) {
    await cleanupProvisionedWorkspace()
    return commitRes
  }

  c.notifyChange?.({ kind: 'ticket', ticketId: precheck.childTicketId })
  return {
    ok: true,
    ticketId: precheck.childTicketId,
    shortName: precheck.childShortName,
    parentTicketId: input.ticketId,
    ...(precheck.targetCheckpoint
      ? { branchedFromCheckpointId: precheck.targetCheckpoint.id }
      : {}),
  }
}
