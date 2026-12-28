import type { Db } from '../store/db.ts'
import { forEachStringIdChunk } from './sql.ts'

export function tableExists(db: Db, tableName: string): boolean {
  return !!db
    .prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1")
    .get(tableName)
}

export function getState(db: Db, key: string): string | undefined {
  const row = db.prepare('SELECT value FROM hub_state WHERE key = ?').get(key) as
    | { value: string }
    | undefined
  return row?.value
}

export function getStatesByKeys(db: Db, keys: readonly string[]): Map<string, string> {
  const out = new Map<string, string>()
  forEachStringIdChunk(keys, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT key, value FROM hub_state WHERE key IN (${placeholders})`)
      .all(...chunk) as unknown as { key: string; value: string }[]
    for (const r of rows) {
      out.set(r.key, r.value)
    }
  })
  return out
}

export function hasState(db: Db, key: string): boolean {
  return !!db.prepare('SELECT 1 FROM hub_state WHERE key = ?').get(key)
}

export function getStateJson<T>(db: Db, key: string): T | undefined {
  const raw = getState(db, key)
  if (raw === undefined) return undefined
  try {
    return JSON.parse(raw) as T
  } catch {
    return undefined
  }
}

export function setState(db: Db, key: string, value: string): void {
  db.prepare(
    'INSERT INTO hub_state (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value',
  ).run(key, value)
}

export function setStateJson(db: Db, key: string, value: unknown): void {
  setState(db, key, JSON.stringify(value))
}

export function setStateIfAbsent(db: Db, key: string, value: string): boolean {
  return (
    db.prepare('INSERT OR IGNORE INTO hub_state (key, value) VALUES (?, ?)').run(key, value)
      .changes > 0
  )
}

export function deleteState(db: Db, key: string): boolean {
  return db.prepare('DELETE FROM hub_state WHERE key = ?').run(key).changes > 0
}

export function deleteStates(db: Db, keys: readonly string[]): number {
  if (keys.length === 0) return 0
  const placeholders = keys.map(() => '?').join(', ')
  return Number(
    db.prepare(`DELETE FROM hub_state WHERE key IN (${placeholders})`).run(...keys).changes,
  )
}

export function escapeLikePrefix(prefix: string): string {
  return `${prefix.replace(/[\\%_]/g, '\\$&')}%`
}

export function listStateByPrefix(db: Db, prefix: string): { key: string; value: string }[] {
  const rows = db
    .prepare("SELECT key, value FROM hub_state WHERE key LIKE ? ESCAPE '\\'")
    .all(escapeLikePrefix(prefix)) as unknown as { key: string; value: string }[]
  return rows.map((r) => ({ key: r.key, value: r.value }))
}

export function listStateByPrefixes(db: Db, prefixes: readonly string[]): Map<string, string> {
  const unique = [...new Set(prefixes.filter(Boolean))]
  const out = new Map<string, string>()
  if (unique.length === 0) return out
  const where = unique.map(() => "key LIKE ? ESCAPE '\\'").join(' OR ')
  const rows = db
    .prepare(`SELECT key, value FROM hub_state WHERE ${where}`)
    .all(...unique.map(escapeLikePrefix)) as unknown as { key: string; value: string }[]
  for (const r of rows) {
    out.set(r.key, r.value)
  }
  return out
}

export function deleteStateByPrefix(db: Db, prefix: string): number {
  return Number(
    db.prepare("DELETE FROM hub_state WHERE key LIKE ? ESCAPE '\\'").run(escapeLikePrefix(prefix))
      .changes,
  )
}
