// SQLite repository for `scheduled_wakeup`.
import type { Db } from '../store/db.ts'

export type WakeupOwnerKind = 'plan' | 'ticket'
export type WakeupStatus = 'pending' | 'fired' | 'cancelled'

export interface ScheduledWakeupRecord {
  id: string
  ownerKind: WakeupOwnerKind
  ownerId: string
  wakeKey: string
  about: string
  wakeAt: number
  status: WakeupStatus
  autoChainCount: number
  createdAt: number
  firedAt?: number
}

interface RawWakeupRow {
  id: string
  owner_kind: string
  owner_id: string
  wake_key: string
  about: string
  wake_at: number
  status: string
  auto_chain_count: number
  created_at: number
  fired_at: number | null
}

function rowToRecord(row: RawWakeupRow): ScheduledWakeupRecord {
  return {
    id: row.id,
    ownerKind: row.owner_kind as WakeupOwnerKind,
    ownerId: row.owner_id,
    wakeKey: row.wake_key,
    about: row.about,
    wakeAt: row.wake_at,
    status: row.status as WakeupStatus,
    autoChainCount: row.auto_chain_count,
    createdAt: row.created_at,
    ...(row.fired_at !== null ? { firedAt: row.fired_at } : {}),
  }
}

export function cancelPendingWakeupByKey(
  db: Db,
  ownerKind: WakeupOwnerKind,
  ownerId: string,
  wakeKey: string,
): number {
  const res = db
    .prepare(
      "UPDATE scheduled_wakeup SET status = 'cancelled' WHERE owner_kind = ? AND owner_id = ? AND wake_key = ? AND status = 'pending'",
    )
    .run(ownerKind, ownerId, wakeKey)
  return Number(res.changes ?? 0)
}

export function cancelPendingWakeupById(db: Db, id: string): boolean {
  const res = db
    .prepare("UPDATE scheduled_wakeup SET status = 'cancelled' WHERE id = ? AND status = 'pending'")
    .run(id)
  return Number(res.changes ?? 0) > 0
}

export function cancelPendingWakeupsForOwner(
  db: Db,
  ownerKind: WakeupOwnerKind,
  ownerId: string,
): number {
  const res = db
    .prepare(
      "UPDATE scheduled_wakeup SET status = 'cancelled' WHERE owner_kind = ? AND owner_id = ? AND status = 'pending'",
    )
    .run(ownerKind, ownerId)
  return Number(res.changes ?? 0)
}

export function insertScheduledWakeup(db: Db, rec: Omit<ScheduledWakeupRecord, 'firedAt'>): void {
  db.prepare(
    `INSERT INTO scheduled_wakeup (
      id, owner_kind, owner_id, wake_key, about, wake_at, status, auto_chain_count, created_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  ).run(
    rec.id,
    rec.ownerKind,
    rec.ownerId,
    rec.wakeKey,
    rec.about,
    rec.wakeAt,
    rec.status,
    rec.autoChainCount,
    rec.createdAt,
  )
}

export function getScheduledWakeupById(db: Db, id: string): ScheduledWakeupRecord | null {
  const row = db.prepare('SELECT * FROM scheduled_wakeup WHERE id = ?').get(id) as
    | RawWakeupRow
    | undefined
  return row ? rowToRecord(row) : null
}

function buildScheduledWakeupFilterClauses(opts?: {
  ownerKind?: WakeupOwnerKind
  ownerId?: string
  ownerLogin?: string
  status?: WakeupStatus
}): { where: string; params: (string | number)[] } {
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (opts?.ownerKind) {
    clauses.push('owner_kind = ?')
    params.push(opts.ownerKind)
  }
  if (opts?.ownerId !== undefined) {
    clauses.push('owner_id = ?')
    params.push(opts.ownerId)
  }
  if (opts?.ownerLogin !== undefined) {
    clauses.push(
      `(
        (owner_kind = 'plan' AND EXISTS (SELECT 1 FROM plan p WHERE CAST(p.id AS TEXT) = scheduled_wakeup.owner_id AND TRIM(p.initiator) = ?))
        OR (owner_kind = 'ticket' AND EXISTS (SELECT 1 FROM ticket t WHERE t.id = scheduled_wakeup.owner_id AND TRIM(json_extract(t.placement, '$.initiator')) = ?))
      )`,
    )
    params.push(opts.ownerLogin, opts.ownerLogin)
  }
  if (opts?.status) {
    clauses.push('status = ?')
    params.push(opts.status)
  }
  const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : ''
  return { where, params }
}

export function listScheduledWakeups(
  db: Db,
  opts?: {
    ownerKind?: WakeupOwnerKind
    ownerId?: string
    ownerLogin?: string
    status?: WakeupStatus
    limit?: number
  },
): ScheduledWakeupRecord[] {
  const { where, params } = buildScheduledWakeupFilterClauses(opts)
  const limit = Math.max(1, Math.min(200, opts?.limit ?? 100))
  params.push(limit)
  const rows = db
    .prepare(`SELECT * FROM scheduled_wakeup ${where} ORDER BY wake_at ASC LIMIT ?`)
    .all(...params) as unknown as RawWakeupRow[]
  return rows.map(rowToRecord)
}

export function countScheduledWakeups(
  db: Db,
  opts?: {
    ownerKind?: WakeupOwnerKind
    ownerId?: string
    ownerLogin?: string
    status?: WakeupStatus
  },
): number {
  const { where, params } = buildScheduledWakeupFilterClauses(opts)
  const row = db.prepare(`SELECT COUNT(*) AS cnt FROM scheduled_wakeup ${where}`).get(...params) as
    | { cnt?: number }
    | undefined
  return Number(row?.cnt ?? 0)
}

export function listDueWakeups(db: Db, now: number, limit = 50): ScheduledWakeupRecord[] {
  const rows = db
    .prepare(
      "SELECT * FROM scheduled_wakeup WHERE status = 'pending' AND wake_at <= ? ORDER BY wake_at ASC LIMIT ?",
    )
    .all(now, limit) as unknown as RawWakeupRow[]
  return rows.map(rowToRecord)
}

export function markWakeupFired(db: Db, id: string, firedAt: number): boolean {
  const res = db
    .prepare(
      "UPDATE scheduled_wakeup SET status = 'fired', fired_at = ? WHERE id = ? AND status = 'pending'",
    )
    .run(firedAt, id)
  return Number(res.changes ?? 0) > 0
}
