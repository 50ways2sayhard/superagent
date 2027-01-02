// Conversation, proposals, questions, and ticket message/update routes.
import { isSecretDataClass } from '../../protocol/assignment.ts'
import { parseSlashCommand } from '../../hub/shared/mentions.ts'
import {
  DEFAULT_MAX_TRANSCRIPT_BYTES,
  MAX_TRANSCRIPT_ITEMS,
  renderConversationTranscript,
} from '../../hub/inspect/transcript.ts'
import type { ConversationItem } from '../../hub/store/conversation.ts'
import { toProposalCard, type ControlProposalStatus } from '../../hub/control/proposals.ts'
import type {
  QuestionAnswerItem,
  QuestionRememberInput,
  QuestionStatus,
} from '../../hub/orchestration/questions.ts'
import {
  ACTIVITY_TAIL,
  MAX_WAIT_MS,
  canReadTicket,
  canReadWhyRef,
  fail,
  guiReplyMeta,
  parseOptionalReplyToId,
  parseSessionOverrideArgs,
  parseTaskScheduleArgs,
  planChannelImages,
  requireNonEmpty,
  resolveRequestId,
  submitClientAsk,
  submitClientReply,
  waitForChange,
  type ClientApiDeps,
  type RouteDef,
} from './types.ts'

async function readConversationWithLongPoll(
  d: ClientApiDeps,
  opts: {
    after: number
    before?: number
    limit?: number
    to?: string
    ownerLogin?: string
    waitMs: number
  },
) {
  if (opts.before !== undefined) {
    const page = d.queries.readConversationPage({
      before: opts.before,
      limit: opts.limit,
      to: opts.to,
      ownerLogin: opts.ownerLogin,
      projects: d.projects,
    })
    return {
      items: page.items,
      cursor: page.items.at(-1)?.id ?? 0,
      hasMore: page.hasMore,
      remainingOlder: page.remainingOlder,
    }
  }
  const deadline = Date.now() + opts.waitMs
  for (;;) {
    const page = d.queries.readConversationPage({
      after: opts.after,
      limit: opts.limit,
      to: opts.to,
      ownerLogin: opts.ownerLogin,
      projects: d.projects,
    })
    const remaining = deadline - Date.now()
    if (page.items.length > 0 || remaining <= 0) {
      return {
        items: page.items,
        cursor: page.items.at(-1)?.id ?? opts.after,
        hasMore: page.hasMore,
        remainingOlder: page.remainingOlder,
      }
    }
    await waitForChange(d, remaining)
  }
}

function maxInputCursor(inputs: readonly { id: string }[], fallback: number): number {
  let max = fallback
  for (const item of inputs) {
    if (!item.id.startsWith('input:')) continue
    const id = Number(item.id.slice('input:'.length))
    if (Number.isInteger(id) && id > max) max = id
  }
  return max
}

function parseTicketInputId(raw: unknown): number | null {
  if (typeof raw === 'number') {
    return Number.isSafeInteger(raw) && raw > 0 ? raw : null
  }
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  if (!trimmed) return null
  const stripped = trimmed.startsWith('input:') ? trimmed.slice('input:'.length) : trimmed
  if (!/^\d+$/.test(stripped)) return null
  const num = Number(stripped)
  return Number.isSafeInteger(num) && num > 0 ? num : null
}

function snapshot(
  d: ClientApiDeps,
  ref: string,
  after: number,
  activityAfter?: number,
  includeInputs = false,
  includeMessages = true,
  inputsAfter?: number,
) {
  const ticket = d.inspect.ticketPollState(ref)
  const why = ticket ? null : d.inspect.why(ref)
  const ticketId = ticket?.id ?? why?.ticketId
  const t = ticket ?? (ticketId ? d.inspect.ticketPollState(ticketId) : undefined)
  const messages = !includeMessages
    ? []
    : ticketId
      ? d.queries.listTicketMessages(ticketId, after)
      : why?.outcome === 'handled_direct'
        ? d.queries.listDirectReplyMessages(why.triggerId ?? ref, after)
        : []
  const activity =
    ticketId && activityAfter !== undefined
      ? d.queries.listTicketActivity(ticketId, activityAfter)
      : []
  const inputs =
    inputsAfter !== undefined
      ? ticketId
        ? d.queries.listTicketInputs(ticketId, inputsAfter)
        : []
      : includeInputs
        ? ticketId
          ? d.queries.listTicketInputs(ticketId)
          : []
        : undefined
  const inputsCursor = inputs !== undefined ? maxInputCursor(inputs, inputsAfter ?? 0) : undefined
  let settled: boolean
  if (!t) settled = !!why && !['queued', 'accepted', 'unknown'].includes(why.outcome)
  else {
    settled =
      (t.phase.startsWith('person/') ||
        t.phase === 'ended' ||
        t.phase === 'archived' ||
        (t.phase === 'idle' && t.retryAt === undefined)) &&
      !d.queries.hasUnsentOutput(t.id)
  }
  const assignee = ticketId ? d.queries.latestAssignee(ticketId) : undefined
  return {
    ...(ticketId ? { ticketId } : {}),
    ...(t
      ? {
          phase: t.phase,
          ...(t.statusReason ? { statusReason: t.statusReason } : {}),
          ...(t.retryAt ? { retryAt: t.retryAt } : {}),
          ...(t.ended ? { ended: t.ended } : {}),
          ...(t.archived ? { archived: t.archived } : {}),
        }
      : {}),
    ...(assignee ? { assignee } : {}),
    ...(why && !t
      ? {
          outcome: why.outcome,
          ...(why.reason ? { reason: why.reason } : {}),
          ...(why.detail ? { detail: why.detail } : {}),
        }
      : {}),
    messages,
    cursor: messages.at(-1)?.id ?? after,
    activity,
    ...(activityAfter !== undefined
      ? { activityCursor: activity.at(-1)?.id ?? activityAfter }
      : {}),
    ...(inputs !== undefined ? { inputs, inputsCursor } : {}),
    settled,
  }
}

async function pollUpdates(
  d: ClientApiDeps,
  ref: string,
  after: number,
  waitMs: number,
  activityAfter?: number,
  includeInputs = false,
  includeMessages = true,
  inputsAfter?: number,
) {
  const deadline = Date.now() + waitMs
  for (;;) {
    const state = snapshot(
      d,
      ref,
      after,
      activityAfter,
      includeInputs,
      includeMessages,
      inputsAfter,
    )
    const remaining = deadline - Date.now()
    const hasIncrementalInputs = inputsAfter !== undefined && (state.inputs?.length ?? 0) > 0
    if (
      state.messages.length > 0 ||
      state.activity.length > 0 ||
      hasIncrementalInputs ||
      state.settled ||
      remaining <= 0
    )
      return state
    await waitForChange(d, remaining, state.ticketId)
  }
}

export const conversationRoutes: Record<string, RouteDef> = {
  ask: {
    run: async (d, user, b) => {
      const sched = parseTaskScheduleArgs(d, user, b)
      if (!sched.ok) return fail(400, sched.error)
      const overrides = parseSessionOverrideArgs(d, user, b, {
        role: sched.role,
      })
      if (!overrides.ok) return fail(overrides.status, overrides.error)
      return submitClientAsk(
        d,
        user,
        {
          source: 'cli',
          kind: 'ask',
          requestId: b.requestId,
          login: user.login,
          text: b.text,
          ...(typeof b.scope === 'string' && b.scope.trim() ? { scope: b.scope.trim() } : {}),
          ...(sched.role ? { role: sched.role } : {}),
          ...(sched.dependsOn?.length ? { dependsOn: sched.dependsOn } : {}),
          ...(sched.startMode ? { startMode: sched.startMode } : {}),
          ...(sched.externalIssue ? { externalIssue: sched.externalIssue } : {}),
          ...(overrides.permissionMode ? { permissionMode: overrides.permissionMode } : {}),
          ...(overrides.sandboxPolicy ? { sandboxPolicy: overrides.sandboxPolicy } : {}),
          ...(overrides.effort ? { effort: overrides.effort } : {}),
        },
        b.files,
        undefined,
        b.images,
      )
    },
  },
  instruct: {
    run: async (d, user, b) => {
      const targetTo =
        typeof b.to === 'string' && b.to.trim() ? b.to.trim().slice(0, 128) : undefined
      const planChannelMatch = targetTo?.match(/^plan:(\d+)$/)
      if (planChannelMatch && d.hasPlanSessions && d.sendPlanMessage) {
        const planId = Number(planChannelMatch[1])
        if (d.getPlanOwner || d.getPlan) {
          const plan = d.getPlanOwner ? d.getPlanOwner(planId) : d.getPlan?.(planId)
          if (!plan) return fail(404, `no such plan ${planId}`)
          if (!user.admin && plan.initiator !== user.login) {
            return fail(403, 'only the plan initiator or an admin can message this plan')
          }
        }
        const req = resolveRequestId(b.requestId)
        if (!req.ok) return fail(400, req.error)
        const stored = await planChannelImages(d, b.images, req.value)
        if (!stored.ok) return fail(400, stored.error)
        const reply = parseOptionalReplyToId(b.replyToId)
        if (!reply.ok) return fail(400, reply.error)
        const res = d.sendPlanMessage(planId, {
          text: String(b.text ?? ''),
          by: user,
          ...(typeof b.requestId === 'string' && b.requestId.trim()
            ? { triggerId: `gui:instruct:${req.value}` }
            : {}),
          ...(stored.images.length ? { images: stored.images } : {}),
          ...(reply.replyToId !== undefined ? { replyToId: reply.replyToId } : {}),
        })
        if (!res.ok) return fail(res.status, res.error)
        return {
          ok: true,
          planId: res.planId,
          sessionId: res.sessionId,
          messageId: res.messageId,
          routedTo: 'plan_session',
        }
      }
      const sched = parseTaskScheduleArgs(d, user, b)
      if (!sched.ok) return fail(400, sched.error)
      const replyMeta = guiReplyMeta(d, user, b.replyToId)
      const explicitMode =
        b.mode === 'plan' || parseSlashCommand(String(b.text ?? ''))?.command === 'plan'
          ? 'plan'
          : undefined
      const overrides = parseSessionOverrideArgs(d, user, b, {
        mode: explicitMode,
        role: sched.role,
      })
      if (!overrides.ok) return fail(overrides.status, overrides.error)
      return submitClientAsk(
        d,
        user,
        {
          source: 'gui',
          kind: 'instruct',
          requestId: b.requestId,
          login: user.login,
          text: b.text,
          ...(explicitMode ? { mode: explicitMode } : {}),
          ...(typeof b.scope === 'string' && b.scope.trim() ? { scope: b.scope.trim() } : {}),
          ...(sched.role ? { role: sched.role } : {}),
          ...(sched.dependsOn?.length ? { dependsOn: sched.dependsOn } : {}),
          ...(sched.startMode ? { startMode: sched.startMode } : {}),
          ...(sched.externalIssue ? { externalIssue: sched.externalIssue } : {}),
          ...(overrides.permissionMode ? { permissionMode: overrides.permissionMode } : {}),
          ...(overrides.sandboxPolicy ? { sandboxPolicy: overrides.sandboxPolicy } : {}),
          ...(overrides.effort ? { effort: overrides.effort } : {}),
          ...replyMeta,
          ...(b.fork === true ? { fork: true } : {}),
          ...(targetTo ? { to: targetTo } : {}),
          ...(typeof b.clientSessionId === 'string' && b.clientSessionId.trim()
            ? { clientSessionId: b.clientSessionId.trim() }
            : {}),
        },
        b.files,
        undefined,
        b.images,
      )
    },
  },
  conversation: {
    run: async (d, user, b) => {
      let before: number | undefined
      if (b.before !== undefined && b.before !== null && b.before !== '') {
        const parsed = Number(b.before)
        if (!Number.isInteger(parsed) || parsed < 0) return fail(400, 'invalid before')
        before = parsed
      }
      let limit: number | undefined
      if (b.limit !== undefined && b.limit !== null && b.limit !== '') {
        const parsed = Number(b.limit)
        if (!Number.isInteger(parsed) || parsed < 1) return fail(400, 'invalid limit')
        limit = parsed
      }
      let after = 0
      const rawAfter = b.after ?? b.cursor
      if (rawAfter !== undefined && rawAfter !== null && rawAfter !== '') {
        const parsed = Number(rawAfter)
        if (!Number.isInteger(parsed) || parsed < 0) return fail(400, 'invalid after')
        after = parsed
      }
      const to = typeof b.to === 'string' && b.to.trim() ? b.to.trim() : undefined
      return readConversationWithLongPoll(d, {
        after,
        before,
        limit,
        to,
        ownerLogin: user.admin ? undefined : user.login,
        waitMs: Math.min(Number(b.waitMs) || 0, MAX_WAIT_MS),
      })
    },
  },
  'conversation/export': {
    run: async (d, user, b) => {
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
      const to = typeof b?.to === 'string' && b.to.trim() ? b.to.trim() : undefined
      const restrictSecret = !user.admin || user.scope === 'readonly_debug'
      if (restrictSecret && to && to !== 'main' && !/^plan:\d+$/.test(to)) {
        // Only reveal secret-ticket 403 when the caller can read the ticket (or is readonly_debug admin);
        // for non-admins targeting another user's ticket, fall through to ownerLogin-scoped empty response
        // so to=<alice-secret-ticketId> and to=<alice-non-secret-ticketId> are indistinguishable.
        if (user.admin || canReadTicket(d, user, to)) {
          const placement = d.queries.getTicketPlacement(to)
          if (isSecretDataClass(placement?.dataClass)) {
            return fail(
              403,
              'transcript export is restricted to admins on secret data-class tickets',
            )
          }
        }
      }
      const PAGE_SIZE = 500
      const APPROX_BYTE_CAP = DEFAULT_MAX_TRANSCRIPT_BYTES * 2
      const ownerLogin = user.admin ? undefined : user.login
      const chunks: ConversationItem[][] = []
      let totalItems = 0
      let approxBytes = 0
      let before: number | undefined
      let truncated = false
      while (totalItems < MAX_TRANSCRIPT_ITEMS && approxBytes < APPROX_BYTE_CAP) {
        const remaining = MAX_TRANSCRIPT_ITEMS - totalItems
        const page = d.queries.readConversationPage({
          ...(before !== undefined ? { before } : { after: 0 }),
          limit: Math.min(PAGE_SIZE, remaining),
          to,
          ownerLogin,
          excludeImages: true,
        })
        if (page.items.length === 0) break
        chunks.push(page.items)
        totalItems += page.items.length
        for (const item of page.items) {
          approxBytes += Buffer.byteLength(item.text ?? '', 'utf8') + 128
        }
        if (!page.hasMore) break
        const oldestId = page.items[0]?.id
        if (typeof oldestId !== 'number' || (before !== undefined && oldestId >= before)) {
          truncated = true
          break
        }
        if (totalItems >= MAX_TRANSCRIPT_ITEMS || approxBytes >= APPROX_BYTE_CAP) {
          truncated = true
          break
        }
        before = oldestId
      }
      const orderedItems: ConversationItem[] = []
      for (let i = chunks.length - 1; i >= 0; i--) {
        orderedItems.push(...chunks[i])
      }
      let exportItems = orderedItems
      if (restrictSecret && orderedItems.length > 0) {
        const secretTicketCache = new Map<string, boolean>()
        const isSecretTicket = (ticketId: string | undefined): boolean => {
          const id = ticketId?.trim()
          if (!id || id === 'main' || /^plan:\d+$/.test(id)) return false
          const cached = secretTicketCache.get(id)
          if (cached !== undefined) return cached
          const secret = isSecretDataClass(d.queries.getTicketPlacement(id)?.dataClass)
          secretTicketCache.set(id, secret)
          return secret
        }
        exportItems = orderedItems.filter((item) => {
          if (isSecretTicket(item.ticketId)) return false
          if (isSecretTicket(item.to)) return false
          if (isSecretTicket(item.originMeta?.ticketId)) return false
          if (isSecretTicket(item.taskCard?.ticketId)) return false
          if (item.taskCards?.some((c) => isSecretTicket(c.ticketId))) return false
          if (isSecretTicket(item.planNotice?.ticketId)) return false
          if (isSecretTicket(item.questionCard?.ticketId)) return false
          if (item.questionCard?.relatedTicketIds?.some((id) => isSecretTicket(id))) return false
          return true
        })
      }
      return renderConversationTranscript(exportItems, {
        includeTimestamps: tsOpt.value,
        includeToolSummaries: toolOpt.value,
        scopeLabel: to,
        maxBytes: DEFAULT_MAX_TRANSCRIPT_BYTES,
        truncated,
        now: d.now?.(),
      })
    },
  },
  reply: { run: async (d, user, b) => submitClientReply(d, user, b) },
  updates: {
    run: (d, user, b) => {
      const ref = requireNonEmpty(b.ref)
      if (!ref) return Promise.resolve(fail(400, 'ref is required'))
      let inputsAfter: number | undefined
      if (b.inputsAfter !== undefined && b.inputsAfter !== null && b.inputsAfter !== '') {
        if (
          (typeof b.inputsAfter !== 'number' && typeof b.inputsAfter !== 'string') ||
          (typeof b.inputsAfter === 'string' && b.inputsAfter.trim() === '')
        ) {
          return Promise.resolve(fail(400, 'invalid inputsAfter'))
        }
        const parsed = Number(b.inputsAfter)
        if (!Number.isInteger(parsed) || parsed < 0) {
          return Promise.resolve(fail(400, 'invalid inputsAfter'))
        }
        inputsAfter = parsed
      }
      if (!user.admin) {
        const allowed = d.queries.ticketExists(ref)
          ? canReadTicket(d, user, ref)
          : canReadWhyRef(d, user, ref, d.inspect.why(ref))
        if (!allowed) return Promise.resolve(fail(403, 'forbidden'))
      }
      return pollUpdates(
        d,
        ref,
        Number(b.after) || 0,
        Math.min(Number(b.waitMs) || 0, MAX_WAIT_MS),
        b.activityAfter == null ? undefined : Number(b.activityAfter) || 0,
        b.includeInputs === true,
        b.includeMessages !== false,
        inputsAfter,
      )
    },
  },
  messages: {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b.ticketId)
      if (!ticketId) return fail(400, 'ticketId is required')
      if (!user.admin && !canReadTicket(d, user, ticketId)) {
        return fail(403, 'forbidden')
      }
      const assignee = d.queries.latestAssignee(ticketId)
      return {
        messages: d.queries.listTicketMessages(ticketId, 0),
        inputs: d.queries.listTicketInputs(ticketId),
        activity: d.queries.listTicketActivity(ticketId, 0, ACTIVITY_TAIL),
        ...(assignee ? { assignee } : {}),
      }
    },
  },
  proposals: {
    run: async (d, user, b) => {
      if (!d.listProposals) return { proposals: [] }
      const rawStatus = requireNonEmpty(b?.status)
      const validStatuses = new Set(['pending', 'applied', 'rejected', 'expired', 'stale'])
      if (rawStatus && !validStatuses.has(rawStatus)) {
        return fail(400, `unknown proposal status "${rawStatus}"`)
      }
      const limit = b?.limit !== undefined ? Number(b.limit) : undefined
      const rows = d.listProposals({
        ...(rawStatus ? { status: rawStatus as ControlProposalStatus } : {}),
        ...(user.admin ? {} : { actor: user.login }),
        ...(limit !== undefined && Number.isFinite(limit) ? { limit } : {}),
      })
      return { proposals: rows.map(toProposalCard) }
    },
  },
  'proposals/confirm': {
    run: async (d, user, b) => {
      if (!d.confirmProposal) return fail(501, 'proposals are not enabled on this hub')
      const proposalId = requireNonEmpty(b?.proposalId)
      if (!proposalId) return fail(400, 'proposalId is required')
      const res = await d.confirmProposal(proposalId, user, 'gui')
      if (!res.ok) return fail(res.status, res.error)
      return {
        proposal: toProposalCard(res.proposal),
        ...(res.result ? { result: res.result } : {}),
        ...(res.receipt ? { receipt: res.receipt } : {}),
      }
    },
  },
  'proposals/cancel': {
    run: async (d, user, b) => {
      if (!d.cancelProposal) return fail(501, 'proposals are not enabled on this hub')
      const proposalId = requireNonEmpty(b?.proposalId)
      if (!proposalId) return fail(400, 'proposalId is required')
      const res = d.cancelProposal(proposalId, user, 'gui')
      if (!res.ok) return fail(res.status, res.error)
      return { proposal: toProposalCard(res.proposal) }
    },
  },
  questions: {
    run: async (d, user, b) => {
      if (!d.listQuestions) return fail(501, 'questions are not enabled on this hub')
      const rawStatus = requireNonEmpty(b?.status)
      if (rawStatus && !['pending', 'answered', 'dismissed', 'declined'].includes(rawStatus)) {
        return fail(400, 'invalid status')
      }
      const ticketId = requireNonEmpty(b?.ticketId)
      const rawPlanId = b?.planId !== undefined && b?.planId !== '' ? Number(b.planId) : undefined
      const limit = b?.limit !== undefined && b?.limit !== '' ? Number(b.limit) : undefined
      return {
        questions: d.listQuestions({
          ...(rawStatus ? { status: rawStatus as QuestionStatus } : {}),
          ...(ticketId ? { ticketId } : {}),
          ...(rawPlanId !== undefined && Number.isInteger(rawPlanId) && rawPlanId > 0
            ? { planId: rawPlanId }
            : {}),
          ...(user.admin ? {} : { initiator: user.login }),
          ...(limit !== undefined && Number.isFinite(limit) ? { limit } : {}),
        }),
      }
    },
  },
  'questions/answer': {
    run: async (d, user, b) => {
      if (!d.answerQuestion) return fail(501, 'questions are not enabled on this hub')
      const questionId = requireNonEmpty(b?.questionId)
      if (!questionId) return fail(400, 'questionId is required')
      if (!Array.isArray(b?.answers) || b.answers.length === 0) {
        return fail(400, 'answers must be a non-empty array')
      }
      const answers: QuestionAnswerItem[] = b.answers.map((a: any) => ({
        questionId: typeof a?.questionId === 'string' ? a.questionId : '',
        ...(Array.isArray(a?.selectedKeys)
          ? { selectedKeys: a.selectedKeys.map((k: unknown) => String(k ?? '')) }
          : {}),
        ...(typeof a?.text === 'string' ? { text: a.text } : {}),
      }))
      let remember: QuestionRememberInput | undefined
      if (b?.remember && typeof b.remember === 'object') {
        remember = {
          scopeKind: String(b.remember.scopeKind ?? '') as QuestionRememberInput['scopeKind'],
          ...(typeof b.remember.scopeId === 'string' ? { scopeId: b.remember.scopeId } : {}),
          ...(typeof b.remember.key === 'string' ? { key: b.remember.key } : {}),
          ...(typeof b.remember.abstract === 'string' ? { abstract: b.remember.abstract } : {}),
        }
      }
      const res = d.answerQuestion({
        questionId,
        answers,
        by: user,
        ...(remember ? { remember } : {}),
      })
      if (!res.ok) return fail(res.status, res.error)
      return {
        question: res.question,
        ...(res.rememberedMemory ? { rememberedMemory: res.rememberedMemory } : {}),
      }
    },
  },
  'questions/dismiss': {
    run: async (d, user, b) => {
      if (!d.dismissQuestion) return fail(501, 'questions are not enabled on this hub')
      const questionId = requireNonEmpty(b?.questionId)
      if (!questionId) return fail(400, 'questionId is required')
      const res = d.dismissQuestion({ questionId, by: user })
      if (!res.ok) return fail(res.status, res.error)
      return { question: res.question }
    },
  },
  'inputs/update': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      const inputId = parseTicketInputId(b?.inputId)
      if (inputId === null) return fail(400, 'invalid inputId')
      if (typeof b?.text !== 'string' || !b.text.trim()) {
        return fail(400, 'text is required')
      }
      if (!d.updatePendingInput) return fail(501, 'queued input editing is not supported')
      const r = d.updatePendingInput(ticketId, inputId, b.text.trim(), user)
      if (r === 'not_found') return fail(404, 'no such ticket')
      if (r === 'forbidden') {
        return fail(403, 'only the person who asked or an admin can edit queued messages')
      }
      if (r === 'ended') {
        return fail(409, 'that ticket has already ended', { code: 'TICKET_ALREADY_ENDED' })
      }
      if (r === 'input_not_found') {
        return fail(404, 'no such queued message', { code: 'INPUT_NOT_FOUND' })
      }
      if (r === 'already_bound') {
        return fail(409, 'that queued message has already been picked up by the active turn', {
          code: 'INPUT_ALREADY_BOUND',
        })
      }
      return {
        ok: true,
        ticketId,
        inputId: `input:${inputId}`,
        inputs: d.queries.listTicketInputs(ticketId),
      }
    },
  },
  'inputs/cancel': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      const inputId = parseTicketInputId(b?.inputId)
      if (inputId === null) return fail(400, 'invalid inputId')
      if (!d.cancelPendingInput) return fail(501, 'queued input cancellation is not supported')
      const r = d.cancelPendingInput(ticketId, inputId, user)
      if (r === 'not_found') return fail(404, 'no such ticket')
      if (r === 'forbidden') {
        return fail(403, 'only the person who asked or an admin can remove queued messages')
      }
      if (r === 'ended') {
        return fail(409, 'that ticket has already ended', { code: 'TICKET_ALREADY_ENDED' })
      }
      if (r === 'input_not_found') {
        return fail(404, 'no such queued message', { code: 'INPUT_NOT_FOUND' })
      }
      if (r === 'already_bound') {
        return fail(409, 'that queued message has already been picked up by the active turn', {
          code: 'INPUT_ALREADY_BOUND',
        })
      }
      return {
        ok: true,
        ticketId,
        inputId: `input:${inputId}`,
        inputs: d.queries.listTicketInputs(ticketId),
      }
    },
  },
  'inputs/redirect': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId) ?? requireNonEmpty(b?.ref)
      if (!ticketId) return fail(400, 'ticketId is required')
      if (b?.reason !== undefined && b.reason !== null && typeof b.reason !== 'string') {
        return fail(400, 'reason must be a string')
      }
      if (!d.interruptAndRedirect) return fail(501, 'interrupt and redirect is not supported')
      const reason = typeof b?.reason === 'string' && b.reason.trim() ? b.reason.trim() : undefined
      const r = d.interruptAndRedirect(ticketId, user, reason)
      if (r === 'not_found') return fail(404, 'no such ticket')
      if (r === 'forbidden') {
        return fail(403, 'only the person who asked or an admin can redirect this ticket')
      }
      if (r === 'ended') {
        return fail(409, 'that ticket has already ended', { code: 'TICKET_ALREADY_ENDED' })
      }
      if (r === 'no_pending_inputs') {
        return fail(409, 'no queued messages to redirect to', { code: 'NO_PENDING_INPUTS' })
      }
      return {
        ok: true,
        ticketId,
        status: 'redirected',
        phase: d.inspect.ticket(ticketId)?.phase ?? 'working',
        inputs: d.queries.listTicketInputs(ticketId),
      }
    },
  },
}
