// Delayed self-wakeup scheduling service with anti-loop chain cap (`MAX_AUTO_WAKEUP_CHAIN = 5`).
// Purely uses `repos/wakeups.ts` + `repos/kv.ts` so it stays in `hub/services/`.
import { randomUUID } from 'node:crypto'
import { deleteState, getState, setState } from '../repos/kv.ts'
import {
  cancelPendingWakeupById,
  cancelPendingWakeupByKey,
  cancelPendingWakeupsForOwner,
  countScheduledWakeups,
  insertScheduledWakeup,
  listDueWakeups,
  listScheduledWakeups,
  markWakeupFired,
  type ScheduledWakeupRecord,
  type WakeupOwnerKind,
} from '../repos/wakeups.ts'
import type { Db } from '../store/db.ts'

export type { ScheduledWakeupRecord, WakeupOwnerKind }

export const MAX_AUTO_WAKEUP_CHAIN = 5
export const WAKEUP_KEY_RE = /^[A-Za-z0-9._-]{1,64}$/

function chainKey(ownerKind: WakeupOwnerKind, ownerId: string): string {
  return `auto_wakeup_chain:${ownerKind}:${ownerId}`
}

export function getAutoWakeupChain(db: Db, ownerKind: WakeupOwnerKind, ownerId: string): number {
  const raw = getState(db, chainKey(ownerKind, ownerId))
  const n = raw !== undefined ? Number(raw) : 0
  return Number.isFinite(n) && n > 0 ? Math.floor(n) : 0
}

export function bumpAutoWakeupChain(db: Db, ownerKind: WakeupOwnerKind, ownerId: string): number {
  const next = getAutoWakeupChain(db, ownerKind, ownerId) + 1
  setState(db, chainKey(ownerKind, ownerId), String(next))
  return next
}

export function resetAutoWakeupChain(db: Db, ownerKind: WakeupOwnerKind, ownerId: string): void {
  deleteState(db, chainKey(ownerKind, ownerId))
}

export function scheduleWakeupInTx(
  db: Db,
  now: number,
  input: {
    ownerKind: WakeupOwnerKind
    ownerId: string
    key: string
    about: string
    afterSeconds?: number
    at?: string
  },
): { ok: true; wakeup: ScheduledWakeupRecord } | { ok: false; error: string } {
  const key = input.key.trim()
  if (!WAKEUP_KEY_RE.test(key)) {
    return { ok: false, error: 'wakeup key must match [A-Za-z0-9._-]{1,64}' }
  }
  const about = input.about.trim().slice(0, 1000)
  if (!about) return { ok: false, error: 'about is required' }

  const currentChain = getAutoWakeupChain(db, input.ownerKind, input.ownerId)
  if (currentChain >= MAX_AUTO_WAKEUP_CHAIN) {
    return {
      ok: false,
      error: `auto-wakeup chain limit reached (${MAX_AUTO_WAKEUP_CHAIN} consecutive wakeups without human input); escalate to the person instead of scheduling another wakeup.`,
    }
  }

  let wakeAt: number
  if (input.at?.trim()) {
    const parsed = Date.parse(input.at.trim())
    if (Number.isNaN(parsed)) return { ok: false, error: `invalid ISO timestamp "${input.at}"` }
    wakeAt = parsed
  } else if (
    typeof input.afterSeconds === 'number' &&
    Number.isFinite(input.afterSeconds) &&
    input.afterSeconds > 0
  ) {
    wakeAt = now + Math.round(input.afterSeconds * 1000)
  } else {
    return { ok: false, error: 'provide either afterSeconds (> 0) or an ISO 8601 `at` timestamp' }
  }

  cancelPendingWakeupByKey(db, input.ownerKind, input.ownerId, key)
  const rec: ScheduledWakeupRecord = {
    id: `wake_${randomUUID().replace(/-/g, '').slice(0, 12)}`,
    ownerKind: input.ownerKind,
    ownerId: input.ownerId,
    wakeKey: key,
    about,
    wakeAt,
    status: 'pending',
    autoChainCount: currentChain + 1,
    createdAt: now,
  }
  insertScheduledWakeup(db, rec)
  return { ok: true, wakeup: rec }
}

export {
  cancelPendingWakeupById,
  cancelPendingWakeupByKey,
  cancelPendingWakeupsForOwner,
  countScheduledWakeups,
  listDueWakeups,
  listScheduledWakeups,
  markWakeupFired,
}
