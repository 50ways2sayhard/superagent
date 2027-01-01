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

/**
 * Computes the exclusive UTF-8 lexicographic upper bound for a key prefix.
 * Normalizes any lone UTF-16 surrogates to U+FFFD to match SQLite's UTF-8 text
 * encoding. Returns `undefined` for an empty prefix or one consisting solely of
 * U+10FFFF code points.
 */
export function prefixUpperBound(prefix: string): string | undefined {
  const chars = Array.from(prefix, (ch) => {
    const cp = ch.codePointAt(0)!
    return cp >= 0xd800 && cp <= 0xdfff ? '\uFFFD' : ch
  })
  for (let i = chars.length - 1; i >= 0; i--) {
    const cp = chars[i]!.codePointAt(0)!
    if (cp >= 0x10ffff) continue
    let next = cp + 1
    if (next >= 0xd800 && next <= 0xdfff) next = 0xe000
    return chars.slice(0, i).join('') + String.fromCodePoint(next)
  }
  return undefined
}

const PREFIX_UNION_CHUNK_SIZE = 200

export function listStateByPrefix(db: Db, prefix: string): { key: string; value: string }[] {
  if (prefix.length === 0) {
    const rows = db.prepare('SELECT key, value FROM hub_state').all() as unknown as {
      key: string
      value: string
    }[]
    return rows.map((r) => ({ key: r.key, value: r.value }))
  }
  const upper = prefixUpperBound(prefix)
  const rows = (upper !== undefined
    ? db.prepare('SELECT key, value FROM hub_state WHERE key >= ? AND key < ?').all(prefix, upper)
    : db.prepare('SELECT key, value FROM hub_state WHERE key >= ?').all(prefix)) as unknown as {
    key: string
    value: string
  }[]
  return rows.map((r) => ({ key: r.key, value: r.value }))
}

export function listStateByPrefixes(db: Db, prefixes: readonly string[]): Map<string, string> {
  const unique = [...new Set(prefixes.filter(Boolean))].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0))
  const out = new Map<string, string>()
  if (unique.length === 0) return out

  const minimal: string[] = []
  for (const prefix of unique) {
    const prev = minimal[minimal.length - 1]
    if (prev !== undefined && prefix.startsWith(prev)) continue
    minimal.push(prefix)
  }

  for (let i = 0; i < minimal.length; i += PREFIX_UNION_CHUNK_SIZE) {
    const chunk = minimal.slice(i, i + PREFIX_UNION_CHUNK_SIZE)
    const branches: string[] = []
    const params: string[] = []
    for (const prefix of chunk) {
      const upper = prefixUpperBound(prefix)
      if (upper !== undefined) {
        branches.push('SELECT key, value FROM hub_state WHERE key >= ? AND key < ?')
        params.push(prefix, upper)
      } else {
        branches.push('SELECT key, value FROM hub_state WHERE key >= ?')
        params.push(prefix)
      }
    }
    const rows = db.prepare(branches.join(' UNION ALL ')).all(...params) as unknown as {
      key: string
      value: string
    }[]
    for (const r of rows) {
      out.set(r.key, r.value)
    }
  }
  return out
}

export function deleteStateByPrefix(db: Db, prefix: string): number {
  if (prefix.length === 0) {
    return Number(db.prepare('DELETE FROM hub_state').run().changes)
  }
  const upper = prefixUpperBound(prefix)
  return Number(
    (upper !== undefined
      ? db.prepare('DELETE FROM hub_state WHERE key >= ? AND key < ?').run(prefix, upper)
      : db.prepare('DELETE FROM hub_state WHERE key >= ?').run(prefix)
    ).changes,
  )
}
