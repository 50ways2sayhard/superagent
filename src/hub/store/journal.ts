// §17.2: append-only journal of every state change and side-effect attempt. Written inside the
// same transaction as the change it describes. Ids and reasons only — never message text.
import type { Db } from './db.ts'
import { insertJournalEntry } from '../repos/journal.ts'

export interface JournalRefs {
  triggerId?: string | null
  ticketId?: string | null
  assignmentId?: string | null
  ref?: string | number | null
}

export interface JournalCtx {
  db: Db
  now: () => number
  log?: (entry: Record<string, unknown>) => void
  notifyChange?: (ev: {
    kind: string
    ticketId?: string
    planId?: number
    proposalId?: string
    questionId?: string
    to?: string
  }) => void
}

export function journal(
  c: JournalCtx,
  kind: string,
  refs: JournalRefs,
  data: Record<string, unknown> = {},
) {
  const at = c.now()
  insertJournalEntry(c.db, { at, kind, ...refs, data })
  c.log?.({ at, kind, ...stripNull(refs), ...data })
  c.notifyChange?.({ kind, ...(refs.ticketId ? { ticketId: refs.ticketId } : {}) })
}

function stripNull(refs: JournalRefs): Record<string, unknown> {
  return Object.fromEntries(Object.entries(refs).filter(([, v]) => v != null))
}
