// Ticket dependency DAG & backlog scheduling (E9): tracks `ticket_dep`, validates acyclicity,
// defers start when dependencies are unmet or ticket is in backlog, and atomically unlocks
// downstream tickets when upstream tickets end or archive.
import { randomUUID } from 'node:crypto'
import type { ContextItem } from '../../protocol/assignment.ts'
import { getLatestAssignmentSummary, insertAssignmentWithDepth } from '../repos/assignments.ts'
import { hasPendingRoleCardEffect, insertEffect } from '../repos/effects.ts'
import {
  deleteState,
  deleteStates,
  getStateJson,
  hasState,
  setState,
  setStateJson,
} from '../repos/kv.ts'
import {
  detectTicketDependencyCycle,
  getTicketLifecycle,
  getTicketPlacementRaw,
  isTicketLive,
  replaceTicketDependencies,
  ticketExists,
} from '../repos/tickets.ts'
import { tx, type Db } from '../store/db.ts'
import {
  getBlockedTickets,
  getTicketDependencies,
  getUnmetDependencies,
  hasUnmetDependencies,
  isTicketBacklog,
} from '../store/ticket-phase.ts'
import type { Ctx } from './context.ts'
import { journal } from '../store/journal.ts'

export {
  getBlockedTickets,
  getTicketDependencies,
  getUnmetDependencies,
  hasUnmetDependencies,
  isTicketBacklog,
}

export type DeferredStartSpec =
  | { mode: 'role'; role: string }
  | { mode: 'assignment'; prompt: string; context: ContextItem[]; depth: number }

const backlogKey = (ticketId: string) => `ticket_backlog:${ticketId}`
const deferredStartKey = (ticketId: string) => `ticket_deferred_start:${ticketId}`

export function setTicketBacklog(db: Db, ticketId: string, backlog: boolean): void {
  if (backlog) {
    setState(db, backlogKey(ticketId), '1')
  } else {
    deleteState(db, backlogKey(ticketId))
  }
}

export function saveDeferredStart(db: Db, ticketId: string, spec: DeferredStartSpec): void {
  setStateJson(db, deferredStartKey(ticketId), spec)
}

export function clearDeferredStart(db: Db, ticketId: string): void {
  deleteStates(db, [deferredStartKey(ticketId), backlogKey(ticketId)])
}

/**
 * Returns true if setting `ticketId`'s dependencies to `candidateDependsOn` would create a cycle
 * (including a direct self-dependency).
 */
export function detectCycle(db: Db, ticketId: string, candidateDependsOn: string[]): boolean {
  return detectTicketDependencyCycle(db, ticketId, candidateDependsOn)
}

/**
 * Starts a ticket whose initial execution was deferred (due to `backlog` or unmet `dependsOn`)
 * once it is live, not in backlog, and all dependencies are ended/archived.
 * Caller is responsible for calling `notePhase(c, ticketId)` after this returns `true`.
 */
export function tryStartDeferredTicket(
  c: Ctx,
  ticketId: string,
  reason: 'unblocked' | 'started_from_backlog' | 'deps_updated' | 'reconciled',
): boolean {
  if (!isTicketLive(c.db, ticketId)) return false
  if (isTicketBacklog(c.db, ticketId)) return false
  if (hasUnmetDependencies(c.db, ticketId)) return false

  const spec = getStateJson<DeferredStartSpec>(c.db, deferredStartKey(ticketId))
  if (!spec) return false

  const alreadyStarted =
    Boolean(getLatestAssignmentSummary(c.db, ticketId)) ||
    hasPendingRoleCardEffect(c.db, ticketId) ||
    hasState(c.db, `role_session_active:${ticketId}`) ||
    hasState(c.db, `role_final_report:${ticketId}`) ||
    hasState(c.db, `role_session_failed:${ticketId}`)
  if (alreadyStarted) {
    clearDeferredStart(c.db, ticketId)
    return false
  }

  clearDeferredStart(c.db, ticketId)
  const now = c.now()
  if (spec.mode === 'role') {
    deleteStates(c.db, [`role_session_failed:${ticketId}`, `ticket_stopped:${ticketId}`])
    insertEffect(c.db, 'role_card', { kind: 'dispatch', ticketId, role: spec.role }, now)
    journal(c, 'role.dispatched', { ticketId }, { role: spec.role, kind: 'dispatch' })
  } else {
    const assignmentId = `A-${randomUUID().slice(0, 8)}`
    insertAssignmentWithDepth(c.db, {
      id: assignmentId,
      ticketId,
      role: 'work',
      prompt: spec.prompt,
      context: spec.context ?? [],
      attempt: 1,
      createdAt: now,
      depth: spec.depth ?? 0,
    })
    insertEffect(c.db, 'launch', { assignmentId }, now)
    journal(
      c,
      'assignment.created',
      { ticketId, assignmentId },
      { cause: reason, attempt: 1, role: 'work' },
    )
  }
  return true
}

/**
 * Called in the same transaction when `completedTicketId` transitions to `ended` or `archived`.
 * Unlocks any downstream tickets whose dependencies are now all satisfied and not in backlog.
 * Returns the IDs of unlocked downstream tickets so the caller can invoke `notePhase` on each.
 */
export function unlockDependentTickets(c: Ctx, completedTicketId: string): string[] {
  const dependents = getBlockedTickets(c.db, completedTicketId)
  const unlocked: string[] = []
  for (const ticketId of dependents) {
    if (tryStartDeferredTicket(c, ticketId, 'unblocked')) {
      journal(c, 'ticket.unblocked', { ticketId }, { byTicket: completedTicketId })
      unlocked.push(ticketId)
    }
  }
  return unlocked
}

export function setTicketDependencies(
  c: Ctx,
  ticketId: string,
  rawDependsOn: string[],
  by: { login: string; admin: boolean },
): { ok: true; unlocked: boolean } | { ok: false; status: number; error: string } {
  return tx(c.db, () => {
    if (!ticketExists(c.db, ticketId))
      return { ok: false, status: 404, error: `no such ticket ${ticketId}` }
    const placement = getTicketPlacementRaw<{ initiator?: string }>(c.db, ticketId)
    if (!by.admin && placement?.initiator !== by.login) {
      return {
        ok: false,
        status: 403,
        error: 'only the person who asked or an admin can update dependencies',
      }
    }
    const dependsOn = [...new Set(rawDependsOn.map((d) => String(d).trim()).filter(Boolean))]
    if (dependsOn.includes(ticketId)) {
      return { ok: false, status: 400, error: 'a ticket cannot depend on itself' }
    }
    for (const depId of dependsOn) {
      if (!ticketExists(c.db, depId)) {
        return { ok: false, status: 400, error: `unknown dependency ticket ${depId}` }
      }
      if (!by.admin) {
        const depPlacement = getTicketPlacementRaw<{ initiator?: string }>(c.db, depId)
        if (depPlacement?.initiator !== by.login) {
          return { ok: false, status: 400, error: `unknown dependency ticket ${depId}` }
        }
      }
    }
    if (detectCycle(c.db, ticketId, dependsOn)) {
      return { ok: false, status: 400, error: 'circular dependency detected' }
    }

    replaceTicketDependencies(c.db, ticketId, dependsOn, c.now())
    journal(c, 'ticket.deps_updated', { ticketId }, { by: by.login, dependsOn })
    const unlocked = tryStartDeferredTicket(c, ticketId, 'deps_updated')
    if (unlocked) {
      journal(c, 'ticket.unblocked', { ticketId }, { reason: 'deps_updated' })
    }
    return { ok: true, unlocked }
  })
}

export function startBacklogTicket(
  c: Ctx,
  ticketId: string,
  by: { login: string; admin: boolean },
): { ok: true; started: boolean } | { ok: false; status: number; error: string } {
  return tx(c.db, () => {
    const row = getTicketLifecycle(c.db, ticketId)
    if (!row) return { ok: false, status: 404, error: `no such ticket ${ticketId}` }
    const placement = getTicketPlacementRaw<{ initiator?: string }>(c.db, ticketId)
    if (!by.admin && placement?.initiator !== by.login) {
      return {
        ok: false,
        status: 403,
        error: 'only the person who asked or an admin can start this ticket',
      }
    }
    if (row.ended || row.archived) {
      return { ok: false, status: 409, error: 'cannot start an ended or archived ticket' }
    }
    setTicketBacklog(c.db, ticketId, false)
    journal(c, 'ticket.started_from_backlog', { ticketId }, { by: by.login })
    const started = tryStartDeferredTicket(c, ticketId, 'started_from_backlog')
    return { ok: true, started }
  })
}
