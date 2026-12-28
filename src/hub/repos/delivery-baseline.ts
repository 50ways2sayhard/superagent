import type { Db } from '../store/db.ts'

export interface DeliveryBaselineRow {
  entryKey: string
  fingerprint: string
  updatedAt: number
}

export function listDeliveryBaseline(db: Db, sessionKey: string): Map<string, DeliveryBaselineRow> {
  const rows = db
    .prepare(
      'SELECT entry_key, fingerprint, updated_at FROM session_delivery_baseline WHERE session_key = ?',
    )
    .all(sessionKey) as unknown as { entry_key: string; fingerprint: string; updated_at: number }[]
  const map = new Map<string, DeliveryBaselineRow>()
  for (const r of rows) {
    map.set(r.entry_key, {
      entryKey: r.entry_key,
      fingerprint: r.fingerprint,
      updatedAt: r.updated_at,
    })
  }
  return map
}

export function hasDeliveryBaseline(db: Db, sessionKey: string): boolean {
  return !!db
    .prepare('SELECT 1 FROM session_delivery_baseline WHERE session_key = ? LIMIT 1')
    .get(sessionKey)
}

export function getMaxDeliveryBaselineUpdatedAt(db: Db, sessionKey: string): number {
  const row = db
    .prepare(
      'SELECT COALESCE(MAX(updated_at), 0) AS maxAt FROM session_delivery_baseline WHERE session_key = ?',
    )
    .get(sessionKey) as { maxAt: number } | undefined
  return typeof row?.maxAt === 'number' ? row.maxAt : 0
}

export function upsertDeliveryBaselineEntries(
  db: Db,
  sessionKey: string,
  entries: readonly { entryKey: string; fingerprint: string }[],
  at: number,
  guardPreparedAt?: number,
): void {
  if (entries.length === 0) return
  if (guardPreparedAt === undefined) {
    const stmt = db.prepare(
      `INSERT INTO session_delivery_baseline (session_key, entry_key, fingerprint, updated_at)
       VALUES (?, ?, ?, ?)
       ON CONFLICT (session_key, entry_key) DO UPDATE SET
         fingerprint = excluded.fingerprint,
         updated_at = excluded.updated_at`,
    )
    for (const e of entries) {
      stmt.run(sessionKey, e.entryKey, e.fingerprint, at)
    }
    return
  }
  const stmt = db.prepare(
    `INSERT INTO session_delivery_baseline (session_key, entry_key, fingerprint, updated_at)
     VALUES (?, ?, ?, ?)
     ON CONFLICT (session_key, entry_key) DO UPDATE SET
       fingerprint = excluded.fingerprint,
       updated_at = excluded.updated_at
     WHERE session_delivery_baseline.updated_at <= ?`,
  )
  for (const e of entries) {
    stmt.run(sessionKey, e.entryKey, e.fingerprint, at, guardPreparedAt)
  }
}

export function deleteDeliveryBaselineEntries(
  db: Db,
  sessionKey: string,
  entryKeys: readonly string[],
  guardPreparedAt?: number,
): void {
  if (entryKeys.length === 0) return
  if (guardPreparedAt === undefined) {
    const stmt = db.prepare(
      'DELETE FROM session_delivery_baseline WHERE session_key = ? AND entry_key = ?',
    )
    for (const key of entryKeys) {
      stmt.run(sessionKey, key)
    }
    return
  }
  const stmt = db.prepare(
    'DELETE FROM session_delivery_baseline WHERE session_key = ? AND entry_key = ? AND updated_at <= ?',
  )
  for (const key of entryKeys) {
    stmt.run(sessionKey, key, guardPreparedAt)
  }
}

export function clearDeliveryBaseline(db: Db, sessionKey: string): number {
  return Number(
    db.prepare('DELETE FROM session_delivery_baseline WHERE session_key = ?').run(sessionKey)
      .changes,
  )
}

export function replaceDeliveryBaseline(
  db: Db,
  sessionKey: string,
  entries: readonly { entryKey: string; fingerprint: string }[],
  at: number,
): void {
  clearDeliveryBaseline(db, sessionKey)
  upsertDeliveryBaselineEntries(db, sessionKey, entries, at)
}
