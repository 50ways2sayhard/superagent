// `why`: explain what became of one incoming event (§17.4).
import { getLatestEvalFailureError } from '../repos/effects.ts'
import {
  findLatestFilteredTriggerJournal,
  getTicketCreatedTriggerId,
  listFannedOutTicketIds,
} from '../repos/journal.ts'
import {
  findTriggerByIdOrUrl,
  getLatestDecisionForTrigger,
  getTriggerSummary,
} from '../repos/triggers.ts'
import type { InspectCtx } from './index.ts'

export type WhyOutcome =
  | 'filtered'
  | 'not_admitted'
  | 'queued'
  | 'eval_failed'
  | 'accepted'
  | 'attached'
  | 'handled_direct'
  | 'ignored'
  | 'stopped'
  | 'fanned_out'
  | 'unknown'

export interface WhyView {
  ref: string
  outcome: WhyOutcome
  triggerId?: string
  // A stable code: out_of_scope / self / unhandled / no_rule / not_addressed / not_allowlisted /
  // awaiting_eval / main_session / followup.
  reason?: string
  detail?: string
  note?: string
  ticketId?: string
  ticketIds?: string[]
}

// ref: a Trigger id, the event's link (e.g. a GitHub comment URL), or a Ticket id (resolves to
// the trigger that created it).
export function why(c: InspectCtx, ref: string): WhyView {
  const row = findTriggerByIdOrUrl(c.db, ref)
  if (row) return fromTrigger(c, ref, row)

  const filtered = findLatestFilteredTriggerJournal(c.db, ref)
  if (filtered) {
    return {
      ref,
      outcome: 'filtered',
      ...(filtered.triggerId ? { triggerId: filtered.triggerId } : {}),
      reason: filtered.data.reason,
      ...(filtered.data.detail ? { detail: filtered.data.detail } : {}),
    }
  }
  // A ticket id resolves to the trigger that created it.
  const createdTriggerId = getTicketCreatedTriggerId(c.db, ref)
  if (createdTriggerId) {
    const origin = getTriggerSummary(c.db, createdTriggerId)
    if (origin) return fromTrigger(c, ref, origin)
  }
  return { ref, outcome: 'unknown' }
}

function fromTrigger(
  c: InspectCtx,
  ref: string,
  row: { id: string; disposition: string; reason: string | null },
): WhyView {
  const base = { ref, triggerId: row.id }
  switch (row.disposition) {
    case 'not_admitted':
      return { ...base, outcome: 'not_admitted', reason: row.reason ?? undefined }
    case 'eval_failed': {
      const detail = getLatestEvalFailureError(c.db, row.id)
      return {
        ...base,
        outcome: 'eval_failed',
        reason: row.reason ?? 'eval_failed',
        ...(detail ? { detail } : {}),
      }
    }
    case 'queued': {
      const detail = getLatestEvalFailureError(c.db, row.id)
      if (detail) return { ...base, outcome: 'eval_failed', reason: 'eval_failed', detail }
      return { ...base, outcome: 'queued', reason: 'awaiting_eval' }
    }
    case 'handled_direct': {
      const d = getLatestDecisionForTrigger(c.db, row.id)
      return {
        ...base,
        outcome: 'handled_direct',
        reason: 'control_plane',
        ...(d?.note ? { note: d.note } : {}),
      }
    }
    case 'fanned_out': {
      return {
        ...base,
        outcome: 'fanned_out',
        reason: 'followup',
        ticketIds: listFannedOutTicketIds(c.db, row.id),
      }
    }
  }
  const d = getLatestDecisionForTrigger(c.db, row.id)
  if (d?.decision === 'accept')
    return { ...base, outcome: 'accepted', ticketId: d.ticketId ?? undefined }
  if (d?.decision === 'attach')
    return { ...base, outcome: 'attached', ticketId: d.ticketId ?? undefined }
  if (d?.decision === 'direct') {
    return {
      ...base,
      outcome: 'handled_direct',
      reason: 'control_plane',
      ...(d.note ? { note: d.note } : {}),
    }
  }
  return {
    ...base,
    outcome: d?.decision === 'stop' ? 'stopped' : 'ignored',
    reason: 'main_session',
    ...(d?.note ? { note: d.note } : {}),
  }
}
