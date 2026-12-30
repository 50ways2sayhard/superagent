// Plan library & PlanSession lifecycle routes.
import type { parseImagesInput } from '../../hub/shared/images.ts'
import {
  isPlanStatus,
  type PlanStatus,
  type PlanStepInput,
  type UpdatePlanPatch,
} from '../../hub/orchestration/plans/plans.ts'
import {
  canGlobalDebug,
  canReadPlan,
  fail,
  parseOptionalReplyToId,
  planChannelImages,
  requireNonEmpty,
  resolveRequestId,
  type RouteDef,
} from './types.ts'

export const planRoutes: Record<string, RouteDef> = {
  plans: {
    run: async (d, user, b) => {
      if (!d.listPlans) return fail(501, 'plans are not enabled on this hub')
      const projectId = requireNonEmpty(b?.projectId)
      const project = requireNonEmpty(b?.project)
      const rawStatus = requireNonEmpty(b?.status)
      if (rawStatus && !isPlanStatus(rawStatus))
        return fail(400, `unknown plan status "${rawStatus}"`)
      const includeArchived =
        b?.includeArchived === true || b?.includeArchived === 'true' || b?.includeArchived === '1'
      const globalRead = canGlobalDebug(user)
      const plans = d.listPlans({
        ...(projectId ? { projectId } : {}),
        ...(project ? { project } : {}),
        ...(rawStatus ? { status: rawStatus as PlanStatus } : {}),
        ...(includeArchived ? { includeArchived: true } : {}),
        ...(globalRead ? {} : { initiator: user.login }),
      })
      return { plans }
    },
  },
  'plans/detail': {
    run: async (d, user, b) => {
      if (!d.getPlan) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const planRef = typeof ref === 'number' ? ref : String(ref)
      if (!canReadPlan(d, user, planRef, { allowGlobalDebug: true })) {
        return fail(403, 'forbidden')
      }
      let includeArtifactBodies: boolean | undefined
      if (
        b?.includeArtifactBodies !== undefined &&
        b.includeArtifactBodies !== null &&
        b.includeArtifactBodies !== ''
      ) {
        if (typeof b.includeArtifactBodies === 'boolean') {
          includeArtifactBodies = b.includeArtifactBodies
        } else if (b.includeArtifactBodies === 'true' || b.includeArtifactBodies === 'false') {
          includeArtifactBodies = b.includeArtifactBodies === 'true'
        } else {
          return fail(400, 'includeArtifactBodies must be a boolean')
        }
      }
      const plan =
        includeArtifactBodies !== undefined
          ? d.getPlan(planRef, { includeArtifactBodies })
          : d.getPlan(planRef)
      return plan ? { plan } : fail(404, `no such plan ${ref}`)
    },
  },
  'plans/create': {
    run: async (d, user, b) => {
      if (!d.createPlan) return fail(501, 'plans are not enabled on this hub')
      const title = requireNonEmpty(b?.title)
      if (!title) return fail(400, 'title is required')
      const steps = Array.isArray(b?.steps) ? (b.steps as PlanStepInput[]) : undefined
      const res = d.createPlan({
        title,
        ...(typeof b?.slug === 'string' && b.slug.trim() ? { slug: b.slug.trim() } : {}),
        ...(typeof b?.summary === 'string' ? { summary: b.summary } : {}),
        ...(typeof b?.bodyMarkdown === 'string' ? { bodyMarkdown: b.bodyMarkdown } : {}),
        ...(typeof b?.projectId === 'string' && b.projectId.trim()
          ? { projectId: b.projectId.trim() }
          : {}),
        ...(typeof b?.project === 'string' && b.project.trim()
          ? { project: b.project.trim() }
          : {}),
        ...(typeof b?.orchestratorRoleId === 'string' && b.orchestratorRoleId.trim()
          ? { orchestratorRoleId: b.orchestratorRoleId.trim() }
          : {}),
        ...(typeof b?.orchestratorRole === 'string' && b.orchestratorRole.trim()
          ? { orchestratorRole: b.orchestratorRole.trim() }
          : {}),
        ...(b?.syncToProjectFile === true ? { syncToProjectFile: true } : {}),
        initiator: user.login,
        status: 'pending_review',
        ...(steps ? { steps } : {}),
      })
      return res.ok ? { plan: res.plan } : fail(res.status, res.error)
    },
  },
  'plans/update': {
    run: async (d, user, b) => {
      if (!d.updatePlan) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const patch: UpdatePlanPatch = {
        ...(b?.title !== undefined ? { title: String(b.title) } : {}),
        ...(b?.slug !== undefined ? { slug: String(b.slug) } : {}),
        ...(b?.summary !== undefined ? { summary: String(b.summary) } : {}),
        ...(b?.bodyMarkdown !== undefined ? { bodyMarkdown: String(b.bodyMarkdown) } : {}),
        ...(b?.projectId !== undefined
          ? { projectId: b.projectId === null ? null : String(b.projectId) }
          : {}),
        ...(b?.project !== undefined
          ? { project: b.project === null ? null : String(b.project) }
          : {}),
        ...(b?.orchestratorRoleId !== undefined
          ? {
              orchestratorRoleId:
                b.orchestratorRoleId === null ? null : String(b.orchestratorRoleId),
            }
          : {}),
        ...(b?.orchestratorRole !== undefined
          ? { orchestratorRole: b.orchestratorRole === null ? null : String(b.orchestratorRole) }
          : {}),
        ...(typeof b?.syncToProjectFile === 'boolean'
          ? { syncToProjectFile: b.syncToProjectFile }
          : {}),
        ...(Array.isArray(b?.steps) ? { steps: b.steps as PlanStepInput[] } : {}),
      }
      const res = d.updatePlan(typeof ref === 'number' ? ref : String(ref), patch, user)
      return res.ok ? { plan: res.plan } : fail(res.status, res.error)
    },
  },
  'plans/execute': {
    run: async (d, user, b) => {
      if (!d.executePlan) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const mode = b?.mode === 'backlog' ? 'backlog' : 'auto'
      const stepKeys = Array.isArray(b?.stepKeys)
        ? b.stepKeys.map((k: unknown) => String(k))
        : undefined
      const roleOverrides =
        b?.roleOverrides && typeof b.roleOverrides === 'object' && !Array.isArray(b.roleOverrides)
          ? Object.fromEntries(
              Object.entries(b.roleOverrides as Record<string, unknown>).map(([k, v]) => [
                k,
                String(v),
              ]),
            )
          : undefined
      const res = d.executePlan(typeof ref === 'number' ? ref : String(ref), {
        mode,
        stepKeys,
        roleOverrides,
        by: user,
      })
      return res.ok ? res.result : fail(res.status, res.error)
    },
  },
  'plans/start-backlog': {
    run: async (d, user, b) => {
      if (!d.startPlanBacklog) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const ticketIds = Array.isArray(b?.ticketIds)
        ? b.ticketIds.map((t: unknown) => String(t))
        : undefined
      const res = d.startPlanBacklog(typeof ref === 'number' ? ref : String(ref), {
        ticketIds,
        by: user,
      })
      return res.ok
        ? { plan: res.plan, startedTicketIds: res.startedTicketIds }
        : fail(res.status, res.error)
    },
  },
  'plans/accept': {
    run: async (d, user, b) => {
      if (!d.acceptPlan) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const skipHookIds = Array.isArray(b?.skipHookIds)
        ? b.skipHookIds.map((x: unknown) => String(x)).filter(Boolean)
        : undefined
      const approvedPlanHookIds = Array.isArray(b?.approvedPlanHookIds)
        ? b.approvedPlanHookIds.map((x: unknown) => String(x)).filter(Boolean)
        : undefined
      const res = d.acceptPlan(typeof ref === 'number' ? ref : String(ref), {
        by: user,
        ...(skipHookIds?.length ? { skipHookIds } : {}),
        ...(approvedPlanHookIds?.length ? { approvedPlanHookIds } : {}),
      })
      return res.ok ? { plan: res.plan } : fail(res.status, res.error)
    },
  },
  'plans/cancel': {
    run: async (d, user, b) => {
      if (!d.cancelPlan) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const skipHookIds = Array.isArray(b?.skipHookIds)
        ? b.skipHookIds.map((x: unknown) => String(x)).filter(Boolean)
        : undefined
      const approvedPlanHookIds = Array.isArray(b?.approvedPlanHookIds)
        ? b.approvedPlanHookIds.map((x: unknown) => String(x)).filter(Boolean)
        : undefined
      const res = d.cancelPlan(typeof ref === 'number' ? ref : String(ref), {
        stopRunningTickets: b?.stopRunningTickets === true,
        ...(typeof b?.reason === 'string' && b.reason.trim() ? { reason: b.reason.trim() } : {}),
        ...(skipHookIds?.length ? { skipHookIds } : {}),
        ...(approvedPlanHookIds?.length ? { approvedPlanHookIds } : {}),
        by: user,
      })
      return res.ok ? { plan: res.plan } : fail(res.status, res.error)
    },
  },
  'plans/archive': {
    run: async (d, user, b) => {
      if (!d.archivePlan) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const res = d.archivePlan(typeof ref === 'number' ? ref : String(ref), user)
      return res.ok ? { plan: res.plan } : fail(res.status, res.error)
    },
  },
  'plans/unarchive': {
    run: async (d, user, b) => {
      if (!d.unarchivePlan) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const res = d.unarchivePlan(typeof ref === 'number' ? ref : String(ref), user)
      return res.ok ? { plan: res.plan } : fail(res.status, res.error)
    },
  },
  'plans/delete': {
    run: async (d, user, b) => {
      if (!d.deletePlan) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const res = d.deletePlan(typeof ref === 'number' ? ref : String(ref), { by: user })
      return res.ok
        ? { deleted: true, planId: res.deletedPlanId, slug: res.slug }
        : fail(res.status, res.error)
    },
  },
  'plans/export': {
    run: async (d, user, b) => {
      if (!d.exportPlan) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const res = d.exportPlan(typeof ref === 'number' ? ref : String(ref), user, {
        writeToProject: b?.writeToProject === true,
      })
      return res.ok ? { export: res.result } : fail(res.status, res.error)
    },
  },
  'plans/message': {
    run: async (d, user, b) => {
      if (!d.sendPlanMessage) return fail(501, 'plan sessions are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const planRef = typeof ref === 'number' ? ref : String(ref)
      if (d.getPlanOwner || d.getPlan) {
        const plan = d.getPlanOwner ? d.getPlanOwner(planRef) : d.getPlan?.(planRef)
        if (!plan) return fail(404, `no such plan ${planRef}`)
        if (!user.admin && plan.initiator !== user.login) {
          return fail(403, 'only the plan initiator or an admin can message this plan')
        }
      }
      let images: ReturnType<typeof parseImagesInput> = []
      const req = resolveRequestId(b?.requestId)
      if (!req.ok) return fail(400, req.error)
      const stored = await planChannelImages(d, b?.images, req.value)
      if (!stored.ok) return fail(400, stored.error)
      images = stored.images
      const reply = parseOptionalReplyToId(b?.replyToId)
      if (!reply.ok) return fail(400, reply.error)
      const res = d.sendPlanMessage(planRef, {
        text: String(b?.text ?? ''),
        by: user,
        ...(typeof b?.requestId === 'string' && b.requestId.trim()
          ? { triggerId: `gui:plan_msg:${req.value}` }
          : {}),
        ...(images.length ? { images } : {}),
        ...(reply.replyToId !== undefined ? { replyToId: reply.replyToId } : {}),
      })
      return res.ok
        ? {
            ok: true,
            planId: res.planId,
            sessionId: res.sessionId,
            messageId: res.messageId,
            routedTo: 'plan_session',
          }
        : fail(res.status, res.error)
    },
  },
  'plans/activity': {
    run: async (d, user, b) => {
      if (!d.planActivity) return fail(501, 'plans are not enabled on this hub')
      const ref = b?.planId ?? b?.id ?? b?.slug ?? b?.planRef
      if (ref === undefined || ref === null || String(ref).trim() === '')
        return fail(400, 'planId or slug is required')
      const after =
        b?.after !== undefined && b?.after !== null && b?.after !== '' ? Number(b.after) : 0
      if (!Number.isInteger(after) || after < 0) return fail(400, 'invalid after')
      const res = d.planActivity(typeof ref === 'number' ? ref : String(ref), after, user)
      return res.ok ? { items: res.items } : fail(res.status, res.error)
    },
  },
}
