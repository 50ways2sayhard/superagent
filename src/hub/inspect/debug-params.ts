// Stateless query parameter parsers shared between HTTP diagnostics routes (`src/api/routes/diagnostics.ts`)
// and the offline read-only diagnostic client (`src/server/offline-debug.ts`).
import {
  DEBUG_ARCHIVE_FILES,
  DEBUG_STATE_SECTIONS,
  type DebugArchiveFileName,
  type DebugArchiveOptions,
  type DebugJournalOptions,
  type DebugQueuesOptions,
  type DebugStateOptions,
  type DebugStateSection,
  type DebugTicketOptions,
  type DebugTriggersOptions,
} from './debug.ts'

export type DebugParamInput = Record<string, unknown> | null | undefined

export type DebugParamParseResult<T> = { ok: true; value: T } | { ok: false; error: string }

export type DebugQueueName = 'effect' | 'outbox' | 'all'
export type DebugQueueState = 'pending' | 'retrying' | 'dead' | 'all'
export type DebugBundleScope = 'hub' | 'ticket' | 'plan'
export type DebugBundleFormat = 'json' | 'markdown'

export interface ParsedDebugQueuesParams extends DebugQueuesOptions {
  queue: DebugQueueName
  state: DebugQueueState
}

export interface ParsedDebugTicketParams {
  ticketId: string
  opts: DebugTicketOptions
}

export interface ParsedDebugAssignmentParams {
  assignmentId: string
}

export interface ParsedDebugArchiveParams {
  assignmentId: string
  opts: DebugArchiveOptions
}

export interface ParsedDebugBundleParams {
  scope: DebugBundleScope
  ref?: string
  sinceMs?: number
  format: DebugBundleFormat
}

export function parseOptionalInt(raw: unknown): number | undefined {
  if (raw === undefined || raw === null || raw === '') return undefined
  const n = Number(raw)
  return Number.isFinite(n) ? Math.floor(n) : undefined
}

export function requireNonEmpty(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined
  const t = raw.trim()
  return t || undefined
}

export function parseDebugJournalParams(
  raw?: DebugParamInput,
): DebugParamParseResult<DebugJournalOptions> {
  const b = raw ?? {}
  const kind = requireNonEmpty(b.kind)
  const kindPrefix = requireNonEmpty(b.kindPrefix)
  const ticketId = requireNonEmpty(b.ticketId)
  const triggerId = requireNonEmpty(b.triggerId)
  const assignmentId = requireNonEmpty(b.assignmentId)
  const sinceMs = parseOptionalInt(b.sinceMs ?? b.since)
  const untilMs = parseOptionalInt(b.untilMs ?? b.until)
  const afterSeq = parseOptionalInt(b.afterSeq ?? b.after)
  const limit = parseOptionalInt(b.limit)
  return {
    ok: true,
    value: {
      ...(kind ? { kind } : {}),
      ...(kindPrefix ? { kindPrefix } : {}),
      ...(ticketId ? { ticketId } : {}),
      ...(triggerId ? { triggerId } : {}),
      ...(assignmentId ? { assignmentId } : {}),
      ...(sinceMs !== undefined ? { sinceMs } : {}),
      ...(untilMs !== undefined ? { untilMs } : {}),
      ...(afterSeq !== undefined ? { afterSeq } : {}),
      ...(limit !== undefined ? { limit } : {}),
    },
  }
}

export function parseDebugTriggersParams(
  raw?: DebugParamInput,
): DebugParamParseResult<DebugTriggersOptions> {
  const b = raw ?? {}
  const disposition = requireNonEmpty(b.disposition)
  const source = requireNonEmpty(b.source)
  const threadId = requireNonEmpty(b.threadId)
  const sinceMs = parseOptionalInt(b.sinceMs ?? b.since)
  const untilMs = parseOptionalInt(b.untilMs ?? b.until)
  const limit = parseOptionalInt(b.limit)
  return {
    ok: true,
    value: {
      ...(disposition ? { disposition } : {}),
      ...(source ? { source } : {}),
      ...(threadId ? { threadId } : {}),
      ...(sinceMs !== undefined ? { sinceMs } : {}),
      ...(untilMs !== undefined ? { untilMs } : {}),
      ...(limit !== undefined ? { limit } : {}),
    },
  }
}

export function parseDebugQueuesParams(
  raw?: DebugParamInput,
): DebugParamParseResult<ParsedDebugQueuesParams> {
  const b = raw ?? {}
  const rawQueue = requireNonEmpty(b.queue) ?? 'all'
  if (rawQueue !== 'effect' && rawQueue !== 'outbox' && rawQueue !== 'all') {
    return { ok: false, error: 'queue must be one of: effect, outbox, all' }
  }
  const rawState = requireNonEmpty(b.state) ?? 'all'
  if (
    rawState !== 'pending' &&
    rawState !== 'retrying' &&
    rawState !== 'dead' &&
    rawState !== 'all'
  ) {
    return { ok: false, error: 'state must be one of: pending, retrying, dead, all' }
  }
  const kind = requireNonEmpty(b.kind)
  const ticketId = requireNonEmpty(b.ticketId)
  const limit = parseOptionalInt(b.limit)
  return {
    ok: true,
    value: {
      queue: rawQueue,
      state: rawState,
      ...(kind ? { kind } : {}),
      ...(ticketId ? { ticketId } : {}),
      ...(limit !== undefined ? { limit } : {}),
    },
  }
}

export function parseDebugTicketParams(
  raw?: DebugParamInput,
): DebugParamParseResult<ParsedDebugTicketParams> {
  const b = raw ?? {}
  const ticketId = requireNonEmpty(b.ticketId ?? b.id)
  if (!ticketId) return { ok: false, error: 'ticketId is required' }
  const activityLimit = parseOptionalInt(b.activityLimit)
  const reportLimit = parseOptionalInt(b.reportLimit)
  const inputLimit = parseOptionalInt(b.inputLimit)
  return {
    ok: true,
    value: {
      ticketId,
      opts: {
        ...(activityLimit !== undefined ? { activityLimit } : {}),
        ...(reportLimit !== undefined ? { reportLimit } : {}),
        ...(inputLimit !== undefined ? { inputLimit } : {}),
      },
    },
  }
}

export function parseDebugAssignmentParams(
  raw?: DebugParamInput,
): DebugParamParseResult<ParsedDebugAssignmentParams> {
  const b = raw ?? {}
  const assignmentId = requireNonEmpty(b.assignmentId ?? b.id)
  if (!assignmentId) return { ok: false, error: 'assignmentId is required' }
  return { ok: true, value: { assignmentId } }
}

export function parseDebugArchiveParams(
  raw?: DebugParamInput,
): DebugParamParseResult<ParsedDebugArchiveParams> {
  const b = raw ?? {}
  const assignmentId = requireNonEmpty(b.assignmentId ?? b.id)
  if (!assignmentId) return { ok: false, error: 'assignmentId is required' }
  const file = (requireNonEmpty(b.file) ?? 'stderr.log') as DebugArchiveFileName
  if (!DEBUG_ARCHIVE_FILES.includes(file)) {
    return { ok: false, error: `file must be one of: ${DEBUG_ARCHIVE_FILES.join(', ')}` }
  }
  const tailLines = parseOptionalInt(b.tailLines ?? b.tail)
  const offset = parseOptionalInt(b.offset)
  const limitBytes = parseOptionalInt(b.limitBytes)
  return {
    ok: true,
    value: {
      assignmentId,
      opts: {
        file,
        ...(tailLines !== undefined ? { tailLines } : {}),
        ...(offset !== undefined ? { offset } : {}),
        ...(limitBytes !== undefined ? { limitBytes } : {}),
      },
    },
  }
}

export function parseDebugStateParams(
  raw?: DebugParamInput,
): DebugParamParseResult<DebugStateOptions> {
  const b = raw ?? {}
  const section = requireNonEmpty(b.section) as DebugStateSection | undefined
  if (!section || !DEBUG_STATE_SECTIONS.includes(section)) {
    return { ok: false, error: `section must be one of: ${DEBUG_STATE_SECTIONS.join(', ')}` }
  }
  const status = requireNonEmpty(b.status)
  const limit = parseOptionalInt(b.limit)
  return {
    ok: true,
    value: {
      section,
      ...(status ? { status } : {}),
      ...(limit !== undefined ? { limit } : {}),
    },
  }
}

export function parseDebugBundleParams(
  raw?: DebugParamInput,
): DebugParamParseResult<ParsedDebugBundleParams> {
  const b = raw ?? {}
  const rawScope = requireNonEmpty(b.scope)
  const ref = requireNonEmpty(b.ref ?? b.ticketId)
  const scope = (rawScope ?? (ref ? 'ticket' : 'hub')) as DebugBundleScope
  if (scope !== 'hub' && scope !== 'ticket' && scope !== 'plan') {
    return { ok: false, error: 'scope must be one of: hub, ticket, plan' }
  }
  const format = (requireNonEmpty(b.format) ?? 'json') as DebugBundleFormat
  if (format !== 'json' && format !== 'markdown') {
    return { ok: false, error: 'format must be one of: json, markdown' }
  }
  const sinceMs = parseOptionalInt(b.sinceMs ?? b.since)
  return {
    ok: true,
    value: {
      scope,
      ...(ref ? { ref } : {}),
      ...(sinceMs !== undefined ? { sinceMs } : {}),
      format,
    },
  }
}
