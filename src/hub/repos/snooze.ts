import type { Db } from '../store/db.ts'
import { tableExists } from './kv.ts'

/** Materialized integer enum stored in `attention_snooze.target_kind`. */
export const SNOOZE_TARGET_CODE = {
  ticket: 0,
  plan: 1,
  question: 2,
} as const

export type SnoozeTargetKind = keyof typeof SNOOZE_TARGET_CODE
export type SnoozeTargetCode = (typeof SNOOZE_TARGET_CODE)[SnoozeTargetKind]

const CODE_TO_TARGET_KIND: Record<number, SnoozeTargetKind> = {
  0: 'ticket',
  1: 'plan',
  2: 'question',
}

export interface SnoozeEntryView {
  targetKind: SnoozeTargetKind
  targetId: string
  snoozedUntil: number
  snoozedBy: string
  createdAt: number
}

type SnoozeRow = {
  target_kind: number
  target_id: string
  snoozed_until: number
  snoozed_by: string
  created_at: number
}

type SnoozeKeyRow = {
  target_kind: number
  target_id: string
}

export function isSnoozeTargetKind(raw: unknown): raw is SnoozeTargetKind {
  return raw === 'ticket' || raw === 'plan' || raw === 'question'
}

export function snoozeTargetToCode(kind: SnoozeTargetKind): SnoozeTargetCode {
  return SNOOZE_TARGET_CODE[kind]
}

export function snoozeTargetFromCode(code: number): SnoozeTargetKind | undefined {
  return CODE_TO_TARGET_KIND[code]
}

const snoozeTableCache = new WeakMap<Db, boolean>()

export function hasSnoozeTable(db: Db): boolean {
  const cached = snoozeTableCache.get(db)
  if (cached !== undefined) return cached
  const exists = tableExists(db, 'attention_snooze')
  snoozeTableCache.set(db, exists)
  return exists
}

export function listActiveSnoozeMap(db: Db, now: number): Map<string, number> {
  const map = new Map<string, number>()
  if (!hasSnoozeTable(db)) return map
  const rows = db
    .prepare(
      'SELECT target_kind, target_id, snoozed_until FROM attention_snooze WHERE snoozed_until > ?',
    )
    .all(now) as unknown as { target_kind: number; target_id: string; snoozed_until: number }[]
  for (const r of rows) {
    const kind = snoozeTargetFromCode(r.target_kind)
    if (!kind) continue
    map.set(`${kind}:${r.target_id}`, r.snoozed_until)
  }
  return map
}

export function findActiveSnoozeUntil(
  db: Db,
  now: number,
  targetKind: SnoozeTargetKind,
  canonicalTargetId: string,
): number | undefined {
  if (!hasSnoozeTable(db)) return undefined
  const row = db
    .prepare(
      'SELECT snoozed_until FROM attention_snooze WHERE target_kind = ? AND target_id = ? AND snoozed_until > ?',
    )
    .get(snoozeTargetToCode(targetKind), canonicalTargetId, now) as
    | { snoozed_until: number }
    | undefined
  return row?.snoozed_until
}

export function listActiveSnoozeRows(
  db: Db,
  now: number,
  targetKind?: SnoozeTargetKind,
): SnoozeEntryView[] {
  if (!hasSnoozeTable(db)) return []
  const rows = targetKind
    ? (db
        .prepare(
          'SELECT target_kind, target_id, snoozed_until, snoozed_by, created_at FROM attention_snooze WHERE snoozed_until > ? AND target_kind = ? ORDER BY snoozed_until ASC, target_id ASC',
        )
        .all(now, snoozeTargetToCode(targetKind)) as unknown as SnoozeRow[])
    : (db
        .prepare(
          'SELECT target_kind, target_id, snoozed_until, snoozed_by, created_at FROM attention_snooze WHERE snoozed_until > ? ORDER BY snoozed_until ASC, target_kind ASC, target_id ASC',
        )
        .all(now) as unknown as SnoozeRow[])

  const out: SnoozeEntryView[] = []
  for (const r of rows) {
    const kind = snoozeTargetFromCode(r.target_kind)
    if (!kind) continue
    out.push({
      targetKind: kind,
      targetId: r.target_id,
      snoozedUntil: r.snoozed_until,
      snoozedBy: r.snoozed_by,
      createdAt: r.created_at,
    })
  }
  return out
}

export function upsertSnooze(db: Db, entry: SnoozeEntryView): void {
  db.prepare(
    `INSERT INTO attention_snooze (target_kind, target_id, snoozed_until, snoozed_by, created_at)
     VALUES (?, ?, ?, ?, ?)
     ON CONFLICT(target_kind, target_id)
     DO UPDATE SET snoozed_until = excluded.snoozed_until,
                   snoozed_by = excluded.snoozed_by,
                   created_at = excluded.created_at`,
  ).run(
    snoozeTargetToCode(entry.targetKind),
    entry.targetId,
    entry.snoozedUntil,
    entry.snoozedBy,
    entry.createdAt,
  )
}

export function deleteSnooze(
  db: Db,
  targetKind: SnoozeTargetKind,
  canonicalTargetId: string,
): boolean {
  if (!hasSnoozeTable(db)) return false
  return (
    db
      .prepare('DELETE FROM attention_snooze WHERE target_kind = ? AND target_id = ?')
      .run(snoozeTargetToCode(targetKind), canonicalTargetId).changes > 0
  )
}

export function listExpiredSnoozeKeys(
  db: Db,
  now: number,
): { targetKind: SnoozeTargetKind; targetId: string }[] {
  if (!hasSnoozeTable(db)) return []
  const rows = db
    .prepare('SELECT target_kind, target_id FROM attention_snooze WHERE snoozed_until <= ?')
    .all(now) as unknown as SnoozeKeyRow[]
  const out: { targetKind: SnoozeTargetKind; targetId: string }[] = []
  for (const r of rows) {
    const targetKind = snoozeTargetFromCode(r.target_kind)
    if (!targetKind) continue
    out.push({ targetKind, targetId: r.target_id })
  }
  return out
}

export function deleteExpiredSnoozes(db: Db, now: number): number {
  if (!hasSnoozeTable(db)) return 0
  return Number(
    db.prepare('DELETE FROM attention_snooze WHERE snoozed_until <= ?').run(now).changes,
  )
}
