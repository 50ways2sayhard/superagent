// Diagnostics, observability, replay, feedback, decision-log, run archive, and context routes.
import { readdir } from 'node:fs/promises'
import { DECISION_LOG_KINDS, type DecisionLogKind } from '../../hub/services/decision-log.ts'
import { appendDoctorRuntimeChecks } from '../../hub/inspect/doctor.ts'
import { FEEDBACK_LABELS, type FeedbackLabel } from '../../hub/inspect/replay.ts'
import { analyzeRunArchive } from '../../hub/inspect/run-analysis.ts'
import { readRunStream } from '../../hub/inspect/run-stream.ts'
import { isSecretDataClass, sanitizeSecretEndedReason } from '../../protocol/assignment.ts'
import {
  MEMORY_HORIZONS,
  MEMORY_LONG_TARGET_SCOPES,
  MEMORY_SCOPE_KINDS,
  MEMORY_STANDARD_KEYS,
  MEMORY_STATUSES,
  MEMORY_TRUST_LEVELS,
  type MemoryHorizon,
  type MemoryRecord,
  type MemoryScopeKind,
  type MemoryStatus,
  type MemoryTrust,
} from '../../hub/services/memory.ts'
import type { StatusItem } from '../../hub/inspect/status.ts'
import type { Rule } from '../../hub/shared/policy.ts'
import {
  DEBUG_ARCHIVE_FILES,
  DEBUG_STATE_SECTIONS,
  type DebugArchiveFileName,
  type DebugStateSection,
} from '../../hub/inspect/debug.ts'
import {
  canGlobalDebug,
  canReadInitiator,
  canReadPlan,
  canReadTicket,
  canReadWhyRef,
  fail,
  requireNonEmpty,
  type ClientApiDeps,
  type ReadAuthzCaller,
  type RouteDef,
} from './types.ts'

const STATUS_COMPONENT_ERRORS = new Set<StatusItem['kind']>([
  'effect_gave_up',
  'outbox_gave_up',
  'assignment_silent',
])

function canReadMemory(
  d: Pick<ClientApiDeps, 'planInitiator'>,
  user: ReadAuthzCaller,
  memory: MemoryRecord,
): boolean {
  if (canGlobalDebug(user)) return true
  if (memory.scopeKind === 'plan') {
    const m = /^(?:plan:)?(\d+)$/.exec(memory.scopeId.trim())
    if (!m) return false
    return canReadPlan(d, user, Number(m[1]), { allowGlobalDebug: true })
  }
  return canReadInitiator(user, memory.createdBy, { allowGlobalDebug: true })
}

function parseOptionalInt(raw: unknown): number | undefined {
  if (raw === undefined || raw === null || raw === '') return undefined
  const n = Number(raw)
  return Number.isFinite(n) ? Math.floor(n) : undefined
}

export const diagnosticsRoutes: Record<string, RouteDef> = {
  why: {
    run: async (d, user, b) => {
      const ref = requireNonEmpty(b.ref)
      if (!ref) return fail(400, 'ref is required')
      const res = d.inspect.why(ref)
      if (!canReadWhyRef(d, user, ref, res, { allowGlobalDebug: true })) {
        return fail(403, 'forbidden')
      }
      return res
    },
  },
  trace: {
    run: async (d, user, b) => {
      const ref = requireNonEmpty(b.ref)
      if (!ref) return fail(400, 'ref is required')
      if (!canGlobalDebug(user)) {
        const allowed = d.queries.ticketExists(ref)
          ? canReadTicket(d, user, ref, { allowGlobalDebug: true })
          : canReadWhyRef(d, user, ref, d.inspect.why(ref), { allowGlobalDebug: true })
        if (!allowed) return fail(403, 'forbidden')
      }
      const sinceSeq = parseOptionalInt(b.sinceSeq)
      return d.inspect.trace(ref, sinceSeq !== undefined ? { sinceSeq } : undefined)
    },
  },
  status: {
    run: async (d, user) => {
      const view = d.inspect.status()
      if (canGlobalDebug(user)) return view
      const ticketIds = view.items
        .filter((item) => item.kind !== 'hub_paused' && Boolean(item.ticketId))
        .map((item) => item.ticketId!)
      const initiators = d.queries.listTicketInitiatorsByIds(ticketIds)
      const items = view.items.filter((item) => {
        if (item.kind === 'hub_paused') return true
        if (item.ticketId) return canReadInitiator(user, initiators.get(item.ticketId))
        return false
      })
      return {
        code: items.some((i) => STATUS_COMPONENT_ERRORS.has(i.kind)) ? 2 : 0,
        items,
      }
    },
  },
  'health/retry': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.retryHealthItem) return fail(501, 'health actions are not enabled on this hub')
      const kind = b?.kind
      const id = Number(b?.id)
      if ((kind !== 'effect' && kind !== 'outbox') || !Number.isInteger(id) || id <= 0) {
        return fail(400, 'kind (effect|outbox) and positive integer id are required')
      }
      return d.retryHealthItem(kind, id, user.login)
        ? { ok: true, kind, id }
        : fail(404, 'no failed health item found')
    },
  },
  'health/dismiss': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.dismissHealthItem) return fail(501, 'health actions are not enabled on this hub')
      const kind = b?.kind
      const id = Number(b?.id)
      if ((kind !== 'effect' && kind !== 'outbox') || !Number.isInteger(id) || id <= 0) {
        return fail(400, 'kind (effect|outbox) and positive integer id are required')
      }
      return d.dismissHealthItem(kind, id, user.login)
        ? { ok: true, kind, id }
        : fail(404, 'no failed health item found')
    },
  },
  usage: {
    run: async (d, user, b) => {
      const ticketId = b.ticketId ? String(b.ticketId) : undefined
      if (ticketId) {
        if (!canReadTicket(d, user, ticketId, { allowGlobalDebug: true })) {
          return fail(403, 'forbidden')
        }
        return d.inspect.usage(ticketId)
      }
      const view = d.inspect.usage()
      if (canGlobalDebug(user)) return view
      const initiators = d.queries.listTicketInitiatorsByIds(view.tickets.map((t) => t.ticketId))
      const ownedTickets = view.tickets.filter((t) =>
        canReadInitiator(user, initiators.get(t.ticketId), { allowGlobalDebug: true }),
      )
      let runs = 0
      let durationMs = 0
      let inputTokens = 0
      let outputTokens = 0
      let costUsd = 0
      for (const t of ownedTickets) {
        runs += t.runs
        durationMs += t.durationMs
        inputTokens += t.inputTokens
        outputTokens += t.outputTokens
        costUsd += t.costUsd
      }
      return {
        runs,
        durationMs,
        inputTokens,
        outputTokens,
        costUsd: Math.round(costUsd * 1e6) / 1e6,
        tickets: ownedTickets,
      }
    },
  },
  metrics: {
    run: async (d, user) => {
      if (!canGlobalDebug(user)) return fail(403, 'forbidden')
      return d.inspect.metrics()
    },
  },
  replay: {
    admin: true,
    run: async (d, _u, b) =>
      d.inspect.replay(Array.isArray(b.rules) ? (b.rules as Rule[]) : undefined),
  },
  feedback: {
    run: async (d, user, b) => {
      const label = String(b.label ?? '') as FeedbackLabel
      if (!FEEDBACK_LABELS.includes(label))
        return fail(400, `label must be one of: ${FEEDBACK_LABELS.join(', ')}`)
      const ref = String(b.ref ?? '')
      if (!user.admin && !canReadWhyRef(d, user, ref, d.inspect.why(ref))) {
        return fail(403, 'forbidden')
      }
      const r = d.addFeedback(ref, label, user.login, b.note ? String(b.note) : undefined)
      return r ?? fail(404, 'no decision found for that reference')
    },
  },
  'decision-log': {
    run: async (d, user, b) => {
      const entries = d.inspect.decisionLog({
        ...(b.scope ? { scope: String(b.scope) } : {}),
        ...(b.topic ? { topic: String(b.topic) } : {}),
      })
      if (canGlobalDebug(user)) return { entries }
      const ticketIds = entries
        .map((entry) => entry.ticketId)
        .filter((id): id is string => Boolean(id))
      const initiators = d.queries.listTicketInitiatorsByIds(ticketIds)
      return {
        entries: entries.filter((entry) =>
          entry.ticketId
            ? canReadInitiator(user, initiators.get(entry.ticketId))
            : canReadInitiator(user, entry.by),
        ),
      }
    },
  },
  'decision-log/add': {
    admin: true,
    run: async (d, user, b) => {
      const kind = String(b.kind ?? 'decided') as DecisionLogKind
      if (!DECISION_LOG_KINDS.includes(kind))
        return fail(400, `kind must be one of: ${DECISION_LOG_KINDS.join(', ')}`)
      const topic = String(b.topic ?? '').trim()
      const quote = String(b.quote ?? '').trim()
      if (!topic || !quote) return fail(400, 'topic and quote are required')
      return {
        entry: d.recordDecision({
          kind,
          topic,
          quote,
          by: user.login,
          ...(b.scope ? { scope: String(b.scope) } : {}),
          ...(b.ticketId ? { ticketId: String(b.ticketId) } : {}),
        }),
      }
    },
  },
  'decision-log/update': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.updateDecision) return fail(501, 'decision-log editing is not enabled on this hub')
      const id = Number(b?.id)
      if (!Number.isInteger(id) || id <= 0) return fail(400, 'positive integer id is required')
      let kind: DecisionLogKind | undefined
      if (b.kind !== undefined) {
        kind = String(b.kind) as DecisionLogKind
        if (!DECISION_LOG_KINDS.includes(kind))
          return fail(400, `kind must be one of: ${DECISION_LOG_KINDS.join(', ')}`)
      }
      const topic = b.topic !== undefined ? String(b.topic).trim() : undefined
      if (topic !== undefined && !topic) return fail(400, 'topic cannot be empty')
      const quote = b.quote !== undefined ? String(b.quote).trim() : undefined
      if (quote !== undefined && !quote) return fail(400, 'quote cannot be empty')
      const scope =
        b.scope === null ? null : typeof b.scope === 'string' ? b.scope.trim() || null : undefined
      const entry = d.updateDecision(id, { kind, topic, quote, scope, by: user.login })
      return entry ? { entry } : fail(404, 'no such decision_log entry')
    },
  },
  'decision-log/delete': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.deleteDecision) return fail(501, 'decision-log deletion is not enabled on this hub')
      const id = Number(b?.id)
      if (!Number.isInteger(id) || id <= 0) return fail(400, 'positive integer id is required')
      return d.deleteDecision(id, user.login)
        ? { deleted: true, id }
        : fail(404, 'no such decision_log entry')
    },
  },
  memories: {
    run: async (d, user, b) => {
      if (!d.listMemories) return fail(501, 'memories are not enabled on this hub')
      const scopeKind = requireNonEmpty(b?.scopeKind) as MemoryScopeKind | undefined
      if (scopeKind && !MEMORY_SCOPE_KINDS.includes(scopeKind)) {
        return fail(400, `scopeKind must be one of: ${MEMORY_SCOPE_KINDS.join(', ')}`)
      }
      const horizon = requireNonEmpty(b?.horizon) as MemoryHorizon | undefined
      if (horizon && !MEMORY_HORIZONS.includes(horizon)) {
        return fail(400, `horizon must be one of: ${MEMORY_HORIZONS.join(', ')}`)
      }
      const trust = requireNonEmpty(b?.trust) as MemoryTrust | undefined
      if (trust && !MEMORY_TRUST_LEVELS.includes(trust)) {
        return fail(400, `trust must be one of: ${MEMORY_TRUST_LEVELS.join(', ')}`)
      }
      const status = requireNonEmpty(b?.status) as MemoryStatus | undefined
      if (status && !MEMORY_STATUSES.includes(status)) {
        return fail(400, `status must be one of: ${MEMORY_STATUSES.join(', ')}`)
      }
      const scopeId = typeof b?.scopeId === 'string' ? b.scopeId.trim() : undefined
      const keyPrefix = requireNonEmpty(b?.keyPrefix)
      const query = requireNonEmpty(b?.query)
      const pendingPromotionOnly =
        b?.pendingPromotionOnly === true || b?.pendingPromotionOnly === 'true'
      const includeArchived = b?.includeArchived === true || b?.includeArchived === 'true'
      const includeContent =
        b?.includeContent === undefined
          ? true
          : !(b.includeContent === false || b.includeContent === 'false')
      const limit = b?.limit !== undefined && b?.limit !== '' ? Number(b.limit) : undefined
      const globalRead = canGlobalDebug(user)
      const memories = d.listMemories({
        ...(scopeKind ? { scopeKind } : {}),
        ...(scopeId !== undefined ? { scopeId } : {}),
        ...(horizon ? { horizon } : {}),
        ...(trust ? { trust } : {}),
        ...(status ? { status } : {}),
        ...(keyPrefix ? { keyPrefix } : {}),
        ...(query ? { query } : {}),
        ...(pendingPromotionOnly ? { pendingPromotionOnly } : {}),
        ...(includeArchived ? { includeArchived } : {}),
        ...(!includeContent ? { includeContent: false } : {}),
        ...(!globalRead ? { ownerLogin: user.login } : {}),
        ...(limit !== undefined && Number.isFinite(limit) ? { limit } : {}),
      })
      return {
        memories,
        standardKeys: MEMORY_STANDARD_KEYS,
      }
    },
  },
  'memories/detail': {
    run: async (d, user, b) => {
      if (!d.getMemory) return fail(501, 'memories are not enabled on this hub')
      const id = Number(b?.id)
      if (!Number.isInteger(id) || id <= 0) return fail(400, 'positive integer id is required')
      const memory = d.getMemory(id)
      if (!canGlobalDebug(user)) {
        if (!memory || !canReadMemory(d, user, memory)) {
          return fail(403, 'forbidden')
        }
      }
      return memory ? { memory } : fail(404, `no such memory ${id}`)
    },
  },
  'memories/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.saveMemory) return fail(501, 'memory editing is not enabled on this hub')
      const rawId = b?.id !== undefined && b?.id !== null && b?.id !== '' ? Number(b.id) : undefined
      if (rawId !== undefined && (!Number.isInteger(rawId) || rawId <= 0)) {
        return fail(400, 'id must be a positive integer')
      }
      const scopeKind = String(b?.scopeKind ?? 'global').trim() as MemoryScopeKind
      if (!MEMORY_SCOPE_KINDS.includes(scopeKind)) {
        return fail(400, `scopeKind must be one of: ${MEMORY_SCOPE_KINDS.join(', ')}`)
      }
      const res = d.saveMemory({
        ...(rawId !== undefined ? { id: rawId } : {}),
        ...(b?.horizon !== undefined ? { horizon: String(b.horizon) as MemoryHorizon } : {}),
        scopeKind,
        ...(typeof b?.scopeId === 'string' ? { scopeId: b.scopeId } : {}),
        ...(b?.trust !== undefined ? { trust: String(b.trust) as MemoryTrust } : {}),
        key: String(b?.key ?? ''),
        abstract: String(b?.abstract ?? ''),
        ...(b?.content === null
          ? { content: null }
          : typeof b?.content === 'string'
            ? { content: b.content }
            : {}),
        by: user.login,
      })
      if (!res.ok) return fail(res.status, res.error)
      return { memory: res.memory }
    },
  },
  'memories/delete': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.deleteMemory) return fail(501, 'memory deletion is not enabled on this hub')
      const id = Number(b?.id)
      if (!Number.isInteger(id) || id <= 0) return fail(400, 'positive integer id is required')
      const res = d.deleteMemory(id, user.login)
      if (!res.ok) return fail(res.status, res.error)
      return { deleted: true, id: res.id }
    },
  },
  'memories/promote': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.promoteMemory) return fail(501, 'memory promotion is not enabled on this hub')
      const id = Number(b?.id)
      if (!Number.isInteger(id) || id <= 0) return fail(400, 'positive integer id is required')
      const scopeKind = requireNonEmpty(b?.scopeKind) as
        | Exclude<MemoryScopeKind, 'plan'>
        | undefined
      if (scopeKind && !MEMORY_LONG_TARGET_SCOPES.includes(scopeKind)) {
        return fail(400, `scopeKind must be one of: ${MEMORY_LONG_TARGET_SCOPES.join(', ')}`)
      }
      const res = d.promoteMemory(
        id,
        {
          ...(scopeKind ? { scopeKind } : {}),
          ...(typeof b?.scopeId === 'string' ? { scopeId: b.scopeId } : {}),
          ...(typeof b?.key === 'string' && b.key.trim() ? { key: b.key } : {}),
          ...(typeof b?.abstract === 'string' && b.abstract.trim() ? { abstract: b.abstract } : {}),
          ...(typeof b?.content === 'string' ? { content: b.content } : {}),
        },
        user.login,
      )
      if (!res.ok) return fail(res.status, res.error)
      return { source: res.source, promoted: res.promoted }
    },
  },
  'memories/dismiss-promotion': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.dismissMemoryPromotion) return fail(501, 'memory promotion is not enabled on this hub')
      const id = Number(b?.id)
      if (!Number.isInteger(id) || id <= 0) return fail(400, 'positive integer id is required')
      const res = d.dismissMemoryPromotion(id, user.login)
      if (!res.ok) return fail(res.status, res.error)
      return { memory: res.memory }
    },
  },
  run: {
    run: async (d, user, b) => {
      const assignmentId = requireNonEmpty(b.assignmentId)
      if (!assignmentId) return fail(400, 'assignmentId is required')
      const entry = d.inspect.run(assignmentId)
      if (!entry) {
        return canGlobalDebug(user) ? fail(404, 'no such run') : fail(403, 'forbidden')
      }
      const placement = entry.ticketId ? d.queries.getTicketPlacement(entry.ticketId) : null
      if (!canReadInitiator(user, placement?.initiator, { allowGlobalDebug: true })) {
        return fail(403, 'forbidden')
      }
      const running = entry.kind === 'assignment.started'
      if (isSecretDataClass(placement?.dataClass)) {
        const safeData = entry.data ? { ...entry.data } : {}
        delete safeData.archive
        return {
          ...entry,
          data: safeData,
          running,
          restricted: true,
          restrictionReason: 'secret_data_class',
        }
      }
      const archive = typeof entry.data?.archive === 'string' ? entry.data.archive : undefined
      let files: string[] | undefined
      if (archive) {
        try {
          const entries = new Set(await readdir(archive))
          files = [
            'invocation.json',
            'stream.jsonl',
            'stderr.log',
            'context.json',
            'summary.json',
          ].filter((f) => entries.has(f))
        } catch {
          files = undefined
        }
      }
      const durationMs =
        typeof entry.data?.durationMs === 'number' && entry.data.durationMs > 0
          ? Math.round(entry.data.durationMs)
          : running
            ? Math.max(0, (d.now?.() ?? Date.now()) - entry.at)
            : undefined
      const analyzed =
        archive && files !== undefined ? await analyzeRunArchive(archive, durationMs) : undefined
      const analysis =
        analyzed ??
        (durationMs !== undefined
          ? {
              timingBreakdown: {
                generationMs: durationMs,
                readSearchMs: 0,
                commandMs: 0,
                toolMs: 0,
                totalMs: durationMs,
              },
              effects: [],
              steps: [],
              stepCount: 0,
            }
          : undefined)
      return {
        ...entry,
        running,
        ...(files ? { files } : {}),
        ...(analysis ? { analysis } : {}),
      }
    },
  },
  'run/stream': {
    run: async (d, user, b) => {
      const assignmentId = requireNonEmpty(b.assignmentId)
      if (!assignmentId) return fail(400, 'assignmentId is required')
      const entry = d.inspect.run(assignmentId)
      if (!entry) {
        return user.admin ? fail(404, 'no such run') : fail(403, 'forbidden')
      }
      const placement = entry.ticketId ? d.queries.getTicketPlacement(entry.ticketId) : null
      if (!canReadInitiator(user, placement?.initiator)) {
        return fail(403, 'forbidden')
      }
      const running = entry.kind === 'assignment.started'
      if (isSecretDataClass(placement?.dataClass)) {
        return {
          assignmentId,
          running,
          restricted: true,
          restrictionReason: 'secret_data_class',
          events: [],
          stderr: '',
          nextOffset: 0,
          nextStderrOffset: 0,
          totalBytes: 0,
          totalStderrBytes: 0,
          hasMore: false,
        }
      }
      const archive = typeof entry.data?.archive === 'string' ? entry.data.archive : ''
      const offset = Number.isFinite(Number(b.offset))
        ? Math.max(0, Math.floor(Number(b.offset)))
        : 0
      const stderrOffset = Number.isFinite(Number(b.stderrOffset))
        ? Math.max(0, Math.floor(Number(b.stderrOffset)))
        : 0
      const maxBytes =
        b.maxBytes !== undefined && b.maxBytes !== '' ? Number(b.maxBytes) : undefined
      const maxLines =
        b.maxLines !== undefined && b.maxLines !== '' ? Number(b.maxLines) : undefined
      return await readRunStream(archive, {
        assignmentId,
        running,
        offset,
        stderrOffset,
        ...(maxBytes !== undefined && Number.isFinite(maxBytes) ? { maxBytes } : {}),
        ...(maxLines !== undefined && Number.isFinite(maxLines) ? { maxLines } : {}),
      })
    },
  },
  context: {
    run: async (d, user, b) => {
      if (!d.inspectContext) return fail(501, 'context inspection is not enabled on this hub')
      const target = requireNonEmpty(b?.target) ?? requireNonEmpty(b?.ticketId) ?? 'main'
      if (target === 'main') {
        if (!canGlobalDebug(user)) return fail(403, 'forbidden')
      } else {
        const planMatch = target.match(/^plan:(\d+)$/)
        if (planMatch) {
          const planId = Number(planMatch[1])
          if (!canReadPlan(d, user, planId, { allowGlobalDebug: true })) {
            return fail(403, 'forbidden')
          }
          const planInitiator = d.planInitiator?.(planId)
          if (!planInitiator) return fail(404, 'no such plan')
        } else {
          if (!canReadTicket(d, user, target, { allowGlobalDebug: true })) {
            return fail(403, 'forbidden')
          }
          if (!d.queries.ticketExists(target)) return fail(404, 'no such ticket')
        }
      }
      const snapshot = await d.inspectContext(target)
      if (!snapshot) return fail(404, 'no such context target')
      return { context: snapshot }
    },
  },
  'debug/doctor': {
    run: async (d, user) => {
      if (!canGlobalDebug(user))
        return fail(403, 'debug/doctor requires admin or readonly_debug token')
      d.auditDebugQuery?.(user.login, 'debug/doctor')
      const base = d.inspect.debugDoctor()
      let runtimes
      if (d.probeRuntimes) {
        try {
          runtimes = await d.probeRuntimes()
        } catch {
          runtimes = undefined
        }
      }
      const mainModel = d.mainSessionModel
        ? `${d.mainSessionModel.provider}/${d.mainSessionModel.modelId}`
        : null
      return appendDoctorRuntimeChecks(base, {
        ...(runtimes ? { runtimes } : {}),
        ...(d.profiles !== undefined ? { profiles: d.profiles } : {}),
        ...(mainModel ? { mainSessionModel: mainModel } : {}),
        ...(d.buildInfo?.mainSessionStatus
          ? { mainSessionStatus: d.buildInfo.mainSessionStatus }
          : {}),
        ...(d.buildInfo?.degradedReasons ? { degradedReasons: d.buildInfo.degradedReasons } : {}),
        mainSessionConfigured: Boolean(d.mainSessionModel),
      })
    },
  },
  'debug/journal': {
    run: async (d, user, b) => {
      if (!canGlobalDebug(user))
        return fail(403, 'debug/journal requires admin or readonly_debug token')
      const opts = {
        ...(requireNonEmpty(b?.kind) ? { kind: requireNonEmpty(b.kind) } : {}),
        ...(requireNonEmpty(b?.kindPrefix) ? { kindPrefix: requireNonEmpty(b.kindPrefix) } : {}),
        ...(requireNonEmpty(b?.ticketId) ? { ticketId: requireNonEmpty(b.ticketId) } : {}),
        ...(requireNonEmpty(b?.triggerId) ? { triggerId: requireNonEmpty(b.triggerId) } : {}),
        ...(requireNonEmpty(b?.assignmentId)
          ? { assignmentId: requireNonEmpty(b.assignmentId) }
          : {}),
        ...(parseOptionalInt(b?.sinceMs ?? b?.since) !== undefined
          ? { sinceMs: parseOptionalInt(b?.sinceMs ?? b?.since) }
          : {}),
        ...(parseOptionalInt(b?.untilMs ?? b?.until) !== undefined
          ? { untilMs: parseOptionalInt(b?.untilMs ?? b?.until) }
          : {}),
        ...(parseOptionalInt(b?.afterSeq ?? b?.after) !== undefined
          ? { afterSeq: parseOptionalInt(b?.afterSeq ?? b?.after) }
          : {}),
        ...(parseOptionalInt(b?.limit) !== undefined ? { limit: parseOptionalInt(b?.limit) } : {}),
      }
      d.auditDebugQuery?.(user.login, 'debug/journal', opts)
      return d.inspect.debugJournal(opts)
    },
  },
  'debug/triggers': {
    run: async (d, user, b) => {
      if (!canGlobalDebug(user))
        return fail(403, 'debug/triggers requires admin or readonly_debug token')
      const opts = {
        ...(requireNonEmpty(b?.disposition) ? { disposition: requireNonEmpty(b.disposition) } : {}),
        ...(requireNonEmpty(b?.source) ? { source: requireNonEmpty(b.source) } : {}),
        ...(requireNonEmpty(b?.threadId) ? { threadId: requireNonEmpty(b.threadId) } : {}),
        ...(parseOptionalInt(b?.sinceMs ?? b?.since) !== undefined
          ? { sinceMs: parseOptionalInt(b?.sinceMs ?? b?.since) }
          : {}),
        ...(parseOptionalInt(b?.untilMs ?? b?.until) !== undefined
          ? { untilMs: parseOptionalInt(b?.untilMs ?? b?.until) }
          : {}),
        ...(parseOptionalInt(b?.limit) !== undefined ? { limit: parseOptionalInt(b?.limit) } : {}),
      }
      d.auditDebugQuery?.(user.login, 'debug/triggers', opts)
      return d.inspect.debugTriggers(opts)
    },
  },
  'debug/queues': {
    run: async (d, user, b) => {
      if (!canGlobalDebug(user))
        return fail(403, 'debug/queues requires admin or readonly_debug token')
      const rawQueue = requireNonEmpty(b?.queue) ?? 'all'
      if (rawQueue !== 'effect' && rawQueue !== 'outbox' && rawQueue !== 'all') {
        return fail(400, 'queue must be one of: effect, outbox, all')
      }
      const rawState = requireNonEmpty(b?.state) ?? 'all'
      if (
        rawState !== 'pending' &&
        rawState !== 'retrying' &&
        rawState !== 'dead' &&
        rawState !== 'all'
      ) {
        return fail(400, 'state must be one of: pending, retrying, dead, all')
      }
      const opts = {
        queue: rawQueue as 'effect' | 'outbox' | 'all',
        state: rawState as 'pending' | 'retrying' | 'dead' | 'all',
        ...(requireNonEmpty(b?.kind) ? { kind: requireNonEmpty(b.kind) } : {}),
        ...(requireNonEmpty(b?.ticketId) ? { ticketId: requireNonEmpty(b.ticketId) } : {}),
        ...(parseOptionalInt(b?.limit) !== undefined ? { limit: parseOptionalInt(b?.limit) } : {}),
      }
      d.auditDebugQuery?.(user.login, 'debug/queues', opts)
      return d.inspect.debugQueues(opts)
    },
  },
  'debug/ticket': {
    run: async (d, user, b) => {
      const ticketId = requireNonEmpty(b?.ticketId ?? b?.id)
      if (!ticketId) return fail(400, 'ticketId is required')
      if (!canGlobalDebug(user)) {
        if (!canReadTicket(d, user, ticketId, { allowGlobalDebug: true })) {
          return fail(403, 'forbidden')
        }
      }
      if (!d.queries.ticketExists(ticketId)) return fail(404, `no such ticket ${ticketId}`)
      const opts = {
        ...(parseOptionalInt(b?.activityLimit) !== undefined
          ? { activityLimit: parseOptionalInt(b?.activityLimit) }
          : {}),
        ...(parseOptionalInt(b?.reportLimit) !== undefined
          ? { reportLimit: parseOptionalInt(b?.reportLimit) }
          : {}),
        ...(parseOptionalInt(b?.inputLimit) !== undefined
          ? { inputLimit: parseOptionalInt(b?.inputLimit) }
          : {}),
      }
      const placement = d.queries.getTicketPlacement(ticketId)
      d.auditDebugQuery?.(user.login, 'debug/ticket', { ticketId })
      const view = d.inspect.debugTicket(ticketId, opts)
      if (!view) return fail(404, `no such ticket ${ticketId}`)
      if (isSecretDataClass(placement?.dataClass) && !view.restricted) {
        const safeTicket = { ...view.ticket }
        delete safeTicket.title
        delete safeTicket.latestActivity
        delete safeTicket.statusDetail
        const safeWhy =
          view.why && typeof view.why === 'object'
            ? (() => {
                const copy = { ...(view.why as Record<string, unknown>) }
                delete copy.detail
                delete copy.note
                return copy
              })()
            : view.why
        return {
          ...view,
          ticket: safeTicket,
          why: safeWhy,
          assignments: view.assignments.map((a) => {
            const copy = { ...(a as Record<string, unknown>) }
            delete copy.hasArchive
            delete copy.failure
            const safeEndedReason = sanitizeSecretEndedReason(
              typeof copy.endedReason === 'string' ? copy.endedReason : undefined,
            )
            if (safeEndedReason) copy.endedReason = safeEndedReason
            else delete copy.endedReason
            return copy
          }),
          reports: [],
          inputs: [],
          activities: view.activities.map((a) => {
            const copy = { ...(a as Record<string, unknown>) }
            delete copy.text
            delete copy.meta
            return copy
          }),
          queues: {
            effects: view.queues.effects.map((e) => {
              const copy = { ...(e as Record<string, unknown>) }
              delete copy.payload
              delete copy.lastError
              return copy
            }),
            outbox: view.queues.outbox.map((m) => {
              const copy = { ...(m as Record<string, unknown>) }
              delete copy.bodyPreview
              delete copy.address
              delete copy.lastError
              return copy
            }),
          },
          restricted: true as const,
          restrictionReason: 'secret_data_class' as const,
        }
      }
      return view
    },
  },
  'debug/assignment': {
    run: async (d, user, b) => {
      const assignmentId = requireNonEmpty(b?.assignmentId ?? b?.id)
      if (!assignmentId) return fail(400, 'assignmentId is required')
      const view = d.inspect.debugAssignment(assignmentId)
      if (!canGlobalDebug(user)) {
        if (
          !view ||
          !canReadTicket(d, user, view.assignment.ticketId, { allowGlobalDebug: true })
        ) {
          return fail(403, 'forbidden')
        }
      }
      if (!view) return fail(404, `no such assignment ${assignmentId}`)
      const placement = d.queries.getTicketPlacement(view.assignment.ticketId)
      d.auditDebugQuery?.(user.login, 'debug/assignment', { assignmentId })
      if (isSecretDataClass(placement?.dataClass) && !view.restricted) {
        const safeAssignment = { ...(view.assignment as Record<string, unknown>) }
        delete safeAssignment.promptPreview
        delete safeAssignment.failure
        const safeEndedReason = sanitizeSecretEndedReason(
          typeof safeAssignment.endedReason === 'string' ? safeAssignment.endedReason : undefined,
        )
        if (safeEndedReason) safeAssignment.endedReason = safeEndedReason
        else delete safeAssignment.endedReason
        const safeEnded = view.ended
          ? {
              ...view.ended,
              data:
                view.ended.data && typeof view.ended.data === 'object'
                  ? (() => {
                      const copy = { ...(view.ended.data as Record<string, unknown>) }
                      delete copy.archive
                      delete copy.message
                      delete copy.error
                      delete copy.stderr
                      return copy
                    })()
                  : view.ended.data,
            }
          : undefined
        return {
          assignment: safeAssignment,
          ...(safeEnded ? { ended: safeEnded } : {}),
          reports: view.reports.map((r) => {
            const copy = { ...(r as Record<string, unknown>) }
            delete copy.data
            return copy
          }),
          restricted: true as const,
          restrictionReason: 'secret_data_class' as const,
        }
      }
      return view
    },
  },
  'debug/archive': {
    run: async (d, user, b) => {
      const assignmentId = requireNonEmpty(b?.assignmentId ?? b?.id)
      if (!assignmentId) return fail(400, 'assignmentId is required')
      const file = (requireNonEmpty(b?.file) ?? 'stderr.log') as DebugArchiveFileName
      if (!DEBUG_ARCHIVE_FILES.includes(file)) {
        return fail(400, `file must be one of: ${DEBUG_ARCHIVE_FILES.join(', ')}`)
      }
      const assignment = d.inspect.debugAssignment(assignmentId)
      if (!canGlobalDebug(user)) {
        if (
          !assignment ||
          !canReadTicket(d, user, assignment.assignment.ticketId, { allowGlobalDebug: true })
        ) {
          return fail(403, 'forbidden')
        }
      }
      if (!assignment) return fail(404, `no such assignment ${assignmentId}`)
      const placement = d.queries.getTicketPlacement(assignment.assignment.ticketId)
      d.auditDebugQuery?.(user.login, 'debug/archive', { assignmentId, file })
      if (isSecretDataClass(placement?.dataClass)) {
        return {
          ok: true as const,
          assignmentId,
          ticketId: assignment.assignment.ticketId,
          file,
          totalBytes: 0,
          truncated: false,
          content: '',
          restricted: true as const,
          restrictionReason: 'secret_data_class' as const,
        }
      }
      const opts = {
        file,
        ...(parseOptionalInt(b?.tailLines ?? b?.tail) !== undefined
          ? { tailLines: parseOptionalInt(b?.tailLines ?? b?.tail) }
          : {}),
        ...(parseOptionalInt(b?.offset) !== undefined
          ? { offset: parseOptionalInt(b?.offset) }
          : {}),
        ...(parseOptionalInt(b?.limitBytes) !== undefined
          ? { limitBytes: parseOptionalInt(b?.limitBytes) }
          : {}),
      }
      const res = await d.inspect.debugArchive(assignmentId, opts)
      if (!res.ok) return fail(res.status, res.error)
      return res
    },
  },
  'debug/state': {
    run: async (d, user, b) => {
      if (!canGlobalDebug(user))
        return fail(403, 'debug/state requires admin or readonly_debug token')
      const section = requireNonEmpty(b?.section) as DebugStateSection | undefined
      if (!section || !DEBUG_STATE_SECTIONS.includes(section)) {
        return fail(400, `section must be one of: ${DEBUG_STATE_SECTIONS.join(', ')}`)
      }
      const opts = {
        section,
        ...(requireNonEmpty(b?.status) ? { status: requireNonEmpty(b.status) } : {}),
        ...(parseOptionalInt(b?.limit) !== undefined ? { limit: parseOptionalInt(b?.limit) } : {}),
      }
      d.auditDebugQuery?.(user.login, 'debug/state', opts)
      return d.inspect.debugState(opts)
    },
  },
  'debug/bundle': {
    run: async (d, user, b) => {
      const rawScope = requireNonEmpty(b?.scope)
      const ref = requireNonEmpty(b?.ref ?? b?.ticketId)
      const scope = (rawScope ?? (ref ? 'ticket' : 'hub')) as 'hub' | 'ticket' | 'plan'
      if (scope !== 'hub' && scope !== 'ticket' && scope !== 'plan') {
        return fail(400, 'scope must be one of: hub, ticket, plan')
      }
      const format = (requireNonEmpty(b?.format) ?? 'json') as 'json' | 'markdown'
      if (format !== 'json' && format !== 'markdown') {
        return fail(400, 'format must be one of: json, markdown')
      }
      let secretTicket = false
      if (scope === 'ticket' && ref) {
        if (!canGlobalDebug(user)) {
          if (!canReadTicket(d, user, ref, { allowGlobalDebug: true })) {
            return fail(403, 'forbidden')
          }
        }
        if (!d.queries.ticketExists(ref)) return fail(404, `no such ticket ${ref}`)
        secretTicket = isSecretDataClass(d.queries.getTicketPlacement(ref)?.dataClass)
      } else if (!canGlobalDebug(user)) {
        return fail(403, 'debug/bundle requires admin or readonly_debug token')
      }
      const opts = {
        scope,
        ...(ref ? { ref } : {}),
        ...(parseOptionalInt(b?.sinceMs ?? b?.since) !== undefined
          ? { sinceMs: parseOptionalInt(b?.sinceMs ?? b?.since) }
          : {}),
        format,
      }
      d.auditDebugQuery?.(user.login, 'debug/bundle', { scope, ...(ref ? { ref } : {}), format })
      const res = await d.inspect.debugBundle(opts)
      if (secretTicket && res.format === 'json' && res.bundle && !res.bundle.restricted) {
        const safeBundle = { ...(res.bundle as Record<string, unknown>) }
        delete safeBundle.latestStderrTail
        return {
          ...res,
          bundle: {
            ...safeBundle,
            restricted: true as const,
            restrictionReason: 'secret_data_class' as const,
          },
        }
      }
      return res
    },
  },
}
