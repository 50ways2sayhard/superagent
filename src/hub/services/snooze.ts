import type { Ctx } from '../engine/context.ts'
import { journal, type JournalRefs } from '../store/journal.ts'
import { getPlanOwner } from '../repos/plans.ts'
import { getQuestionTargetMeta } from '../repos/questions.ts'
import {
  SNOOZE_TARGET_CODE,
  deleteExpiredSnoozes,
  deleteSnooze,
  findActiveSnoozeUntil,
  hasSnoozeTable,
  isSnoozeTargetKind,
  listActiveSnoozeMap,
  listActiveSnoozeRows,
  listExpiredSnoozeKeys,
  snoozeTargetFromCode,
  snoozeTargetToCode,
  upsertSnooze,
  type SnoozeEntryView,
  type SnoozeTargetCode,
  type SnoozeTargetKind,
} from '../repos/snooze.ts'
import { getTicketMeta } from '../repos/tickets.ts'
import { tx, type Db } from '../store/db.ts'

export {
  SNOOZE_TARGET_CODE,
  isSnoozeTargetKind,
  snoozeTargetFromCode,
  snoozeTargetToCode,
  type SnoozeEntryView,
  type SnoozeTargetCode,
  type SnoozeTargetKind,
}

export const SNOOZE_MAX_DURATION_MS = 30 * 24 * 60 * 60 * 1000

export type SetSnoozeResult =
  | { ok: true; entry: SnoozeEntryView }
  | { ok: false; status: number; error: string }

export type ClearSnoozeResult =
  | { ok: true; cleared: boolean }
  | { ok: false; status: number; error: string }

type SnoozeCtx = Pick<Ctx, 'db' | 'now'> & Partial<Pick<Ctx, 'log' | 'notifyChange'>>

type QuestionMeta = {
  ticketId?: string
  planId?: number
  to?: string
}

type ResolvedTarget =
  | { ok: true; canonicalId: string; owner?: string; qMeta?: QuestionMeta }
  | { ok: false; status: number; error: string }

function canonicalizeTargetId(targetKind: SnoozeTargetKind, rawTargetId: string): string {
  const trimmed = rawTargetId.trim()
  if (targetKind !== 'plan') return trimmed
  const num = Number(trimmed)
  if (/^\d+$/.test(trimmed) && Number.isInteger(num) && num > 0) {
    return String(num)
  }
  return trimmed
}

function readQuestionMeta(db: Db, questionId: string): QuestionMeta | undefined {
  const q = getQuestionTargetMeta(db, questionId)
  if (!q) return undefined
  return {
    ...(q.ticketId ? { ticketId: q.ticketId } : {}),
    ...(typeof q.planId === 'number' ? { planId: q.planId } : {}),
    ...(q.to ? { to: q.to } : {}),
  }
}

function resolveSnoozeTarget(
  db: Db,
  targetKind: SnoozeTargetKind,
  rawTargetId: string,
): ResolvedTarget {
  const trimmed = rawTargetId.trim()
  if (!trimmed) return { ok: false, status: 400, error: 'targetId is required' }

  if (targetKind === 'ticket') {
    const meta = getTicketMeta(db, trimmed)
    if (!meta) return { ok: false, status: 404, error: `no such ticket ${trimmed}` }
    return { ok: true, canonicalId: meta.id, owner: meta.placement?.initiator }
  }

  if (targetKind === 'plan') {
    const planId = Number(trimmed)
    if (!/^\d+$/.test(trimmed) || !Number.isInteger(planId) || planId <= 0) {
      return { ok: false, status: 400, error: 'plan targetId must be a positive integer' }
    }
    const planOwner = getPlanOwner(db, planId)
    if (!planOwner) return { ok: false, status: 404, error: `no such plan ${planId}` }
    return { ok: true, canonicalId: String(planOwner.id), owner: planOwner.initiator }
  }

  const q = getQuestionTargetMeta(db, trimmed)
  if (!q) return { ok: false, status: 404, error: `no such question ${trimmed}` }
  return {
    ok: true,
    canonicalId: q.id,
    owner: q.initiator,
    qMeta: {
      ...(q.ticketId ? { ticketId: q.ticketId } : {}),
      ...(typeof q.planId === 'number' ? { planId: q.planId } : {}),
      ...(q.to ? { to: q.to } : {}),
    },
  }
}

function snoozeJournalRefs(
  targetKind: SnoozeTargetKind,
  targetId: string,
  qMeta?: QuestionMeta,
): JournalRefs {
  if (targetKind === 'ticket') return { ticketId: targetId }
  if (targetKind === 'plan') return { ref: targetId }
  return {
    ...(qMeta?.ticketId ? { ticketId: qMeta.ticketId } : {}),
    ref: targetId,
  }
}

function emitSnoozeNotify(
  c: Pick<SnoozeCtx, 'notifyChange'>,
  targetKind: SnoozeTargetKind,
  targetId: string,
  qMeta?: QuestionMeta,
) {
  if (targetKind === 'ticket') {
    c.notifyChange?.({ kind: 'snooze', ticketId: targetId })
    return
  }
  if (targetKind === 'plan') {
    const planId = Number(targetId)
    c.notifyChange?.({
      kind: 'snooze',
      ...(Number.isInteger(planId) && planId > 0 ? { planId } : {}),
    })
    return
  }
  c.notifyChange?.({
    kind: 'snooze',
    questionId: targetId,
    ...(qMeta?.ticketId ? { ticketId: qMeta.ticketId } : {}),
    ...(typeof qMeta?.planId === 'number' ? { planId: qMeta.planId } : {}),
    ...(qMeta?.to ? { to: qMeta.to } : {}),
  })
}

export function activeSnoozeMap(db: Db, now: number): Map<string, number> {
  return listActiveSnoozeMap(db, now)
}

export function activeSnoozeUntil(
  db: Db,
  now: number,
  targetKind: SnoozeTargetKind,
  targetId: string,
): number | undefined {
  return findActiveSnoozeUntil(db, now, targetKind, canonicalizeTargetId(targetKind, targetId))
}

export function listActiveSnoozes(
  db: Db,
  now: number,
  opts?: { targetKind?: SnoozeTargetKind; initiator?: string },
): SnoozeEntryView[] {
  const entries = listActiveSnoozeRows(db, now, opts?.targetKind)
  if (!opts?.initiator) return entries
  const out: SnoozeEntryView[] = []
  for (const e of entries) {
    const target = resolveSnoozeTarget(db, e.targetKind, e.targetId)
    if (!target.ok || target.owner !== opts.initiator) continue
    out.push(e)
  }
  return out
}

export function setSnooze(
  c: SnoozeCtx,
  args: {
    targetKind: SnoozeTargetKind
    targetId: string
    snoozedUntil: number
    by: { login: string; admin: boolean }
  },
): SetSnoozeResult {
  const target = resolveSnoozeTarget(c.db, args.targetKind, args.targetId)
  if (!target.ok) return target
  if (!args.by.admin && target.owner !== args.by.login) {
    return { ok: false, status: 403, error: 'forbidden' }
  }
  const now = c.now()
  if (!Number.isFinite(args.snoozedUntil)) {
    return { ok: false, status: 400, error: 'snoozedUntil must be a valid timestamp' }
  }
  const snoozedUntil = Math.floor(args.snoozedUntil)
  if (snoozedUntil <= now) {
    return { ok: false, status: 400, error: 'snoozedUntil must be in the future' }
  }
  if (snoozedUntil - now > SNOOZE_MAX_DURATION_MS) {
    return { ok: false, status: 400, error: 'snooze duration cannot exceed 30 days' }
  }

  const entry: SnoozeEntryView = {
    targetKind: args.targetKind,
    targetId: target.canonicalId,
    snoozedUntil,
    snoozedBy: args.by.login,
    createdAt: now,
  }

  tx(c.db, () => {
    upsertSnooze(c.db, entry)

    journal(
      c,
      'attention.snoozed',
      snoozeJournalRefs(args.targetKind, target.canonicalId, target.qMeta),
      {
        targetKind: args.targetKind,
        targetId: target.canonicalId,
        snoozedUntil,
        by: args.by.login,
      },
    )
    emitSnoozeNotify(c, args.targetKind, target.canonicalId, target.qMeta)
  })

  return { ok: true, entry }
}

export function clearSnoozeInTx(
  c: SnoozeCtx,
  targetKind: SnoozeTargetKind,
  targetId: string,
  opts?: { by?: string; reason?: string },
): boolean {
  if (!hasSnoozeTable(c.db)) return false
  const canonicalId = canonicalizeTargetId(targetKind, targetId)
  if (!canonicalId) return false
  if (!deleteSnooze(c.db, targetKind, canonicalId)) return false

  const qMeta = targetKind === 'question' ? readQuestionMeta(c.db, canonicalId) : undefined
  journal(c, 'attention.unsnoozed', snoozeJournalRefs(targetKind, canonicalId, qMeta), {
    targetKind,
    targetId: canonicalId,
    ...(opts?.by ? { by: opts.by } : {}),
    ...(opts?.reason ? { reason: opts.reason } : {}),
  })
  emitSnoozeNotify(c, targetKind, canonicalId, qMeta)
  return true
}

export function clearSnooze(
  c: SnoozeCtx,
  args: {
    targetKind: SnoozeTargetKind
    targetId: string
    by: { login: string; admin: boolean }
    reason?: string
  },
): ClearSnoozeResult {
  const target = resolveSnoozeTarget(c.db, args.targetKind, args.targetId)
  if (!target.ok) return target
  if (!args.by.admin && target.owner !== args.by.login) {
    return { ok: false, status: 403, error: 'forbidden' }
  }
  const cleared = tx(c.db, () =>
    clearSnoozeInTx(c, args.targetKind, target.canonicalId, {
      by: args.by.login,
      reason: args.reason ?? 'manual',
    }),
  )
  return { ok: true, cleared }
}

export function sweepExpiredSnoozes(c: SnoozeCtx): number {
  if (!hasSnoozeTable(c.db)) return 0
  const now = c.now()
  if (listExpiredSnoozeKeys(c.db, now).length === 0) return 0

  return tx(c.db, () => {
    const stillExpired = listExpiredSnoozeKeys(c.db, now)
    if (stillExpired.length === 0) return 0
    deleteExpiredSnoozes(c.db, now)
    for (const row of stillExpired) {
      const qMeta = row.targetKind === 'question' ? readQuestionMeta(c.db, row.targetId) : undefined
      journal(c, 'attention.unsnoozed', snoozeJournalRefs(row.targetKind, row.targetId, qMeta), {
        targetKind: row.targetKind,
        targetId: row.targetId,
        reason: 'expired',
      })
      emitSnoozeNotify(c, row.targetKind, row.targetId, qMeta)
    }
    return stillExpired.length
  })
}
