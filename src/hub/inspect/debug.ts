// Read-only diagnostic views replacing direct SQL queries on `hub.db`.
// All SQL lives in `src/hub/repos/`; all outputs pass through `redact.ts`.
import { existsSync } from 'node:fs'
import { open, stat, type FileHandle } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import {
  countEffectQueueStates,
  countOutboxQueueStates,
  getAssignmentDebugRecord,
  listAssignmentTicketIds,
  listCronJobStateDebug,
  listReportsForAssignmentDebug,
  listTicketAssignmentsDebug,
  listTicketDepsDebug,
  listTicketReportsDebug,
  listTicketSubscriptionsDebug,
  listTriggerLinkedTicketIds,
  listWhitelistedHubState,
  queryEffectsDebug,
  queryJournalDebug,
  queryOutboxDebug,
  queryTriggersDebug,
  type DebugQueueCounts,
  type QueueStateFilter,
} from '../repos/debug.ts'
import { listRecentTicketActivities } from '../repos/assignments.ts'
import { listProposalsFiltered } from '../repos/control-proposals.ts'
import { getLatestAssignmentEndedJournal } from '../repos/journal.ts'
import { listPlanRows, listPlanStepsWithDeps } from '../repos/plans.ts'
import { listQuestionRecords } from '../repos/questions.ts'
import { isSecretDataClass, sanitizeSecretEndedReason } from '../../protocol/assignment.ts'
import {
  getTicketPlacementRaw,
  listRecentTicketInputs,
  listTicketDataClassesByIds,
} from '../repos/tickets.ts'
import { planStatusFromCode } from '../shared/plan-status.ts'
import type { InspectCtx } from './index.ts'
import { redactJsonString, redactString, redactText, redactValue } from './redact.ts'
import {
  isFsNotFound,
  readHandleRange,
  trimLeadingIncompleteUtf8,
  trimTrailingIncompleteUtf8,
} from './utf8-bounds.ts'
import { ticket } from './views.ts'
import { why } from './why.ts'

export const DEBUG_ARCHIVE_FILES = [
  'stderr.log',
  'stream.jsonl',
  'invocation.json',
  'summary.json',
  'context.json',
] as const

export type DebugArchiveFileName = (typeof DEBUG_ARCHIVE_FILES)[number]

export const DEBUG_STATE_SECTIONS = [
  'plans',
  'questions',
  'proposals',
  'deps',
  'kv',
  'cron',
] as const
export type DebugStateSection = (typeof DEBUG_STATE_SECTIONS)[number]

const WHITELISTED_HUB_STATE_KEYS = ['paused', 'control_confirm_mode', 'auto_archive_days'] as const

const MAX_LIMIT = 200
const MAX_ARCHIVE_BYTES = 32 * 1024
const TAIL_CHUNK_BYTES = 8 * 1024

function clampLimit(raw: number | undefined, fallback: number, max = MAX_LIMIT): number {
  if (typeof raw !== 'number' || !Number.isFinite(raw)) return fallback
  return Math.max(1, Math.min(max, Math.floor(raw)))
}

export interface DebugJournalOptions {
  kind?: string
  kindPrefix?: string
  ticketId?: string
  triggerId?: string
  assignmentId?: string
  sinceMs?: number
  untilMs?: number
  afterSeq?: number
  limit?: number
}

export function listSecretTicketIds(c: InspectCtx, ticketIds: readonly string[]): Set<string> {
  const out = new Set<string>()
  const dataClasses = listTicketDataClassesByIds(c.db, ticketIds)
  for (const [id, dataClass] of dataClasses) {
    if (isSecretDataClass(dataClass)) out.add(id)
  }
  return out
}

function extractEffectTicketId(payload: string): string | undefined {
  try {
    const parsed = JSON.parse(payload) as { ticketId?: unknown; ticket_id?: unknown }
    if (typeof parsed.ticketId === 'string' && parsed.ticketId.trim()) return parsed.ticketId
    if (typeof parsed.ticket_id === 'string' && parsed.ticket_id.trim()) return parsed.ticket_id
  } catch {
    // ignore malformed effect payload
  }
  return undefined
}

export interface DebugJournalResult {
  total: number
  limit: number
  restricted?: true
  restrictionReason?: 'secret_data_class'
  entries: {
    seq: number
    at: number
    kind: string
    triggerId?: string
    ticketId?: string
    assignmentId?: string
    ref?: string
    data: unknown
    restricted?: true
    restrictionReason?: 'secret_data_class'
  }[]
}

export function debugJournal(c: InspectCtx, opts: DebugJournalOptions = {}): DebugJournalResult {
  const limit = clampLimit(opts.limit, 50)
  const { total, entries } = queryJournalDebug(c.db, { ...opts, limit })
  const missingTicketAssignmentIds: string[] = []
  const missingTicketTriggerIds: string[] = []
  const candidateTicketIds: string[] = []
  if (opts.ticketId) candidateTicketIds.push(opts.ticketId)
  for (const e of entries) {
    if (e.ticketId) {
      candidateTicketIds.push(e.ticketId)
    } else {
      if (e.assignmentId) missingTicketAssignmentIds.push(e.assignmentId)
      if (e.triggerId) missingTicketTriggerIds.push(e.triggerId)
    }
  }
  const assignmentTicketMap =
    missingTicketAssignmentIds.length > 0
      ? listAssignmentTicketIds(c.db, missingTicketAssignmentIds)
      : new Map<string, string>()
  for (const tid of assignmentTicketMap.values()) candidateTicketIds.push(tid)

  const triggerTicketMap =
    missingTicketTriggerIds.length > 0
      ? listTriggerLinkedTicketIds(c.db, missingTicketTriggerIds)
      : new Map<string, Set<string>>()
  for (const tids of triggerTicketMap.values()) {
    for (const tid of tids) candidateTicketIds.push(tid)
  }

  const secretIds = listSecretTicketIds(c, candidateTicketIds)
  const scopeRestricted = Boolean(opts.ticketId && secretIds.has(opts.ticketId))

  return {
    total,
    limit,
    ...(scopeRestricted
      ? { restricted: true as const, restrictionReason: 'secret_data_class' as const }
      : {}),
    entries: entries.map((e) => {
      let restricted = scopeRestricted || Boolean(e.ticketId && secretIds.has(e.ticketId))
      if (!restricted && e.assignmentId) {
        const tid = assignmentTicketMap.get(e.assignmentId)
        if (tid && secretIds.has(tid)) restricted = true
      }
      if (!restricted && e.triggerId) {
        const tids = triggerTicketMap.get(e.triggerId)
        if (tids) {
          for (const tid of tids) {
            if (secretIds.has(tid)) {
              restricted = true
              break
            }
          }
        }
      }
      if (restricted) {
        return {
          ...e,
          data: {},
          restricted: true as const,
          restrictionReason: 'secret_data_class' as const,
        }
      }
      return {
        ...e,
        data: redactValue(e.data, { maxStringChars: 400 }),
      }
    }),
  }
}

export interface DebugTriggersOptions {
  disposition?: string
  source?: string
  threadId?: string
  sinceMs?: number
  untilMs?: number
  limit?: number
}

export interface DebugTriggersResult {
  total: number
  limit: number
  items: {
    id: string
    threadId: string
    disposition: string
    reason?: string
    receivedAt: number
    source?: string
    actor?: string
    addressed?: string
    textPreview?: string
    decision?: {
      decision: string
      strength: string
      basis: string
      note?: string
      ticketId?: string
      at: number
    }
    restricted?: true
    restrictionReason?: 'secret_data_class'
  }[]
}

export function debugTriggers(c: InspectCtx, opts: DebugTriggersOptions = {}): DebugTriggersResult {
  const limit = clampLimit(opts.limit, 50)
  const { total, items } = queryTriggersDebug(c.db, { ...opts, limit })
  const triggerTicketMap =
    items.length > 0
      ? listTriggerLinkedTicketIds(
          c.db,
          items.map((r) => r.id),
        )
      : new Map<string, Set<string>>()
  const linkedTicketIds: string[] = []
  for (const row of items) {
    if (row.decision?.ticketId) linkedTicketIds.push(row.decision.ticketId)
    const mapped = triggerTicketMap.get(row.id)
    if (mapped) {
      for (const tid of mapped) linkedTicketIds.push(tid)
    }
  }
  const secretIds = listSecretTicketIds(c, linkedTicketIds)

  return {
    total,
    limit,
    items: items.map((row) => {
      let restricted = Boolean(row.decision?.ticketId && secretIds.has(row.decision.ticketId))
      if (!restricted) {
        const mapped = triggerTicketMap.get(row.id)
        if (mapped) {
          for (const tid of mapped) {
            if (secretIds.has(tid)) {
              restricted = true
              break
            }
          }
        }
      }
      let source: string | undefined
      let actor: string | undefined
      let addressed: string | undefined
      let textPreview: string | undefined
      try {
        const parsed = JSON.parse(row.data) as {
          source?: string
          actor?: { login?: string }
          addressed?: string
          text?: string
        }
        source = typeof parsed.source === 'string' ? parsed.source : undefined
        actor = typeof parsed.actor?.login === 'string' ? parsed.actor.login : undefined
        addressed = typeof parsed.addressed === 'string' ? parsed.addressed : undefined
        if (!restricted && typeof parsed.text === 'string' && parsed.text.trim()) {
          textPreview = redactString(parsed.text.replace(/\s+/g, ' ').trim(), 300)
        }
      } catch {
        // ignore malformed trigger json
      }
      const safeDecision = row.decision
        ? (() => {
            const { note, ...rest } = row.decision
            if (restricted || !note) return rest
            return { ...rest, note: redactString(note, 240) }
          })()
        : undefined
      return {
        id: row.id,
        threadId: row.threadId,
        disposition: row.disposition,
        ...(!restricted && row.reason ? { reason: redactString(row.reason, 200) } : {}),
        receivedAt: row.receivedAt,
        ...(source ? { source } : {}),
        ...(actor ? { actor } : {}),
        ...(addressed ? { addressed } : {}),
        ...(textPreview ? { textPreview } : {}),
        ...(safeDecision ? { decision: safeDecision } : {}),
        ...(restricted
          ? { restricted: true as const, restrictionReason: 'secret_data_class' as const }
          : {}),
      }
    }),
  }
}

export interface DebugQueuesOptions {
  queue?: 'effect' | 'outbox' | 'all'
  state?: QueueStateFilter
  kind?: string
  ticketId?: string
  limit?: number
}

export interface DebugQueuesResult {
  now: number
  restricted?: true
  restrictionReason?: 'secret_data_class'
  counts: {
    effect: DebugQueueCounts
    outbox: DebugQueueCounts
  }
  effects: {
    id: number
    kind: string
    state: 'pending' | 'retrying' | 'dead'
    attempts: number
    nextAt: number
    overdueMs: number
    lastError?: string
    payload?: unknown
    restricted?: true
    restrictionReason?: 'secret_data_class'
  }[]
  outbox: {
    id: number
    ticketId?: string
    state: 'pending' | 'retrying' | 'dead'
    attempts: number
    nextAt: number
    overdueMs: number
    lastError?: string
    address?: unknown
    bodyPreview?: string
    restricted?: true
    restrictionReason?: 'secret_data_class'
  }[]
}

export function debugQueues(c: InspectCtx, opts: DebugQueuesOptions = {}): DebugQueuesResult {
  const queue = opts.queue ?? 'all'
  const state: QueueStateFilter = opts.state ?? 'all'
  const limit = clampLimit(opts.limit, 50)
  const now = c.now()

  const effectCounts = countEffectQueueStates(c.db)
  const outboxCounts = countOutboxQueueStates(c.db)

  const rawEffects =
    queue === 'outbox'
      ? []
      : queryEffectsDebug(c.db, { state, kind: opts.kind, ticketId: opts.ticketId, limit })
  const rawOutbox =
    queue === 'effect' ? [] : queryOutboxDebug(c.db, { state, ticketId: opts.ticketId, limit })

  const candidateTicketIds: string[] = []
  if (opts.ticketId) candidateTicketIds.push(opts.ticketId)
  const effectTicketIds = rawEffects.map((e) => extractEffectTicketId(e.payload))
  for (const tid of effectTicketIds) {
    if (tid) candidateTicketIds.push(tid)
  }
  for (const m of rawOutbox) {
    if (m.ticketId) candidateTicketIds.push(m.ticketId)
  }
  const secretIds = listSecretTicketIds(c, candidateTicketIds)
  const scopeRestricted = Boolean(opts.ticketId && secretIds.has(opts.ticketId))

  const effects = rawEffects.map((e, i) => {
    const tid = effectTicketIds[i]
    const restricted = scopeRestricted || Boolean(tid && secretIds.has(tid))
    const base = {
      id: e.id,
      kind: e.kind,
      state: e.state,
      attempts: e.attempts,
      nextAt: e.nextAt,
      overdueMs: e.state === 'dead' ? 0 : Math.max(0, now - e.nextAt),
    }
    if (restricted) {
      return {
        ...base,
        restricted: true as const,
        restrictionReason: 'secret_data_class' as const,
      }
    }
    return {
      ...base,
      ...(e.lastError ? { lastError: redactString(e.lastError, 400) } : {}),
      payload: redactJsonString(e.payload, { maxStringChars: 300, maxDepth: 4 }),
    }
  })

  const outbox = rawOutbox.map((m) => {
    const restricted = scopeRestricted || Boolean(m.ticketId && secretIds.has(m.ticketId))
    const base = {
      id: m.id,
      ...(m.ticketId ? { ticketId: m.ticketId } : {}),
      state: m.state,
      attempts: m.attempts,
      nextAt: m.nextAt,
      overdueMs: m.state === 'dead' ? 0 : Math.max(0, now - m.nextAt),
    }
    if (restricted) {
      return {
        ...base,
        restricted: true as const,
        restrictionReason: 'secret_data_class' as const,
      }
    }
    return {
      ...base,
      ...(m.lastError ? { lastError: redactString(m.lastError, 400) } : {}),
      address: redactJsonString(m.address, { maxStringChars: 200, maxDepth: 3 }),
      bodyPreview: redactString(m.body, 400),
    }
  })

  return {
    now,
    ...(scopeRestricted
      ? { restricted: true as const, restrictionReason: 'secret_data_class' as const }
      : {}),
    counts: { effect: effectCounts, outbox: outboxCounts },
    effects,
    outbox,
  }
}

export interface DebugTicketOptions {
  activityLimit?: number
  reportLimit?: number
  inputLimit?: number
}

function isSecretTicket(c: InspectCtx, ticketId: string): boolean {
  const placement = getTicketPlacementRaw<{ dataClass?: string }>(c.db, ticketId)
  return isSecretDataClass(placement?.dataClass)
}

export function debugTicket(c: InspectCtx, ticketId: string, opts: DebugTicketOptions = {}) {
  const t = ticket(c, ticketId)
  if (!t) return null

  const restricted = isSecretTicket(c, ticketId)
  const activityLimit = clampLimit(opts.activityLimit, 30, 100)
  const reportLimit = clampLimit(opts.reportLimit, 20, 100)
  const inputLimit = clampLimit(opts.inputLimit, 20, 100)

  const assignments = listTicketAssignmentsDebug(c.db, ticketId, 50).map((a) => {
    if (restricted) {
      return {
        id: a.id,
        status: a.status,
        role: a.role,
        accepted: a.accepted,
        attempt: a.attempt,
        depth: a.depth,
        ...(a.sessionRef ? { sessionRef: a.sessionRef } : {}),
        ...(a.endedReason ? { endedReason: sanitizeSecretEndedReason(a.endedReason) } : {}),
        createdAt: a.createdAt,
      }
    }
    const endedJournal = getLatestAssignmentEndedJournal(c.db, a.id)
    const archive =
      typeof endedJournal?.data?.archive === 'string' ? endedJournal.data.archive : undefined
    return {
      id: a.id,
      status: a.status,
      role: a.role,
      accepted: a.accepted,
      attempt: a.attempt,
      depth: a.depth,
      ...(a.sessionRef ? { sessionRef: a.sessionRef } : {}),
      ...(a.endedReason ? { endedReason: a.endedReason } : {}),
      ...(a.failure ? { failure: redactString(a.failure, 400) } : {}),
      createdAt: a.createdAt,
      hasArchive: Boolean(archive && existsSync(archive)),
    }
  })

  const reports = restricted
    ? []
    : listTicketReportsDebug(c.db, ticketId, reportLimit).map((r) => ({
        id: r.id,
        assignmentId: r.assignmentId,
        status: r.status,
        ...(r.origin ? { origin: r.origin } : {}),
        at: r.at,
        data: redactJsonString(r.data, { maxStringChars: 400, maxDepth: 4 }),
      }))

  const inputs = restricted
    ? []
    : listRecentTicketInputs(c.db, ticketId, inputLimit).map((r) => ({
        id: r.id,
        item: redactJsonString(r.item, { maxStringChars: 300, maxDepth: 3 }),
      }))

  const activities = listRecentTicketActivities(c.db, ticketId, activityLimit).map((a) => {
    if (restricted) {
      const { text: _text, meta: _meta, ...safeActivity } = a
      return safeActivity
    }
    return {
      ...a,
      text: redactString(a.text, 300),
      ...(a.meta ? { meta: redactValue(a.meta, { maxStringChars: 200 }) } : {}),
    }
  })

  const subscriptions = listTicketSubscriptionsDebug(c.db, ticketId)
  const deps = listTicketDepsDebug(c.db, { ticketId, limit: 50 })
  const queues = debugQueues(c, { ticketId, state: 'all', limit: 20 })

  const safeTicket = redactValue(t, { maxStringChars: 400 }) as typeof t
  const rawWhy = why(c, ticketId)
  if (restricted) {
    const strippedTicket = { ...safeTicket }
    delete strippedTicket.title
    delete strippedTicket.latestActivity
    delete strippedTicket.statusDetail

    const strippedWhy = { ...rawWhy }
    delete strippedWhy.detail
    delete strippedWhy.note

    return {
      ticket: strippedTicket,
      why: redactValue(strippedWhy, { maxStringChars: 400 }),
      subscriptions,
      deps,
      assignments,
      reports,
      inputs,
      activities,
      queues: {
        effects: queues.effects.map(
          ({ payload: _payload, lastError: _lastError, ...rest }) => rest,
        ),
        outbox: queues.outbox.map(
          ({ bodyPreview: _bodyPreview, address: _address, lastError: _lastError, ...rest }) =>
            rest,
        ),
      },
      restricted: true as const,
      restrictionReason: 'secret_data_class' as const,
    }
  }

  return {
    ticket: safeTicket,
    why: redactValue(rawWhy, { maxStringChars: 400 }),
    subscriptions,
    deps,
    assignments,
    reports,
    inputs,
    activities,
    queues: {
      effects: queues.effects,
      outbox: queues.outbox,
    },
  }
}

export function debugAssignment(c: InspectCtx, assignmentId: string) {
  const rec = getAssignmentDebugRecord(c.db, assignmentId)
  if (!rec) return null

  const restricted = isSecretTicket(c, rec.ticketId)
  const endedJournal = getLatestAssignmentEndedJournal(c.db, assignmentId)
  const archive =
    !restricted && typeof endedJournal?.data?.archive === 'string'
      ? endedJournal.data.archive
      : undefined
  const archiveFiles =
    archive && existsSync(archive)
      ? DEBUG_ARCHIVE_FILES.filter((f) => existsSync(join(archive, f)))
      : []

  const reports = listReportsForAssignmentDebug(c.db, assignmentId, 20).map((r) => ({
    id: r.id,
    status: r.status,
    ...(r.origin ? { origin: r.origin } : {}),
    at: r.at,
    ...(restricted ? {} : { data: redactJsonString(r.data, { maxStringChars: 500, maxDepth: 4 }) }),
  }))

  const contextCount = (() => {
    try {
      const parsed = JSON.parse(rec.context) as unknown
      return Array.isArray(parsed) ? parsed.length : 0
    } catch {
      return 0
    }
  })()

  const endedData = (() => {
    if (!endedJournal) return undefined
    if (!restricted) return redactValue(endedJournal.data, { maxStringChars: 400 })
    const safeData =
      endedJournal.data && typeof endedJournal.data === 'object'
        ? { ...(endedJournal.data as Record<string, unknown>) }
        : endedJournal.data
    if (safeData && typeof safeData === 'object') {
      const obj = safeData as Record<string, unknown>
      delete obj.archive
      delete obj.message
      delete obj.error
      delete obj.stderr
    }
    return redactValue(safeData, { maxStringChars: 400 })
  })()

  return {
    assignment: {
      id: rec.id,
      ticketId: rec.ticketId,
      status: rec.status,
      role: rec.role,
      accepted: rec.accepted,
      attempt: rec.attempt,
      depth: rec.depth,
      ...(rec.sessionRef ? { sessionRef: rec.sessionRef } : {}),
      ...(rec.endedReason
        ? {
            endedReason: restricted ? sanitizeSecretEndedReason(rec.endedReason) : rec.endedReason,
          }
        : {}),
      ...(!restricted && rec.failure ? { failure: redactString(rec.failure, 500) } : {}),
      createdAt: rec.createdAt,
      ...(!restricted ? { promptPreview: redactString(rec.prompt, 500) } : {}),
      contextCount,
    },
    ...(endedJournal
      ? {
          ended: {
            seq: endedJournal.seq,
            at: endedJournal.at,
            data: endedData,
          },
        }
      : {}),
    ...(!restricted ? { archiveFiles } : {}),
    reports,
    ...(restricted
      ? { restricted: true as const, restrictionReason: 'secret_data_class' as const }
      : {}),
  }
}

export interface DebugArchiveOptions {
  file: DebugArchiveFileName
  tailLines?: number
  offset?: number
  limitBytes?: number
}

export async function debugArchive(c: InspectCtx, assignmentId: string, opts: DebugArchiveOptions) {
  if (!DEBUG_ARCHIVE_FILES.includes(opts.file)) {
    return {
      ok: false as const,
      status: 400,
      error: `file must be one of: ${DEBUG_ARCHIVE_FILES.join(', ')}`,
    }
  }
  const rec = getAssignmentDebugRecord(c.db, assignmentId)
  if (!rec) return { ok: false as const, status: 404, error: `no such assignment ${assignmentId}` }

  if (isSecretTicket(c, rec.ticketId)) {
    return {
      ok: true as const,
      assignmentId,
      ticketId: rec.ticketId,
      file: opts.file,
      totalBytes: 0,
      truncated: false,
      content: '',
      restricted: true as const,
      restrictionReason: 'secret_data_class' as const,
    }
  }

  const endedJournal = getLatestAssignmentEndedJournal(c.db, assignmentId)
  const archiveDir =
    typeof endedJournal?.data?.archive === 'string' ? endedJournal.data.archive : undefined
  if (!archiveDir) {
    return {
      ok: false as const,
      status: 404,
      error: `archive not available for assignment ${assignmentId}`,
    }
  }

  const target = resolve(archiveDir, opts.file)
  const limitBytes = Math.max(
    256,
    Math.min(MAX_ARCHIVE_BYTES, Math.floor(opts.limitBytes ?? MAX_ARCHIVE_BYTES)),
  )

  let handle: FileHandle | undefined
  try {
    handle = await open(target, 'r')
    const st = await handle.stat()
    const totalBytes = st.size

    let content: string
    let truncated = false
    if (
      typeof opts.tailLines === 'number' &&
      Number.isFinite(opts.tailLines) &&
      opts.tailLines > 0
    ) {
      const n = Math.min(500, Math.floor(opts.tailLines))
      const maxTailReadBytes = Math.max(limitBytes * 4, 64 * 1024)
      let pos = totalBytes
      let bytesCollected = 0
      let newlineCount = 0
      let hitLineLimit = false
      const chunks: Buffer[] = []

      while (pos > 0 && bytesCollected < maxTailReadBytes) {
        const remainingBudget = maxTailReadBytes - bytesCollected
        const toRead = Math.min(TAIL_CHUNK_BYTES, pos, remainingBudget)
        const readOffset = pos - toRead
        const chunk = await readHandleRange(handle, readOffset, toRead)
        if (chunk.length === 0) break

        let foundIdx = -1
        for (let i = chunk.length - 1; i >= 0; i--) {
          if (chunk[i] === 0x0a) {
            newlineCount++
            if (newlineCount === n) {
              foundIdx = i
              break
            }
          }
        }

        if (foundIdx >= 0) {
          chunks.push(chunk.subarray(foundIdx + 1))
          hitLineLimit = true
          break
        }

        chunks.push(chunk)
        bytesCollected += chunk.length
        pos = readOffset
      }

      chunks.reverse()
      let combined =
        chunks.length === 0
          ? Buffer.alloc(0)
          : chunks.length === 1
            ? chunks[0]
            : Buffer.concat(chunks)
      if (!hitLineLimit && pos > 0) {
        combined = trimLeadingIncompleteUtf8(combined)
      }
      const sliced = combined.toString('utf8')
      const capped = redactText(sliced, limitBytes)
      content = capped.text
      truncated = hitLineLimit || pos > 0 || capped.truncated
    } else {
      const offset =
        typeof opts.offset === 'number' && Number.isFinite(opts.offset) && opts.offset > 0
          ? Math.floor(opts.offset)
          : 0
      if (offset >= totalBytes) {
        content = ''
        truncated = false
      } else {
        const toRead = Math.min(limitBytes, totalBytes - offset)
        const rawBuf = await readHandleRange(handle, offset, toRead)
        let safeBuf = rawBuf
        if (offset > 0) safeBuf = trimLeadingIncompleteUtf8(safeBuf)
        if (offset + rawBuf.length < totalBytes) safeBuf = trimTrailingIncompleteUtf8(safeBuf)
        const slice = safeBuf.toString('utf8')
        const capped = redactText(slice, limitBytes)
        content = capped.text
        truncated = offset + rawBuf.length < totalBytes || capped.truncated
      }
    }

    return {
      ok: true as const,
      assignmentId,
      ticketId: rec.ticketId,
      file: opts.file,
      totalBytes,
      truncated,
      content,
    }
  } catch (err) {
    if (isFsNotFound(err)) {
      try {
        await stat(archiveDir)
      } catch {
        return {
          ok: false as const,
          status: 404,
          error: `archive not available for assignment ${assignmentId}`,
        }
      }
      return {
        ok: false as const,
        status: 404,
        error: `archive file ${opts.file} not found for ${assignmentId}`,
      }
    }
    throw err
  } finally {
    await handle?.close()
  }
}

export interface DebugStateOptions {
  section: DebugStateSection
  status?: string
  limit?: number
}

export function debugState(c: InspectCtx, opts: DebugStateOptions) {
  const limit = clampLimit(opts.limit, 50)

  if (opts.section === 'plans') {
    const rows = listPlanRows(c.db, {}).slice(0, limit)
    return {
      section: 'plans' as const,
      total: rows.length,
      items: rows.map((p) => {
        const { rows: stepRows } = listPlanStepsWithDeps(c.db, p.id)
        return {
          id: p.id,
          slug: p.slug,
          title: p.title,
          status: planStatusFromCode(p.status),
          ...(p.projectName ? { project: p.projectName } : {}),
          ...(p.orchestratorRole ? { orchestratorRole: p.orchestratorRole } : {}),
          initiator: p.initiator,
          version: p.version,
          updatedAt: p.updatedAt,
          stepCount: stepRows.length,
          boundStepCount: stepRows.filter((s) => Boolean(s.ticketId)).length,
        }
      }),
    }
  }

  if (opts.section === 'questions') {
    const statusFilter =
      opts.status === 'pending' ||
      opts.status === 'answered' ||
      opts.status === 'dismissed' ||
      opts.status === 'declined'
        ? opts.status
        : undefined
    const items = listQuestionRecords(c.db, {
      ...(statusFilter ? { status: statusFilter } : {}),
      limit,
    }).map((q) => ({
      id: q.id,
      status: q.status,
      callerKind: q.callerKind,
      targetKind: q.targetKind,
      ...(q.role ? { role: q.role } : {}),
      ...(q.ticketId ? { ticketId: q.ticketId } : {}),
      ...(q.planId !== undefined ? { planId: q.planId } : {}),
      initiator: q.initiator,
      ...(q.title ? { title: redactString(q.title, 200) } : {}),
      createdAt: q.createdAt,
      ...(q.answeredAt ? { answeredAt: q.answeredAt } : {}),
    }))
    return { section: 'questions' as const, total: items.length, items }
  }

  if (opts.section === 'proposals') {
    const statusFilter =
      opts.status === 'pending' ||
      opts.status === 'applied' ||
      opts.status === 'rejected' ||
      opts.status === 'expired' ||
      opts.status === 'stale'
        ? opts.status
        : undefined
    const items = listProposalsFiltered(c.db, {
      ...(statusFilter ? { status: statusFilter } : {}),
      limit,
    }).map((p) => ({
      id: p.id,
      domain: p.domain,
      action: p.action,
      riskLevel: p.riskLevel,
      status: p.status,
      actor: p.actor,
      summary: redactString(p.summary, 240),
      createdAt: p.createdAt,
      expiresAt: p.expiresAt,
      ...(p.resolvedAt ? { resolvedAt: p.resolvedAt } : {}),
      ...(p.resolvedBy ? { resolvedBy: p.resolvedBy } : {}),
    }))
    return { section: 'proposals' as const, total: items.length, items }
  }

  if (opts.section === 'deps') {
    const items = listTicketDepsDebug(c.db, { limit })
    return { section: 'deps' as const, total: items.length, items }
  }

  if (opts.section === 'cron') {
    const items = listCronJobStateDebug(c.db, limit)
    return { section: 'cron' as const, total: items.length, items }
  }

  // kv (strict whitelist only)
  const items = listWhitelistedHubState(c.db, WHITELISTED_HUB_STATE_KEYS).map((r) => ({
    key: r.key,
    value: redactJsonString(r.value, { maxStringChars: 200 }),
  }))
  return { section: 'kv' as const, total: items.length, items }
}
