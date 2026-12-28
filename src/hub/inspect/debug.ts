// Read-only diagnostic views replacing direct SQL queries on `hub.db`.
// All SQL lives in `src/hub/repos/`; all outputs pass through `redact.ts`.
import { existsSync } from 'node:fs'
import { open, stat, type FileHandle } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import {
  countEffectQueueStates,
  countOutboxQueueStates,
  getAssignmentDebugRecord,
  listCronJobStateDebug,
  listReportsForAssignmentDebug,
  listTicketAssignmentsDebug,
  listTicketDepsDebug,
  listTicketReportsDebug,
  listTicketSubscriptionsDebug,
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
import { listRecentTicketInputs } from '../repos/tickets.ts'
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

export interface DebugJournalResult {
  total: number
  limit: number
  entries: {
    seq: number
    at: number
    kind: string
    triggerId?: string
    ticketId?: string
    assignmentId?: string
    ref?: string
    data: unknown
  }[]
}

export function debugJournal(c: InspectCtx, opts: DebugJournalOptions = {}): DebugJournalResult {
  const limit = clampLimit(opts.limit, 50)
  const { total, entries } = queryJournalDebug(c.db, { ...opts, limit })
  return {
    total,
    limit,
    entries: entries.map((e) => ({
      ...e,
      data: redactValue(e.data, { maxStringChars: 400 }),
    })),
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
  }[]
}

export function debugTriggers(c: InspectCtx, opts: DebugTriggersOptions = {}): DebugTriggersResult {
  const limit = clampLimit(opts.limit, 50)
  const { total, items } = queryTriggersDebug(c.db, { ...opts, limit })
  return {
    total,
    limit,
    items: items.map((row) => {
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
        if (typeof parsed.text === 'string' && parsed.text.trim()) {
          textPreview = redactString(parsed.text.replace(/\s+/g, ' ').trim(), 300)
        }
      } catch {
        // ignore malformed trigger json
      }
      return {
        id: row.id,
        threadId: row.threadId,
        disposition: row.disposition,
        ...(row.reason ? { reason: redactString(row.reason, 200) } : {}),
        receivedAt: row.receivedAt,
        ...(source ? { source } : {}),
        ...(actor ? { actor } : {}),
        ...(addressed ? { addressed } : {}),
        ...(textPreview ? { textPreview } : {}),
        ...(row.decision
          ? {
              decision: {
                ...row.decision,
                ...(row.decision.note ? { note: redactString(row.decision.note, 240) } : {}),
              },
            }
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
    payload: unknown
  }[]
  outbox: {
    id: number
    ticketId?: string
    state: 'pending' | 'retrying' | 'dead'
    attempts: number
    nextAt: number
    overdueMs: number
    lastError?: string
    address: unknown
    bodyPreview: string
  }[]
}

export function debugQueues(c: InspectCtx, opts: DebugQueuesOptions = {}): DebugQueuesResult {
  const queue = opts.queue ?? 'all'
  const state: QueueStateFilter = opts.state ?? 'all'
  const limit = clampLimit(opts.limit, 50)
  const now = c.now()

  const effectCounts = countEffectQueueStates(c.db)
  const outboxCounts = countOutboxQueueStates(c.db)

  const effects =
    queue === 'outbox'
      ? []
      : queryEffectsDebug(c.db, { state, kind: opts.kind, ticketId: opts.ticketId, limit }).map(
          (e) => ({
            id: e.id,
            kind: e.kind,
            state: e.state,
            attempts: e.attempts,
            nextAt: e.nextAt,
            overdueMs: e.state === 'dead' ? 0 : Math.max(0, now - e.nextAt),
            ...(e.lastError ? { lastError: redactString(e.lastError, 400) } : {}),
            payload: redactJsonString(e.payload, { maxStringChars: 300, maxDepth: 4 }),
          }),
        )

  const outbox =
    queue === 'effect'
      ? []
      : queryOutboxDebug(c.db, { state, ticketId: opts.ticketId, limit }).map((m) => ({
          id: m.id,
          ...(m.ticketId ? { ticketId: m.ticketId } : {}),
          state: m.state,
          attempts: m.attempts,
          nextAt: m.nextAt,
          overdueMs: m.state === 'dead' ? 0 : Math.max(0, now - m.nextAt),
          ...(m.lastError ? { lastError: redactString(m.lastError, 400) } : {}),
          address: redactJsonString(m.address, { maxStringChars: 200, maxDepth: 3 }),
          bodyPreview: redactString(m.body, 400),
        }))

  return {
    now,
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

export function debugTicket(c: InspectCtx, ticketId: string, opts: DebugTicketOptions = {}) {
  const t = ticket(c, ticketId)
  if (!t) return null

  const activityLimit = clampLimit(opts.activityLimit, 30, 100)
  const reportLimit = clampLimit(opts.reportLimit, 20, 100)
  const inputLimit = clampLimit(opts.inputLimit, 20, 100)

  const assignments = listTicketAssignmentsDebug(c.db, ticketId, 50).map((a) => {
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

  const reports = listTicketReportsDebug(c.db, ticketId, reportLimit).map((r) => ({
    id: r.id,
    assignmentId: r.assignmentId,
    status: r.status,
    ...(r.origin ? { origin: r.origin } : {}),
    at: r.at,
    data: redactJsonString(r.data, { maxStringChars: 400, maxDepth: 4 }),
  }))

  const inputs = listRecentTicketInputs(c.db, ticketId, inputLimit).map((r) => ({
    id: r.id,
    item: redactJsonString(r.item, { maxStringChars: 300, maxDepth: 3 }),
  }))

  const activities = listRecentTicketActivities(c.db, ticketId, activityLimit).map((a) => ({
    ...a,
    text: redactString(a.text, 300),
    ...(a.meta ? { meta: redactValue(a.meta, { maxStringChars: 200 }) } : {}),
  }))

  const subscriptions = listTicketSubscriptionsDebug(c.db, ticketId)
  const deps = listTicketDepsDebug(c.db, { ticketId, limit: 50 })
  const queues = debugQueues(c, { ticketId, state: 'all', limit: 20 })

  return {
    ticket: redactValue(t, { maxStringChars: 400 }) as typeof t,
    why: redactValue(why(c, ticketId), { maxStringChars: 400 }),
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

  const endedJournal = getLatestAssignmentEndedJournal(c.db, assignmentId)
  const archive =
    typeof endedJournal?.data?.archive === 'string' ? endedJournal.data.archive : undefined
  const archiveFiles =
    archive && existsSync(archive)
      ? DEBUG_ARCHIVE_FILES.filter((f) => existsSync(join(archive, f)))
      : []

  const reports = listReportsForAssignmentDebug(c.db, assignmentId, 20).map((r) => ({
    id: r.id,
    status: r.status,
    ...(r.origin ? { origin: r.origin } : {}),
    at: r.at,
    data: redactJsonString(r.data, { maxStringChars: 500, maxDepth: 4 }),
  }))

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
      ...(rec.endedReason ? { endedReason: rec.endedReason } : {}),
      ...(rec.failure ? { failure: redactString(rec.failure, 500) } : {}),
      createdAt: rec.createdAt,
      promptPreview: redactString(rec.prompt, 500),
      contextCount: (() => {
        try {
          const parsed = JSON.parse(rec.context) as unknown
          return Array.isArray(parsed) ? parsed.length : 0
        } catch {
          return 0
        }
      })(),
    },
    ...(endedJournal
      ? {
          ended: {
            seq: endedJournal.seq,
            at: endedJournal.at,
            data: redactValue(endedJournal.data, { maxStringChars: 400 }),
          },
        }
      : {}),
    archiveFiles,
    reports,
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
