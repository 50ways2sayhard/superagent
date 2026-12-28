// Low-level DB state helpers for PlanSession cards, lead-attempt counters, and plan decision
// log appends via `repos/*` (zero direct SQL).
import type { ChannelAddress } from '../../domain/trigger.ts'
import type { Db } from './db.ts'
import { insertEffect } from '../repos/effects.ts'
import { deleteState, getState, setState } from '../repos/kv.ts'
import { getPlanById, updatePlanBodyMarkdown } from '../repos/plans.ts'
import {
  findLatestPlanIdForThreadSubscription,
  getTicketChannel,
  ticketExists,
} from '../repos/tickets.ts'
import { PLAN_STATUS_CODE } from '../shared/plan-status.ts'

export const MAX_PLAN_LEAD_CONTINUES = 3

/** An image the person pasted in the plan channel, kept as its stored file for the session. */
export interface PlanCardImage {
  path: string
  mimeType: string
  bytes: number
}

export type PlanCardEvent =
  | {
      kind: 'start_draft'
      planId: number
      triggerId: string
      initiator: string
      bootstrap?: boolean
      images?: PlanCardImage[]
    }
  | {
      kind: 'human_message'
      planId: number
      messageId: number
      triggerId?: string
      actor: string
      source: 'plan_channel' | 'main_forward'
      bootstrap?: boolean
      images?: PlanCardImage[]
    }
  | {
      kind: 'approval_granted'
      planId: number
      actor: string
      approvalKind: 'execute' | 'reapprove' | 'accept'
      mode?: 'auto' | 'backlog'
      stepKeys?: string[]
      roleOverrides?: Record<string, string>
      triggerId?: string
      version?: number
      at?: number
    }
  | {
      kind: 'child_report'
      planId: number
      ticketId: string
      stepKey?: string
      reportId: number
      status: 'ready' | 'waiting' | 'blocked' | 'failed'
      needsPerson?: boolean
      waitingAttempt?: number
      maxWaitingAttempts?: number
      mustEscalate?: boolean
    }
  | { kind: 'question_answered'; planId: number; questionId: string; actor: string; at: number }
  /**
   * A Role submitted this Plan from its own ticket and handed the Plan's
   * follow-ups over to the PlanSession: the ticket ends here, and from now on
   * the person talks to the PlanSession in `plan:<id>`.
   */
  | { kind: 'plan_submitted'; planId: number; ticketId: string; role: string; version: number }
  | {
      kind: 'session_notice'
      planId: number
      noticeId: string
      sourceKind: string
      topic: string
      title: string
    }
  | { kind: 'recovery'; planId: number; recoveredAt: number }

export function enqueuePlanCard(c: { db: Db; now: () => number }, card: PlanCardEvent): void {
  insertEffect(c.db, 'plan_card', card, c.now())
}

function leadAttemptsKey(ticketId: string): string {
  return `plan_lead_attempts:${ticketId}`
}

export function getPlanLeadAttempts(c: { db: Db }, ticketId: string): number {
  const value = getState(c.db, leadAttemptsKey(ticketId))
  const n = value !== undefined ? Number(value) : 0
  return Number.isFinite(n) && n > 0 ? n : 0
}

export function setPlanLeadAttempts(c: { db: Db }, ticketId: string, attempts: number): void {
  setState(c.db, leadAttemptsKey(ticketId), String(attempts))
}

export function clearPlanLeadAttempts(c: { db: Db }, ticketId: string): void {
  deleteState(c.db, leadAttemptsKey(ticketId))
}

const PLAN_DECISION_HEADING = '## 决策记录'

export function appendPlanDecisionInTx(
  c: { db: Db; now: () => number },
  planId: number,
  entry: { question: string; answer: string; source: string },
): boolean {
  const row = getPlanById(c.db, planId)
  if (!row) return false
  const oneLine = (raw: string, max: number) => {
    const clean = raw.replace(/\s+/g, ' ').trim()
    return clean.length > max ? `${clean.slice(0, max - 1)}…` : clean
  }
  const line = `- ${new Date(c.now()).toISOString()} · ${oneLine(entry.source, 20)} · ${oneLine(entry.question, 120)} → ${oneLine(entry.answer, 200)}`
  const body = row.bodyMarkdown.replace(/\s+$/, '')
  const next = body.includes(PLAN_DECISION_HEADING)
    ? `${body}\n${line}\n`
    : `${body}${body ? '\n\n' : ''}${PLAN_DECISION_HEADING}\n\n${line}\n`
  updatePlanBodyMarkdown(c.db, planId, next)
  return true
}

const LOCAL_OR_SYSTEM_SOURCES = new Set(['gui', 'cli', 'internal', 'cron'])

export function isExternalSourceName(source: string | undefined | null): boolean {
  const s = typeof source === 'string' ? source.trim().toLowerCase() : ''
  return s.length > 0 && !LOCAL_OR_SYSTEM_SOURCES.has(s)
}

export function isExternalPlanChannel(
  channel: ChannelAddress | undefined | null,
): channel is ChannelAddress {
  return Boolean(channel && isExternalSourceName(channel.source))
}

export function bindPlanThread(
  c: { db: Db },
  threadId: string | undefined | null,
  planId: number,
): void {
  const tid = typeof threadId === 'string' ? threadId.trim() : ''
  if (!tid || !Number.isInteger(planId) || planId <= 0) return
  setState(c.db, `plan_thread:${tid}`, String(planId))
}

export function bindPlanExternalChannel(
  c: { db: Db },
  planId: number,
  channel: ChannelAddress | undefined | null,
  threadId?: string | null,
): void {
  if (!Number.isInteger(planId) || planId <= 0) return
  if (!isExternalPlanChannel(channel)) return
  setState(c.db, `plan_channel:${planId}`, JSON.stringify(channel))
  if (threadId) bindPlanThread(c, threadId, planId)
}

export function resolvePlanExternalChannel(
  c: { db: Db },
  planId: number,
): ChannelAddress | undefined {
  if (!Number.isInteger(planId) || planId <= 0) return undefined
  const raw = getState(c.db, `plan_channel:${planId}`)
  if (raw) {
    try {
      const parsed = JSON.parse(raw) as ChannelAddress
      if (isExternalPlanChannel(parsed)) return parsed
    } catch {
      // Ignore malformed persisted channel and fall back below.
    }
  }
  const row = getPlanById(c.db, planId)
  if (row?.planningTicketId && ticketExists(c.db, row.planningTicketId)) {
    const ch = getTicketChannel(c.db, row.planningTicketId)
    if (isExternalPlanChannel(ch)) return ch
  }
  return undefined
}

export const ACTIVE_PLAN_STATUS_CODES = new Set<number>([
  PLAN_STATUS_CODE.drafting,
  PLAN_STATUS_CODE.pending_review,
  PLAN_STATUS_CODE.executing,
  PLAN_STATUS_CODE.needs_attention,
  PLAN_STATUS_CODE.pending_acceptance,
])

export function resolveBoundPlanIdForThread(
  c: { db: Db },
  threadId: string | undefined | null,
): number | undefined {
  const tid = typeof threadId === 'string' ? threadId.trim() : ''
  if (!tid) return undefined
  const raw = getState(c.db, `plan_thread:${tid}`)
  if (raw) {
    const planId = Number(raw)
    if (Number.isInteger(planId) && planId > 0) {
      const row = getPlanById(c.db, planId)
      if (row && row.status !== PLAN_STATUS_CODE.archived) return planId
    }
  }
  return findLatestPlanIdForThreadSubscription(c.db, tid)
}

export function resolveActiveBoundPlanIdForThread(
  c: { db: Db },
  threadId: string | undefined | null,
): number | undefined {
  const planId = resolveBoundPlanIdForThread(c, threadId)
  if (planId === undefined) return undefined
  const row = getPlanById(c.db, planId)
  if (!row || !ACTIVE_PLAN_STATUS_CODES.has(row.status)) return undefined
  return planId
}
