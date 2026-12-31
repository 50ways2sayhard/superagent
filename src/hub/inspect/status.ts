// `status`: what needs a person right now (§17.4). Exit codes follow §12 L5: 0 healthy,
// 2 a component is failing. Tickets waiting on a person are listed but are not failures.
import { paused } from '../services/pause.ts'
import {
  listRunningLiveAssignmentsLastActive,
  listUnplacedLiveAssignments,
} from '../repos/assignments.ts'
import { listDeadEffects, listDeadOutbox } from '../repos/effects.ts'
import { getStatesByKeys } from '../repos/kv.ts'
import {
  listArchivedTicketIds,
  listFirstTicketInputSummaries,
  listLiveTicketPhaseRows,
  listTicketShortNamesByIds,
} from '../repos/tickets.ts'
import { phasesOf } from '../store/ticket-phase.ts'
import { DEFAULT_TIMING } from '../../config/defaults.ts'
import type { InspectCtx } from './index.ts'
import { fallbackTitle } from './views.ts'

export interface StatusItem {
  kind:
    | 'hub_paused'
    | 'effect_gave_up'
    | 'outbox_gave_up'
    | 'assignment_silent'
    | 'assignment_unplaced'
    | 'ticket_needs_person'
  id?: number
  by?: string
  reason?: string
  ticketId?: string
  title?: string
  assignmentId?: string
  phase?: string
  effect?: string
  error?: string
  silentMs?: number
  reasons?: string[]
}

export interface StatusView {
  code: 0 | 2
  items: StatusItem[]
}

const COMPONENT_ERRORS = new Set<StatusItem['kind']>([
  'effect_gave_up',
  'outbox_gave_up',
  'assignment_silent',
])

export function status(c: InspectCtx): StatusView {
  const items: StatusItem[] = []
  const { silentAfterMs } = c.timing ?? DEFAULT_TIMING
  // Deliberate, so not a failure; but nothing moves until someone resumes.
  const p = paused(c.db)
  if (p) items.push({ kind: 'hub_paused', by: p.by, ...(p.reason ? { reason: p.reason } : {}) })

  // Gave-up effects/messages whose ticket was archived are deliberately closed history,
  // not live errors: nothing will move them and the person already filed the ticket away,
  // so they are not reported (they can still be seen in the journal). Errors on ended or
  // open tickets stay visible — an undelivered reply is real information the person missed.
  // Items without a ticket stay actionable via dismiss.
  const deadEffects = listDeadEffects(c.db).map((effect) => ({
    effect,
    ticketId: JSON.parse(effect.payload).ticketId as string | undefined,
  }))
  const deadOutbox = listDeadOutbox(c.db)
  const deadTicketIds: string[] = []
  for (const { ticketId } of deadEffects) {
    if (ticketId) deadTicketIds.push(ticketId)
  }
  for (const m of deadOutbox) {
    if (m.ticketId) deadTicketIds.push(m.ticketId)
  }
  const archivedTicketIds = listArchivedTicketIds(c.db, deadTicketIds)

  for (const { effect: e, ticketId } of deadEffects) {
    if (ticketId && archivedTicketIds.has(ticketId)) continue
    items.push({
      kind: 'effect_gave_up',
      id: e.id,
      effect: e.kind,
      error: e.lastError,
      ...(ticketId ? { ticketId } : {}),
    })
  }

  for (const m of deadOutbox) {
    if (m.ticketId && archivedTicketIds.has(m.ticketId)) continue
    items.push({
      kind: 'outbox_gave_up',
      id: m.id,
      ...(m.ticketId ? { ticketId: m.ticketId } : {}),
      error: m.lastError,
    })
  }

  const running = listRunningLiveAssignmentsLastActive(c.db)
  for (const a of running) {
    const silentMs = c.now() - a.lastAt
    if (silentMs >= silentAfterMs)
      items.push({ kind: 'assignment_silent', ticketId: a.ticketId, assignmentId: a.id, silentMs })
  }

  // No Profile may take it (§8.4): someone has to change workers.yaml or the Ticket's data class.
  const unplaced = listUnplacedLiveAssignments(c.db)
  for (const a of unplaced) {
    if (!a.waiting) continue
    const rejected = JSON.parse(a.waiting).rejected as { profileId: string; reason: string }[]
    items.push({
      kind: 'assignment_unplaced',
      ticketId: a.ticketId,
      assignmentId: a.id,
      reasons: [...new Set(rejected.map((r) => `${r.profileId}:${r.reason}`))],
    })
  }

  const liveTickets = listLiveTicketPhaseRows(c.db)
  const openShortNames = new Map<string, string>()
  for (const t of liveTickets) {
    openShortNames.set(t.id, t.shortName)
  }
  const phases = phasesOf({ db: c.db, now: c.now }, liveTickets)
  for (const t of liveTickets) {
    const phase = phases.get(t.id)!
    if (phase.startsWith('person/'))
      items.push({ kind: 'ticket_needs_person', ticketId: t.id, phase })
  }

  const itemTicketIds = [
    ...new Set(items.map((i) => i.ticketId).filter((id): id is string => Boolean(id))),
  ]
  if (itemTicketIds.length > 0) {
    const titleStates = getStatesByKeys(
      c.db,
      itemTicketIds.map((id) => `ticket_title:${id}`),
    )
    const titles = new Map<string, string>()
    for (const id of itemTicketIds) {
      const value = titleStates.get(`ticket_title:${id}`)
      if (value !== undefined) titles.set(id, value)
    }

    const missingTitleIds = itemTicketIds.filter((id) => !titles.has(id))
    let extraShortNames = new Map<string, string>()
    let firstInputs = new Map<string, { title: string | null; text: string | null }>()
    if (missingTitleIds.length > 0) {
      const missingShortNameIds = missingTitleIds.filter((id) => !openShortNames.has(id))
      if (missingShortNameIds.length > 0) {
        extraShortNames = listTicketShortNamesByIds(c.db, missingShortNameIds)
      }
      if (missingTitleIds.some((id) => openShortNames.has(id) || extraShortNames.has(id))) {
        firstInputs = listFirstTicketInputSummaries(c.db, missingTitleIds)
      }
    }

    for (const item of items) {
      if (!item.ticketId) continue
      let title: string | undefined
      if (titles.has(item.ticketId)) {
        title = titles.get(item.ticketId) || undefined
      } else {
        const shortName = openShortNames.get(item.ticketId) ?? extraShortNames.get(item.ticketId)
        if (shortName !== undefined) {
          const firstInput = firstInputs.get(item.ticketId)
          title =
            fallbackTitle(firstInput?.title ?? firstInput?.text ?? '', shortName, item.ticketId) ||
            undefined
        }
      }
      if (title) item.title = title
    }
  }

  return { code: items.some((i) => COMPONENT_ERRORS.has(i.kind)) ? 2 : 0, items }
}
