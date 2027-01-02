// Intake (§5): translate, dedup, fan out to subscribed Tickets, Gate the rest into Eval.
import type { SourceEvent } from '../../domain/source.ts'
import type { Trigger } from '../../domain/trigger.ts'
import {
  isHighRiskPermissionOverride,
  isReadOnlyTicket,
  parsePermissionMode,
  parseSandboxPolicy,
  parseThinkingLevel,
  type ContextItem,
} from '../../protocol/assignment.ts'
import {
  appendConversation,
  conversationImages,
  planConversationScope,
  planIdForTicket,
} from '../store/conversation.ts'
import { fileContextItems } from '../shared/files.ts'
import { matchingRules } from '../shared/policy.ts'
import {
  findLiveLongLivedTicket,
  insertTicketInput,
  listLiveSubscribedTicketIds,
  updateTicketPlacement,
} from '../repos/tickets.ts'
import { EFFECT_PRIORITY } from '../repos/effects.ts'
import { insertTriggerRow, triggerExists } from '../repos/triggers.ts'
import { isUserAdmin } from '../repos/users.ts'
import { hasPersonConversationForTrigger } from '../repos/conversations.ts'
import { isExternalSourceName, resolveActiveBoundPlanIdForThread } from '../store/plan-state.ts'
import { dataClassOf, higher } from '../../config/defaults.ts'
import { clearSnoozeInTx } from '../services/snooze.ts'
import { tx } from '../store/db.ts'
import { activeAssignment, deliverFollowUp } from './assignments.ts'
import {
  endTicket,
  enqueueEffect,
  enqueueReply,
  notePhase,
  resolveSource,
  setTicketFollows,
  ticketChannel,
  ticketFollows,
  ticketPlacement,
  type Ctx,
} from './context.ts'
import { journal } from '../store/journal.ts'
import { formatNotAllowlistedNotice, formatRoleUnplacedNotice } from './copy.ts'
import { providerAllowed } from './placement.ts'
import { supersedePendingRelays } from './reports.ts'

export type Disposition = 'filtered' | 'duplicate' | 'not_admitted' | 'queued' | 'fanned_out'

export type NotAdmittedReason =
  | 'no_rule'
  | 'depth'
  | 'ticket_ended'
  | 'not_addressed'
  | 'not_allowlisted'

// Longest chain of agents asking agents for work (§6.3).
const MAX_DEPTH = 3

export function receive(c: Ctx, event: SourceEvent): Disposition {
  const maybeIntegrationId = (event as { integrationId?: unknown }).integrationId
  const integrationId = typeof maybeIntegrationId === 'string' ? maybeIntegrationId : undefined
  const src = resolveSource(c, event.source, integrationId)
  if (!src) {
    journal(c, 'trigger.filtered', {}, { source: event.source, reason: 'unknown_source' })
    return 'filtered'
  }
  const t = src.translate(event)
  if (t.kind === 'filtered') {
    const { kind: _, triggerId, ...data } = t
    journal(c, 'trigger.filtered', { triggerId }, { source: event.source, ...data })
    return 'filtered'
  }
  const trigger = t.trigger
  return tx(c.db, () => {
    if (triggerExists(c.db, trigger.id)) {
      journal(c, 'trigger.duplicate', { triggerId: trigger.id })
      return 'duplicate'
    }
    const subscribers = listLiveSubscribedTicketIds(c.db, trigger.threadId)
    const replyToId =
      typeof trigger.meta.replyToId === 'number' &&
      Number.isInteger(trigger.meta.replyToId) &&
      trigger.meta.replyToId > 0
        ? trigger.meta.replyToId
        : undefined
    const to =
      typeof trigger.meta.to === 'string' && trigger.meta.to.trim()
        ? trigger.meta.to.trim()
        : undefined
    if (subscribers.length > 0) {
      if (
        trigger.actor.human &&
        trigger.kind === 'message' &&
        !trigger.followUpOf &&
        !isHumanTriggerPermitted(c, trigger.actor.login)
      ) {
        insertTrigger(c, trigger, 'not_admitted', 'not_allowlisted')
        if (trigger.source === 'gui') {
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'router',
              author: 'router',
              origin: 'system',
              originMeta: { sourceKind: 'system' },
              triggerId: trigger.id,
              ...(to ? { to } : {}),
              status: 'failed',
              text: formatNotAllowlistedNotice(trigger.actor.login),
            },
            c.notifyChange,
          )
        }
        return 'not_admitted'
      }
      insertTrigger(c, trigger, 'fanned_out', null)
      if (
        trigger.actor.human &&
        trigger.kind === 'message' &&
        (trigger.text || triggerImages(trigger).length)
      ) {
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'person',
            author: trigger.actor.login,
            origin: 'direct',
            text: trigger.text,
            triggerId: trigger.id,
            source: trigger.source,
            ...(replyToId ? { replyToId } : {}),
            ...(to ? { to } : {}),
            ...(subscribers.length === 1 ? { ticketId: subscribers[0] } : {}),
            ...(triggerImages(trigger).length
              ? { images: conversationImages(triggerImages(trigger))! }
              : {}),
          },
          c.notifyChange,
        )
        if (subscribers.length === 1 && c.notifyChange) {
          const planId = planIdForTicket(c.db, subscribers[0])
          if (planId !== undefined && to !== planConversationScope(planId)) {
            c.notifyChange({
              kind: 'conversation',
              to: planConversationScope(planId),
              planId,
              ticketId: subscribers[0],
            })
          }
        }
      }
      for (const ticketId of subscribers) {
        journal(c, 'trigger.fanned_out', { triggerId: trigger.id, ticketId })
        if (trigger.actor.human && trigger.kind === 'message') {
          c.hooks?.dismissPendingQuestionsForTicket?.(c, ticketId, 'human_reply')
        }
        fanOut(c, ticketId, trigger)
        notePhase(c, ticketId)
      }
      return 'fanned_out'
    }
    // A reminder is for its own ticket only; once that has ended it is not new work for anyone.
    if (trigger.followUpOf) {
      insertTrigger(c, trigger, 'not_admitted', 'ticket_ended')
      return 'not_admitted'
    }
    const refused = gate(c, trigger)
    // A long-lived rule's ticket takes later matches as input instead of a new ticket.
    const home = refused ? undefined : longLivedTicket(c, trigger)
    const deferMainConversation =
      !home &&
      !to &&
      isExternalSourceName(trigger.source) &&
      resolveActiveBoundPlanIdForThread(c, trigger.threadId) !== undefined
    if (
      !refused &&
      !deferMainConversation &&
      trigger.actor.human &&
      trigger.kind === 'message' &&
      (trigger.text || triggerImages(trigger).length)
    ) {
      appendConversation(
        c.db,
        c.now,
        {
          speaker: 'person',
          author: trigger.actor.login,
          origin: 'direct',
          text: trigger.text,
          triggerId: trigger.id,
          source: trigger.source,
          ...(replyToId ? { replyToId } : {}),
          ...(to ? { to } : {}),
          ...(home ? { ticketId: home } : {}),
          ...(triggerImages(trigger).length
            ? { images: conversationImages(triggerImages(trigger))! }
            : {}),
        },
        c.notifyChange,
      )
    }
    if (home) {
      insertTrigger(c, trigger, 'fanned_out', null)
      intoLongLived(c, home, trigger)
      return 'fanned_out'
    }
    const disposition: Disposition = refused ? 'not_admitted' : 'queued'
    insertTrigger(c, trigger, disposition, refused)
    if (!refused) {
      enqueueEffect(c, 'eval', { triggerId: trigger.id }, c.now(), {
        priority: trigger.actor.human ? EFFECT_PRIORITY.human : EFFECT_PRIORITY.background,
      })
    }
    if (refused === 'not_allowlisted' && trigger.source === 'gui') {
      appendConversation(
        c.db,
        c.now,
        {
          speaker: 'router',
          author: 'router',
          origin: 'system',
          originMeta: { sourceKind: 'system' },
          triggerId: trigger.id,
          ...(to ? { to } : {}),
          status: 'failed',
          text: formatNotAllowlistedNotice(trigger.actor.login),
        },
        c.notifyChange,
      )
    }
    // Recorded, and the people behind the chain hear about it once, instead of a silent drop.
    if (refused === 'depth') {
      enqueueReply(
        c,
        trigger.origin!.ticketId,
        trigger.channel,
        `${trigger.origin!.ticketId} asked for more work, but it would be request ${trigger.origin!.depth} in a chain of agents asking agents (at most ${MAX_DEPTH}); not started.`,
      )
    }
    return disposition
  })
}

function isHumanTriggerPermitted(c: Ctx, login: string): boolean {
  return c.allowlist.includes(login) || isUserAdmin(c.db, login)
}

// §5 Gate: an allowlisted human who addresses the agent is explicit; anything else (a schedule,
// a bot) is inferred and admitted only while an enabled Policy rule covers it.
function gate(c: Ctx, trigger: Trigger): NotAdmittedReason | null {
  if (trigger.origin && trigger.origin.depth > MAX_DEPTH) return 'depth'
  if (!trigger.actor.human) return matchingRules(c.rules, trigger).length > 0 ? null : 'no_rule'
  if (trigger.addressed === null) return 'not_addressed'
  if (!c.allowlist.includes(trigger.actor.login)) return 'not_allowlisted'
  return null
}

// Work an agent asked for carries at least the data class of the ticket that asked (§8.7 ratchet).
export function incomingClass(c: Ctx, trigger: Trigger): string {
  const own = dataClassOf(c.settings, trigger.source, trigger.scope)
  const origin = trigger.origin && ticketPlacement(c, trigger.origin.ticketId)
  return origin ? higher(c.settings.placement.dataClasses.levels, own, origin.dataClass) : own
}

// Only identifiers and links we built ourselves go into prompts; message text travels as this.
export function contextItem(trigger: Trigger): ContextItem {
  const replyTo = trigger.meta.replyTo as
    | { id?: number; author?: string; preview?: string }
    | undefined
  const body =
    replyTo && typeof replyTo.preview === 'string' && replyTo.preview.trim()
      ? `[Replying to #${replyTo.id ?? '?'} (${replyTo.author ?? 'message'}): ${replyTo.preview.trim()}]\n\n${trigger.text}`
      : trigger.text
  return {
    source: trigger.source,
    author: trigger.actor.login,
    url: String(trigger.meta.url ?? trigger.threadUrl),
    ...(trigger.meta.title ? { title: String(trigger.meta.title) } : {}),
    text: body,
  }
}

export function triggerImages(
  trigger: Trigger,
): { data: string; mimeType: string; bytes: number; path?: string }[] {
  return Array.isArray(trigger.meta.images)
    ? (trigger.meta.images as { data: string; mimeType: string; bytes: number; path?: string }[])
    : []
}

export function ensureTriggerPersonConversationInMain(
  c: Ctx,
  trigger: Trigger,
  opts?: { ticketId?: string },
): boolean {
  if (!trigger.actor.human || trigger.kind !== 'message') return false
  // Only external triggers on a bound Plan thread defer their `main` person bubble in `receive()`.
  if (!isExternalSourceName(trigger.source)) return false
  if (typeof trigger.meta.answeredQuestionId === 'string' && trigger.meta.answeredQuestionId.trim())
    return false
  const images = triggerImages(trigger)
  if (!trigger.text && images.length === 0) return false
  const to =
    typeof trigger.meta.to === 'string' && trigger.meta.to.trim()
      ? trigger.meta.to.trim()
      : undefined
  if (to && to !== 'main') return false
  if (hasPersonConversationForTrigger(c.db, trigger.id, 'main')) return false
  const replyToId =
    typeof trigger.meta.replyToId === 'number' &&
    Number.isInteger(trigger.meta.replyToId) &&
    trigger.meta.replyToId > 0
      ? trigger.meta.replyToId
      : undefined
  appendConversation(
    c.db,
    c.now,
    {
      speaker: 'person',
      author: trigger.actor.login,
      origin: 'direct',
      text: trigger.text,
      triggerId: trigger.id,
      source: trigger.source,
      ...(replyToId ? { replyToId } : {}),
      ...(to ? { to } : {}),
      ...(opts?.ticketId ? { ticketId: opts.ticketId } : {}),
      ...(images.length ? { images: conversationImages(images)! } : {}),
    },
    c.notifyChange,
  )
  return true
}

export function contextItemsForTrigger(trigger: Trigger): ContextItem[] {
  return [...(trigger.text ? [contextItem(trigger)] : []), ...fileContextItems(trigger)]
}

function insertTrigger(c: Ctx, trigger: Trigger, disposition: string, reason: string | null) {
  insertTriggerRow(c.db, {
    id: trigger.id,
    threadId: trigger.threadId,
    trigger,
    disposition,
    reason,
    receivedAt: c.now(),
  })
  journal(
    c,
    'trigger.received',
    { triggerId: trigger.id },
    {
      source: trigger.source,
      kind: trigger.kind,
      disposition,
      ...(reason ? { reason } : {}),
      ...(trigger.meta.delivery ? { delivery: trigger.meta.delivery } : {}),
      ...(trigger.origin ? { origin: trigger.origin.ticketId, depth: trigger.origin.depth } : {}),
    },
  )
}

export function intoLongLived(c: Ctx, ticketId: string, trigger: Trigger) {
  journal(c, 'trigger.fanned_out', { triggerId: trigger.id, ticketId })
  raiseDataClass(c, ticketId, trigger)
  // Work from a pinned ticket keeps the long-lived ticket on its Node from now on (ratchet).
  const placement = ticketPlacement(c, ticketId)
  if (
    trigger.origin &&
    placement?.portable !== false &&
    ticketPlacement(c, trigger.origin.ticketId)?.portable === false
  ) {
    updateTicketPlacement(c.db, ticketId, { ...placement, portable: false })
    journal(
      c,
      'ticket.pinned',
      { triggerId: trigger.id, ticketId },
      { origin: trigger.origin.ticketId },
    )
  }
  insertTicketInput(c.db, ticketId, trigger.id, contextItem(trigger))
  c.notifyChange?.({ kind: 'ticket.inputs', ticketId })
  if (trigger.actor.human) {
    clearSnoozeInTx(c, 'ticket', ticketId, { by: trigger.actor.login, reason: 'human_message' })
  }
  if (!activeAssignment(c, ticketId)) deliverFollowUp(c, ticketId)
  notePhase(c, ticketId)
}

export function longLivedTicket(c: Ctx, trigger: Trigger): string | undefined {
  if (trigger.actor.human) return undefined
  const rule = matchingRules(c.rules, trigger).find(
    (r) => r.mode === 'auto' && r.ticket === 'long_lived',
  )
  if (!rule) return undefined
  // One ticket per rule and per person it works for: agent-requested work never joins someone else's.
  const initiator =
    (trigger.origin && ticketPlacement(c, trigger.origin.ticketId)?.initiator) || rule.owner
  return findLiveLongLivedTicket(c.db, rule.id, initiator)
}

function fanOut(c: Ctx, ticketId: string, trigger: Trigger) {
  if (trigger.kind === 'thread_closed') {
    const follows = ticketFollows(c, ticketId).map((f) =>
      f.threadId === trigger.threadId ? { ...f, closed: true } : f,
    )
    setTicketFollows(c, ticketId, follows)
    if (follows.length > 0 && follows.every((f) => f.closed)) endTicket(c, ticketId, 'pulls_closed')
  } else if (trigger.actor.human || trigger.followUpOf === ticketId) {
    if (trigger.actor.human) {
      supersedePendingRelays(c, ticketId)
      clearSnoozeInTx(c, 'ticket', ticketId, { by: trigger.actor.login, reason: 'human_message' })
      applySessionOverrides(c, ticketId, trigger)
    }
    raiseDataClass(c, ticketId, trigger)
    insertTicketInput(c.db, ticketId, trigger.id, contextItem(trigger))
    c.notifyChange?.({ kind: 'ticket.inputs', ticketId })
    if (!activeAssignment(c, ticketId)) deliverFollowUp(c, ticketId)
  }
}

function applySessionOverrides(c: Ctx, ticketId: string, trigger: Trigger): void {
  const hasPerm = Object.prototype.hasOwnProperty.call(trigger.meta, 'permissionMode')
  const hasSandbox = Object.prototype.hasOwnProperty.call(trigger.meta, 'sandboxPolicy')
  const hasEffort = Object.prototype.hasOwnProperty.call(trigger.meta, 'effort')
  if (!hasPerm && !hasSandbox && !hasEffort) return
  const placement = ticketPlacement(c, ticketId)
  if (!placement) return
  const readOnlyTicket = isReadOnlyTicket({
    placement,
    review: c.settings.review,
  })
  const isAdminActor = Boolean(trigger.actor.login) && isUserAdmin(c.db, trigger.actor.login)
  const updated = { ...placement }
  if (hasPerm) {
    if (trigger.meta.permissionMode === null || trigger.meta.permissionMode === '') {
      delete updated.permissionMode
    } else {
      try {
        const parsed = parsePermissionMode(trigger.meta.permissionMode, 'permissionMode')
        if (
          parsed &&
          (!readOnlyTicket || parsed === 'plan') &&
          (isAdminActor || !isHighRiskPermissionOverride({ permissionMode: parsed }))
        ) {
          updated.permissionMode = parsed
        }
      } catch {
        // Ignore invalid override on fan-out (API route validates upfront).
      }
    }
  }
  if (hasSandbox) {
    if (trigger.meta.sandboxPolicy === null || trigger.meta.sandboxPolicy === '') {
      delete updated.sandboxPolicy
    } else {
      try {
        const parsed = parseSandboxPolicy(trigger.meta.sandboxPolicy, 'sandboxPolicy')
        if (
          parsed &&
          (!readOnlyTicket || parsed === 'read-only') &&
          (isAdminActor || !isHighRiskPermissionOverride({ sandboxPolicy: parsed }))
        ) {
          updated.sandboxPolicy = parsed
        }
      } catch {
        // Ignore invalid override on fan-out (API route validates upfront).
      }
    }
  }
  if (hasEffort) {
    if (trigger.meta.effort === null || trigger.meta.effort === '') {
      delete updated.effort
    } else {
      try {
        const parsed = parseThinkingLevel(trigger.meta.effort, 'effort')
        if (parsed) updated.effort = parsed
      } catch {
        // Ignore invalid override on fan-out (API route validates upfront).
      }
    }
  }
  if (JSON.stringify(updated) !== JSON.stringify(placement)) {
    updateTicketPlacement(c.db, ticketId, updated)
  }
}

// §8.7: content entering a Ticket can only raise its data class (ratchet). Placement of the
// next run uses the new class, so a Profile or role no longer cleared for it is stopped.
export function raiseDataClass(c: Ctx, ticketId: string, trigger: Trigger) {
  const placement = ticketPlacement(c, ticketId)
  if (!placement) return
  const incoming = incomingClass(c, trigger)
  const next = higher(c.settings.placement.dataClasses.levels, placement.dataClass, incoming)
  const updated = { ...placement }
  if (next !== placement.dataClass) {
    updated.dataClass = next
    journal(
      c,
      'ticket.data_class_raised',
      { triggerId: trigger.id, ticketId },
      { from: placement.dataClass, to: next },
    )
  }
  const roleCfg = placement.role ? c.roles.find((r) => r.name === placement.role) : undefined
  if (roleCfg && !providerAllowed(roleCfg.model.provider, next, c.settings.placement)) {
    if (updated.roleUnplaced !== 'provider_not_allowed') {
      updated.roleUnplaced = 'provider_not_allowed'
      journal(
        c,
        'role.unplaced',
        { ticketId },
        { role: roleCfg.name, reason: 'provider_not_allowed' },
      )
      const msg = formatRoleUnplacedNotice(roleCfg.name, ticketId, 'provider_not_allowed')
      enqueueReply(c, ticketId, ticketChannel(c, ticketId), msg, { skipConversation: true })
      appendConversation(
        c.db,
        c.now,
        {
          speaker: 'router',
          author: 'router',
          origin: 'system',
          originMeta: { sourceKind: 'system', ticketId },
          ticketId,
          status: 'blocked',
          text: msg,
        },
        c.notifyChange,
      )
    }
  } else if (updated.roleUnplaced) {
    delete updated.roleUnplaced
  }
  if (JSON.stringify(updated) !== JSON.stringify(placement)) {
    updateTicketPlacement(c.db, ticketId, updated)
  }
}
