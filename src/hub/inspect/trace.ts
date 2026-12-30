// `trace`: the journal timeline of one Ticket, or of one event that never became a Ticket (§17.4).
import {
  getLatestAssignmentEndedJournal,
  getLatestAssignmentStartedJournal,
  listJournalByTrigger,
  listTicketTimelineJournal,
} from '../repos/journal.ts'
import { ticketExists } from '../repos/tickets.ts'
import type { InspectCtx } from './index.ts'
import { why } from './why.ts'

export interface TraceEntry {
  seq: number
  at: number
  kind: string
  triggerId?: string
  ticketId?: string
  assignmentId?: string
  ref?: string
  data: Record<string, any>
}

export interface TraceView {
  ref: string
  ticketId?: string
  triggerId?: string
  entries: TraceEntry[]
}

// ref: a Ticket id, a Trigger id, or the event's link.
export function trace(c: InspectCtx, ref: string, opts?: { sinceSeq?: number }): TraceView {
  if (ticketExists(c.db, ref)) {
    return { ref, ticketId: ref, entries: listTicketTimelineJournal(c.db, ref, opts) }
  }

  const w = why(c, ref)
  if (w.ticketId)
    return {
      ref,
      ticketId: w.ticketId,
      triggerId: w.triggerId,
      entries: listTicketTimelineJournal(c.db, w.ticketId, opts),
    }
  if (!w.triggerId) return { ref, entries: [] }
  return { ref, triggerId: w.triggerId, entries: listJournalByTrigger(c.db, w.triggerId, opts) }
}

// The journal entry that closed one Assignment (or started it when still running), carrying its archive path (§17.3).
export function runEnded(c: InspectCtx, assignmentId: string): TraceEntry | null {
  return (
    getLatestAssignmentEndedJournal(c.db, assignmentId) ??
    getLatestAssignmentStartedJournal(c.db, assignmentId)
  )
}
