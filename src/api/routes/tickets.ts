// Ticket lifecycle, listing, dependencies, snooze, and deliverables routes.
import { isSecretDataClass } from '../../protocol/assignment.ts'
import {
  DEFAULT_MAX_TRANSCRIPT_BYTES,
  MAX_TRANSCRIPT_ITEMS,
  renderTicketTranscript,
} from '../../hub/inspect/transcript.ts'
import type {
  DeliverableFilter,
  DeliverableViewKind,
  TicketFilter,
} from '../../hub/inspect/views.ts'
import { isSnoozeTargetKind, type SnoozeTargetKind } from '../../hub/services/snooze.ts'
import {
  ACTIVITY_TAIL,
  canGlobalDebug,
  canReadTicket,
  fail,
  requireNonEmpty,
  resolveRequestId,
  submitClientReply,
  type RouteDef,
} from './types.ts'

const VALID_DELIVERABLE_KINDS = new Set<DeliverableViewKind>([
  'summary',
  'plan_doc',
  'pr',
  'diff',
  'document',
  'report',
  'handoff',
  'file',
  'link',
])

export function hasSnoozeMutationParams(b: unknown): boolean {
  if (!b || typeof b !== 'object') return false
  const rec = b as Record<string, unknown>
  return rec.targetId !== undefined || rec.snoozedUntil !== undefined || rec.clear !== undefined
}

export const ticketRoutes: Record<string, RouteDef> = {
  reopen: {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b.ticketId)
      if (!ticketId) return fail(400, 'ticketId is required')
      if (!String(b.text ?? '').trim() && !Array.isArray(b.images))
        return fail(400, 'say what to do next')
      const req = resolveRequestId(b.requestId)
      if (!req.ok) return fail(400, req.error)
      const hasGuiReplyRef = Number.isInteger(Number(b.replyToId)) && Number(b.replyToId) > 0
      const thread =
        d.queries.listClientThreads(ticketId)[0] ?? `${hasGuiReplyRef ? 'gui' : 'cli'}:${req.value}`
      const r = d.reopenTicket(ticketId, user, thread)
      if (r === 'not_found') return fail(404, 'no such ticket')
      if (r === 'forbidden') return fail(403, 'only the person who asked or an admin can reopen it')
      if (r === 'open')
        return fail(409, 'that ticket is still open; use superagent reply', {
          code: 'TICKET_ALREADY_OPEN',
        })
      return submitClientReply(d, user, { ...b, ticketId, requestId: req.value })
    },
  },
  stop: {
    run: async (d, user, b) => {
      const id = requireNonEmpty(b.ticketId) ?? requireNonEmpty(b.ref)
      if (!id) return fail(400, 'ticketId is required')
      if (!d.stopTicket) return fail(501, 'stop is not supported')
      const r = d.stopTicket(id, user, b.reason ? String(b.reason) : undefined)
      if (r === 'not_found') return fail(404, 'no such ticket')
      if (r === 'forbidden') return fail(403, 'only the person who asked or an admin can stop it')
      if (r === 'ended')
        return fail(409, 'that ticket has already ended', { code: 'TICKET_ALREADY_ENDED' })
      return { ticketId: id, status: 'stopped', phase: 'person/answer' }
    },
  },
  retry: {
    run: async (d, user, b) => {
      const id = requireNonEmpty(b.ticketId) ?? requireNonEmpty(b.ref)
      if (!id) return fail(400, 'ticketId is required')
      if (!d.retryTicket) return fail(501, 'retry is not supported')
      if (b.fresh !== undefined && typeof b.fresh !== 'boolean') {
        return fail(400, 'fresh must be a boolean')
      }
      if (b.profile !== undefined && (typeof b.profile !== 'string' || !b.profile.trim())) {
        return fail(400, 'profile must be a non-empty string')
      }
      const fresh = b.fresh === true ? true : undefined
      const profile = typeof b.profile === 'string' ? b.profile.trim() : undefined
      const r = d.retryTicket(id, user, {
        ...(fresh ? { fresh } : {}),
        ...(profile ? { profile } : {}),
      })
      if (r === 'not_found') return fail(404, 'no such ticket')
      if (r === 'forbidden') return fail(403, 'only the person who asked or an admin can retry it')
      if (r === 'ended')
        return fail(409, 'that ticket has already ended', { code: 'TICKET_ALREADY_ENDED' })
      if (r === 'busy')
        return fail(409, 'that ticket is already running or queued', { code: 'TICKET_BUSY' })
      if (r === 'unknown_profile') return fail(400, `unknown executor profile: ${profile}`)
      if (r === 'incompatible_profile')
        return fail(
          400,
          `executor profile "${profile}" is not compatible with this ticket's capability or data class`,
        )
      const cursor = d.queries.listTicketMessages(id, 0).at(-1)?.id ?? 0
      const activityCursor = d.queries.listTicketActivity(id, 0, 1).at(-1)?.id ?? 0
      return {
        ticketId: id,
        status: 'retried',
        phase: d.inspect.ticket(id)?.phase ?? 'working',
        cursor,
        activityCursor,
      }
    },
  },
  close: {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b.ticketId)
      if (!ticketId) return fail(400, 'ticketId is required')
      const r = d.closeTicket(ticketId, user, b.reason ? String(b.reason) : undefined)
      if (r === 'not_found') return fail(404, 'no such ticket')
      if (r === 'forbidden') return fail(403, 'only the person who asked or an admin can close it')
      if (r === 'ended')
        return fail(409, 'that ticket has already ended', { code: 'TICKET_ALREADY_ENDED' })
      return {}
    },
  },
  archive: {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b.ticketId)
      if (!ticketId) return fail(400, 'ticketId is required')
      const r = d.archiveTicket(ticketId, user, b.reason ? String(b.reason) : undefined)
      if (r === 'not_found') return fail(404, 'no such ticket')
      if (r === 'forbidden')
        return fail(403, 'only the person who asked or an admin can archive it')
      if (r === 'already_archived') return fail(409, 'that ticket is already archived')
      if (r === 'in_progress')
        return fail(409, 'cannot archive an in-progress ticket; close it first')
      return {}
    },
  },
  unarchive: {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b.ticketId)
      if (!ticketId) return fail(400, 'ticketId is required')
      const r = d.unarchiveTicket(ticketId, user)
      if (r === 'not_found') return fail(404, 'no such ticket')
      if (r === 'forbidden')
        return fail(403, 'only the person who asked or an admin can unarchive it')
      if (r === 'not_archived') return fail(409, 'that ticket is not archived')
      return {}
    },
  },
  'tickets/export': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      if (!user.admin && !canReadTicket(d, user, ticketId)) {
        return fail(403, 'forbidden')
      }
      if (!d.queries.ticketExists(ticketId)) {
        return fail(404, 'no such ticket')
      }
      const placement = d.queries.getTicketPlacement(ticketId)
      if (
        isSecretDataClass(placement?.dataClass) &&
        (!user.admin || user.scope === 'readonly_debug')
      ) {
        return fail(403, 'transcript export is restricted to admins on secret data-class tickets')
      }
      const parseBoolOpt = (
        val: unknown,
        name: string,
      ): { ok: true; value?: boolean } | { ok: false; error: string } => {
        if (val === undefined || val === null || val === '') return { ok: true }
        if (typeof val === 'boolean') return { ok: true, value: val }
        if (val === 'true') return { ok: true, value: true }
        if (val === 'false') return { ok: true, value: false }
        return { ok: false, error: `${name} must be a boolean` }
      }
      const tsOpt = parseBoolOpt(b?.includeTimestamps, 'includeTimestamps')
      if (!tsOpt.ok) return fail(400, tsOpt.error)
      const toolOpt = parseBoolOpt(b?.includeToolSummaries, 'includeToolSummaries')
      if (!toolOpt.ok) return fail(400, toolOpt.error)
      const ticketView = d.inspect.ticket(ticketId)
      const rawInputs = d.queries.listTicketInputs(ticketId, undefined, {
        limit: MAX_TRANSCRIPT_ITEMS + 1,
        excludeImages: true,
      })
      const rawMessages = d.queries.listTicketMessages(ticketId, 0, {
        limit: MAX_TRANSCRIPT_ITEMS + 1,
      })
      const truncated =
        rawInputs.length > MAX_TRANSCRIPT_ITEMS || rawMessages.length > MAX_TRANSCRIPT_ITEMS
      const inputs = rawInputs.slice(0, MAX_TRANSCRIPT_ITEMS)
      const messages = rawMessages.slice(0, MAX_TRANSCRIPT_ITEMS)
      const activity =
        toolOpt.value === false ? [] : d.queries.listTicketActivity(ticketId, 0, ACTIVITY_TAIL)
      return renderTicketTranscript({
        ticketId,
        title: ticketView?.title,
        phase: ticketView?.phase,
        inputs,
        messages,
        activity,
        includeTimestamps: tsOpt.value,
        includeToolSummaries: toolOpt.value,
        maxBytes: DEFAULT_MAX_TRANSCRIPT_BYTES,
        truncated,
        now: d.now?.(),
      })
    },
  },
  'tickets/checkpoints': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      if (!d.listCheckpoints) return fail(501, 'checkpoints are not enabled on this hub')
      const res = await d.listCheckpoints(ticketId, user)
      if (!res.ok) return fail(res.status, res.error)
      return {
        ticketId: res.ticketId,
        isGitWorkspace: res.isGitWorkspace,
        hasUncommittedChanges: res.hasUncommittedChanges,
        checkpoints: res.checkpoints,
      }
    },
  },
  'tickets/checkpoint-diff': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      const checkpointId = requireNonEmpty(b?.checkpointId)
      if (!checkpointId) return fail(400, 'checkpointId is required')
      if (!d.diffCheckpoint) return fail(501, 'checkpoint diff is not enabled on this hub')
      const res = await d.diffCheckpoint(ticketId, checkpointId, user)
      if (!res.ok) return fail(res.status, res.error)
      return {
        ticketId: res.ticketId,
        checkpointId: res.checkpointId,
        files: res.files,
        totalAdditions: res.totalAdditions,
        totalDeletions: res.totalDeletions,
        truncated: res.truncated,
      }
    },
  },
  'tickets/rewind': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      if (!d.rewindTicket) return fail(501, 'checkpoints are not enabled on this hub')
      const checkpointId = requireNonEmpty(b?.checkpointId)
      const res = await d.rewindTicket(ticketId, checkpointId, user)
      if (!res.ok) return fail(res.status, res.error)
      return {
        ok: true,
        ticketId: res.ticketId,
        restoredCheckpoint: res.restoredCheckpoint,
        safetyCheckpoint: res.safetyCheckpoint,
      }
    },
  },
  'tickets/branch': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      if (!d.branchTicket) return fail(501, 'ticket branching is not enabled on this hub')
      if (
        b?.checkpointId !== undefined &&
        b.checkpointId !== null &&
        typeof b.checkpointId !== 'string'
      ) {
        return fail(400, 'checkpointId must be a string')
      }
      if (b?.name !== undefined && b.name !== null && typeof b.name !== 'string') {
        return fail(400, 'name must be a string')
      }
      if (b?.prompt !== undefined && b.prompt !== null && typeof b.prompt !== 'string') {
        return fail(400, 'prompt must be a string')
      }
      const checkpointId = requireNonEmpty(b?.checkpointId)
      const name = requireNonEmpty(b?.name)
      const prompt = requireNonEmpty(b?.prompt)
      const res = await d.branchTicket({
        ticketId,
        ...(checkpointId ? { checkpointId } : {}),
        ...(name ? { name } : {}),
        ...(prompt ? { prompt } : {}),
        by: user,
      })
      if (!res.ok) return fail(res.status, res.error, res.code ? { code: res.code } : undefined)
      return {
        ok: true,
        ticket: d.inspect.ticket(res.ticketId),
        parentTicketId: res.parentTicketId,
        ...(res.branchedFromCheckpointId
          ? { branchedFromCheckpointId: res.branchedFromCheckpointId }
          : {}),
      }
    },
  },
  tickets: {
    run: async (d, user, b) => {
      const MAX_TICKET_IDS = 500
      let includeArchived = false
      if (
        b?.includeArchived !== undefined &&
        b.includeArchived !== null &&
        b.includeArchived !== ''
      ) {
        if (typeof b.includeArchived === 'boolean') {
          includeArchived = b.includeArchived
        } else if (b.includeArchived === 'true' || b.includeArchived === '1') {
          includeArchived = true
        } else if (b.includeArchived === 'false' || b.includeArchived === '0') {
          includeArchived = false
        } else {
          return fail(400, 'includeArchived must be a boolean')
        }
      }
      let ticketIds: string[] | undefined
      if (b?.ticketIds !== undefined && b.ticketIds !== null) {
        if (!Array.isArray(b.ticketIds)) {
          return fail(400, 'ticketIds must be an array of ticket IDs')
        }
        if (b.ticketIds.length > MAX_TICKET_IDS) {
          return fail(400, `ticketIds must contain at most ${MAX_TICKET_IDS} IDs`)
        }
        const normalized: string[] = []
        for (const raw of b.ticketIds) {
          if (typeof raw !== 'string') {
            return fail(400, 'ticketIds must contain only strings')
          }
          const trimmed = raw.trim()
          if (trimmed) normalized.push(trimmed)
        }
        ticketIds = normalized
      }
      const phase = requireNonEmpty(b?.phase)
      const project = requireNonEmpty(b?.project)
      const search = requireNonEmpty(b?.search)
      let limit: number | undefined
      if (b?.limit !== undefined && b.limit !== null && b.limit !== '') {
        const n = Number(b.limit)
        if (!Number.isInteger(n) || n <= 0) return fail(400, 'limit must be a positive integer')
        limit = n
      }
      const filter: TicketFilter = {
        ...(canGlobalDebug(user) ? {} : { initiator: user.login }),
        ...(includeArchived ? { includeArchived: true } : {}),
        ...(ticketIds !== undefined ? { ticketIds } : {}),
        ...(phase ? { phase } : {}),
        ...(project ? { project } : {}),
        ...(search ? { search } : {}),
        ...(limit !== undefined ? { limit } : {}),
      }
      return {
        tickets: d.inspect.tickets(Object.keys(filter).length > 0 ? filter : undefined),
      }
    },
  },
  'tickets/deps': {
    run: async (d, user, b) => {
      if (!d.setTicketDeps) return fail(501, 'ticket dependencies are not enabled on this hub')
      const ticketId = requireNonEmpty(b?.ticketId)
      if (!ticketId) return fail(400, 'ticketId is required')
      if (!Array.isArray(b?.dependsOn)) return fail(400, 'dependsOn must be an array of ticket IDs')
      const res = d.setTicketDeps(ticketId, b.dependsOn, user)
      if (!res.ok) return fail(res.status, res.error)
      return { ticket: d.inspect.ticket(ticketId), unlocked: res.unlocked }
    },
  },
  'tickets/start': {
    run: async (d, user, b) => {
      if (!d.startTicket) return fail(501, 'ticket backlog start is not enabled on this hub')
      const ticketId = requireNonEmpty(b?.ticketId)
      if (!ticketId) return fail(400, 'ticketId is required')
      const res = d.startTicket(ticketId, user)
      if (!res.ok) return fail(res.status, res.error)
      return { ticket: d.inspect.ticket(ticketId), started: res.started }
    },
  },
  'tickets/todos': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      if (!d.listTicketTodos) return fail(501, 'ticket todos are not enabled on this hub')
      const res = d.listTicketTodos(ticketId, user)
      if (!res.ok) return fail(res.status, res.error, res.code ? { code: res.code } : undefined)
      return {
        ticketId: res.ticketId,
        todos: res.todos,
        openCount: res.openCount,
        totalCount: res.totalCount,
      }
    },
  },
  'tickets/todos/create': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      const content = typeof b?.content === 'string' ? b.content : ''
      if (!content.trim()) return fail(400, 'content is required')
      const statusRaw = b?.status
      if (
        statusRaw !== undefined &&
        statusRaw !== 'pending' &&
        statusRaw !== 'in_progress' &&
        statusRaw !== 'completed'
      ) {
        return fail(400, 'status must be pending, in_progress, or completed')
      }
      if (!d.createTicketTodo) return fail(501, 'ticket todos are not enabled on this hub')
      const res = d.createTicketTodo(
        ticketId,
        { content, ...(statusRaw !== undefined ? { status: statusRaw } : {}) },
        user,
      )
      if (!res.ok) return fail(res.status, res.error, res.code ? { code: res.code } : undefined)
      return {
        ticketId: res.ticketId,
        todo: res.todo,
        todos: res.todos,
        openCount: res.openCount,
        totalCount: res.totalCount,
      }
    },
  },
  'tickets/todos/update': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      const todoId = requireNonEmpty(b?.todoId) ?? requireNonEmpty(b?.id)
      if (!todoId) return fail(400, 'todoId is required')
      const hasContent = b?.content !== undefined
      const hasStatus = b?.status !== undefined
      if (!hasContent && !hasStatus) {
        return fail(400, 'content or status is required')
      }
      if (hasContent && (typeof b.content !== 'string' || !b.content.trim())) {
        return fail(400, 'content must be a non-empty string')
      }
      if (
        hasStatus &&
        b.status !== 'pending' &&
        b.status !== 'in_progress' &&
        b.status !== 'completed'
      ) {
        return fail(400, 'status must be pending, in_progress, or completed')
      }
      if (!d.updateTicketTodo) return fail(501, 'ticket todos are not enabled on this hub')
      const res = d.updateTicketTodo(
        ticketId,
        todoId,
        {
          ...(hasContent ? { content: b.content as string } : {}),
          ...(hasStatus ? { status: b.status as 'pending' | 'in_progress' | 'completed' } : {}),
        },
        user,
      )
      if (!res.ok) return fail(res.status, res.error, res.code ? { code: res.code } : undefined)
      return {
        ticketId: res.ticketId,
        todo: res.todo,
        todos: res.todos,
        openCount: res.openCount,
        totalCount: res.totalCount,
      }
    },
  },
  'tickets/todos/toggle': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      const todoId = requireNonEmpty(b?.todoId) ?? requireNonEmpty(b?.id)
      if (!todoId) return fail(400, 'todoId is required')
      if (b?.completed !== undefined && typeof b.completed !== 'boolean') {
        return fail(400, 'completed must be a boolean')
      }
      if (!d.toggleTicketTodo) return fail(501, 'ticket todos are not enabled on this hub')
      const res = d.toggleTicketTodo(
        ticketId,
        todoId,
        typeof b?.completed === 'boolean' ? b.completed : undefined,
        user,
      )
      if (!res.ok) return fail(res.status, res.error, res.code ? { code: res.code } : undefined)
      return {
        ticketId: res.ticketId,
        todo: res.todo,
        todos: res.todos,
        openCount: res.openCount,
        totalCount: res.totalCount,
      }
    },
  },
  'tickets/todos/delete': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      const todoId = requireNonEmpty(b?.todoId) ?? requireNonEmpty(b?.id)
      if (!todoId) return fail(400, 'todoId is required')
      if (!d.deleteTicketTodo) return fail(501, 'ticket todos are not enabled on this hub')
      const res = d.deleteTicketTodo(ticketId, todoId, user)
      if (!res.ok) return fail(res.status, res.error, res.code ? { code: res.code } : undefined)
      return {
        ticketId: res.ticketId,
        deleted: res.deleted,
        todos: res.todos,
        openCount: res.openCount,
        totalCount: res.totalCount,
      }
    },
  },
  deliverables: {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId)
      const project = requireNonEmpty(b?.project)
      const role = requireNonEmpty(b?.role)
      const query = requireNonEmpty(b?.query) ?? requireNonEmpty(b?.q)
      const globalRead = canGlobalDebug(user)
      const hasExtra =
        !globalRead ||
        project !== undefined ||
        role !== undefined ||
        query !== undefined ||
        b?.kind !== undefined ||
        b?.planId !== undefined ||
        b?.curated !== undefined ||
        b?.limit !== undefined ||
        b?.includeBody !== undefined ||
        b?.reportId !== undefined
      if (!hasExtra) {
        return { deliverables: d.inspect.deliverables(ticketId) }
      }
      const filter: DeliverableFilter = {
        ...(ticketId ? { ticketId } : {}),
        ...(project ? { project } : {}),
        ...(role ? { role } : {}),
        ...(query ? { query } : {}),
        ...(globalRead ? {} : { initiator: user.login }),
      }
      if (b?.kind !== undefined) {
        const rawKinds = Array.isArray(b.kind) ? b.kind : [b.kind]
        const kinds: DeliverableViewKind[] = []
        for (const item of rawKinds) {
          const k = typeof item === 'string' ? item.trim() : ''
          if (!VALID_DELIVERABLE_KINDS.has(k as DeliverableViewKind)) {
            return fail(400, `unknown deliverable kind "${String(item)}"`)
          }
          kinds.push(k as DeliverableViewKind)
        }
        if (kinds.length === 1) filter.kind = kinds[0]
        else if (kinds.length > 1) filter.kind = kinds
      }
      if (b?.planId !== undefined && b.planId !== null && b.planId !== '') {
        const n = Number(b.planId)
        if (!Number.isInteger(n) || n <= 0) return fail(400, 'planId must be a positive integer')
        filter.planId = n
      }
      if (b?.curated !== undefined && b.curated !== null && b.curated !== '') {
        if (typeof b.curated === 'boolean') {
          filter.curated = b.curated
        } else if (b.curated === 'true' || b.curated === 'false') {
          filter.curated = b.curated === 'true'
        } else {
          return fail(400, 'curated must be a boolean')
        }
      }
      if (b?.limit !== undefined && b.limit !== null && b.limit !== '') {
        const n = Number(b.limit)
        if (!Number.isInteger(n) || n <= 0) return fail(400, 'limit must be a positive integer')
        filter.limit = n
      }
      if (b?.includeBody !== undefined && b.includeBody !== null && b.includeBody !== '') {
        if (typeof b.includeBody === 'boolean') {
          filter.includeBody = b.includeBody
        } else if (b.includeBody === 'true' || b.includeBody === 'false') {
          filter.includeBody = b.includeBody === 'true'
        } else {
          return fail(400, 'includeBody must be a boolean')
        }
      }
      if (b?.reportId !== undefined && b.reportId !== null && b.reportId !== '') {
        const raw = b.reportId
        const validType = typeof raw === 'number' || (typeof raw === 'string' && raw.trim() !== '')
        const n = validType ? Number(raw) : Number.NaN
        if (!Number.isSafeInteger(n) || n === 0) {
          return fail(400, 'reportId must be a non-zero integer')
        }
        filter.reportId = n
      }
      return { deliverables: d.inspect.deliverables(filter) }
    },
  },
  snooze: {
    run: async (d, user, b) => {
      const hasMutateParams = hasSnoozeMutationParams(b)
      if (!hasMutateParams) {
        if (!d.listSnoozes) return fail(501, 'snooze is not enabled on this hub')
        const rawKind = requireNonEmpty(b?.targetKind)
        let targetKind: SnoozeTargetKind | undefined
        if (rawKind) {
          if (!isSnoozeTargetKind(rawKind)) {
            return fail(400, `unknown snooze targetKind "${rawKind}"`)
          }
          targetKind = rawKind
        }
        return {
          items: d.listSnoozes({
            ...(targetKind ? { targetKind } : {}),
            ...(user.admin ? {} : { initiator: user.login }),
          }),
        }
      }
      if (user.scope === 'readonly_debug') {
        return fail(403, 'readonly_debug token is restricted to read-only diagnostic endpoints')
      }
      if (!d.setSnooze || !d.clearSnooze) return fail(501, 'snooze is not enabled on this hub')
      if (!isSnoozeTargetKind(b?.targetKind)) {
        return fail(400, 'targetKind must be ticket, plan, or question')
      }
      const targetId =
        typeof b?.targetId === 'number' && Number.isInteger(b.targetId)
          ? String(b.targetId)
          : requireNonEmpty(b?.targetId)
      if (!targetId) return fail(400, 'targetId is required')
      if (b?.snoozedUntil === null || b?.snoozedUntil === 0 || b?.clear === true) {
        const res = d.clearSnooze({ targetKind: b.targetKind, targetId, by: user })
        return res.ok ? { ok: true, cleared: res.cleared } : fail(res.status, res.error)
      }
      if (b?.snoozedUntil === undefined) {
        return fail(400, 'snoozedUntil is required (or pass null / clear: true to unsnooze)')
      }
      const until = typeof b.snoozedUntil === 'number' ? b.snoozedUntil : Number(b.snoozedUntil)
      if (!Number.isFinite(until)) {
        return fail(400, 'snoozedUntil must be a valid timestamp')
      }
      const res = d.setSnooze({
        targetKind: b.targetKind,
        targetId,
        snoozedUntil: until,
        by: user,
      })
      return res.ok ? { ok: true, entry: res.entry } : fail(res.status, res.error)
    },
  },
}
