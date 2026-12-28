// Silent stalled-ticket detector: tracks repeated normalized errors and silent running windows,
// persists `ticket_stalled:<ticketId>` for L0 Brief / State Delta visibility without interrupting
// humans via popups, and clears automatically once progress resumes.
import {
  getAssignmentLastActivityAt,
  getAssignmentLastReportAt,
  listRunningAssignments,
} from '../repos/assignments.ts'
import { deleteState, getStateJson, hasState, setStateJson } from '../repos/kv.ts'
import { tx } from '../store/db.ts'
import { journal } from '../store/journal.ts'
import { liveTicket, type Ctx } from './context.ts'

export const TICKET_STALLED_PREFIX = 'ticket_stalled:'
const TICKET_STALL_TRACK_PREFIX = 'ticket_stall_track:'

export interface TicketStallInfo {
  reason: 'repeated_error' | 'no_progress'
  since: number
  count?: number
  silentMs?: number
  detail?: string
}

interface TicketStallTrack {
  lastErrorSig: string
  repeatCount: number
  updatedAt: number
}

export function ticketStalledKey(ticketId: string): string {
  return `${TICKET_STALLED_PREFIX}${ticketId}`
}

export function ticketStallTrackKey(ticketId: string): string {
  return `${TICKET_STALL_TRACK_PREFIX}${ticketId}`
}

export function normalizeErrorSignature(message: string): string {
  return String(message ?? '')
    .toLowerCase()
    .replace(/\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/g, '#')
    .replace(/\b0x[0-9a-f]+\b/g, '#')
    .replace(/\b\d{4}-\d{2}-\d{2}[t ]\d{2}:\d{2}:\d{2}(?:\.\d+)?z?\b/g, '#')
    .replace(/\d+/g, '#')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 120)
}

export function recordTicketErrorForStall(c: Ctx, ticketId: string, errorMessage: string): boolean {
  const threshold = c.timing.stallRepeatErrorCount ?? 0
  if (threshold <= 0 || !liveTicket(c, ticketId)) return false
  const sig = normalizeErrorSignature(errorMessage)
  if (!sig) return false
  const trackKey = ticketStallTrackKey(ticketId)
  const prev = getStateJson<TicketStallTrack>(c.db, trackKey)
  const repeatCount = prev && prev.lastErrorSig === sig ? prev.repeatCount + 1 : 1
  const now = c.now()
  setStateJson(c.db, trackKey, {
    lastErrorSig: sig,
    repeatCount,
    updatedAt: now,
  } satisfies TicketStallTrack)
  if (repeatCount < threshold) return false
  const stalledKey = ticketStalledKey(ticketId)
  const existing = getStateJson<TicketStallInfo>(c.db, stalledKey)
  setStateJson(c.db, stalledKey, {
    reason: 'repeated_error',
    since: existing?.since ?? now,
    count: repeatCount,
    detail: sig.slice(0, 80),
  } satisfies TicketStallInfo)
  journal(c, 'ticket.stalled', { ticketId }, { reason: 'repeated_error', count: repeatCount })
  return true
}

export function clearTicketStalled(c: Pick<Ctx, 'db' | 'now' | 'log'>, ticketId: string): boolean {
  deleteState(c.db, ticketStallTrackKey(ticketId))
  const stalledKey = ticketStalledKey(ticketId)
  if (!hasState(c.db, stalledKey)) return false
  deleteState(c.db, stalledKey)
  journal(c, 'ticket.unstalled', { ticketId }, {})
  return true
}

export function sweepStalledTickets(c: Ctx): number {
  const silentAfterMs = c.timing.silentAfterMs ?? 0
  if (silentAfterMs <= 0) return 0
  const running = listRunningAssignments(c.db)
  let marked = 0
  for (const a of running) {
    if (!liveTicket(c, a.ticketId)) continue
    const stalledKey = ticketStalledKey(a.ticketId)
    if (hasState(c.db, stalledKey)) continue
    const lastActivityAt = getAssignmentLastActivityAt(c.db, a.id) ?? 0
    const lastReportAt = getAssignmentLastReportAt(c.db, a.id) ?? 0
    const lastProgressAt = Math.max(a.createdAt ?? 0, lastActivityAt, lastReportAt)
    const now = c.now()
    const silentMs = now - lastProgressAt
    if (silentMs < silentAfterMs) continue
    tx(c.db, () => {
      if (hasState(c.db, stalledKey)) return
      setStateJson(c.db, stalledKey, {
        reason: 'no_progress',
        since: now,
        silentMs,
      } satisfies TicketStallInfo)
      journal(
        c,
        'ticket.stalled',
        { ticketId: a.ticketId, assignmentId: a.id },
        { reason: 'no_progress', silentMs },
      )
      marked += 1
    })
  }
  return marked
}
