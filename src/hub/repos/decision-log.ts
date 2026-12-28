import type { Db } from '../store/db.ts'

export type DecisionLogKind = 'decided' | 'wont_do'

export const DECISION_LOG_KINDS: readonly DecisionLogKind[] = ['decided', 'wont_do']

export interface DecisionLogEntry {
  id: number
  kind: DecisionLogKind
  topic: string
  quote: string
  by: string
  scope?: string
  ticketId?: string
  at: number
}

type DecisionLogRow = {
  id: number
  kind: DecisionLogKind
  topic: string
  quote: string
  by_login: string
  scope: string | null
  ticket_id: string | null
  created_at: number
}

function rowToEntry(r: DecisionLogRow): DecisionLogEntry {
  return {
    id: r.id,
    kind: r.kind,
    topic: r.topic,
    quote: r.quote,
    by: r.by_login,
    ...(r.scope ? { scope: r.scope } : {}),
    ...(r.ticket_id ? { ticketId: r.ticket_id } : {}),
    at: r.created_at,
  }
}

export function insertDecisionLog(
  db: Db,
  input: {
    kind: DecisionLogKind
    topic: string
    quote: string
    by: string
    scope?: string
    ticketId?: string
    at: number
  },
): DecisionLogEntry {
  const res = db
    .prepare(
      'INSERT INTO decision_log (kind, topic, quote, by_login, scope, ticket_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
    )
    .run(
      input.kind,
      input.topic,
      input.quote,
      input.by,
      input.scope ?? null,
      input.ticketId ?? null,
      input.at,
    )
  return {
    id: Number(res.lastInsertRowid),
    kind: input.kind,
    topic: input.topic,
    quote: input.quote,
    by: input.by,
    ...(input.scope ? { scope: input.scope } : {}),
    ...(input.ticketId ? { ticketId: input.ticketId } : {}),
    at: input.at,
  }
}

export function listAllDecisionLog(db: Db): DecisionLogEntry[] {
  const rows = db
    .prepare(
      'SELECT id, kind, topic, quote, by_login, scope, ticket_id, created_at FROM decision_log ORDER BY id',
    )
    .all() as unknown as DecisionLogRow[]
  return rows.map(rowToEntry)
}

export function getDecisionLogById(db: Db, id: number): DecisionLogEntry | undefined {
  const row = db
    .prepare(
      'SELECT id, kind, topic, quote, by_login, scope, ticket_id, created_at FROM decision_log WHERE id = ?',
    )
    .get(id) as DecisionLogRow | undefined
  return row ? rowToEntry(row) : undefined
}

export function updateDecisionLogRow(
  db: Db,
  id: number,
  patch: { kind: DecisionLogKind; topic: string; quote: string; scope: string | null },
): void {
  db.prepare('UPDATE decision_log SET kind = ?, topic = ?, quote = ?, scope = ? WHERE id = ?').run(
    patch.kind,
    patch.topic,
    patch.quote,
    patch.scope,
    id,
  )
}

export function deleteDecisionLogRow(db: Db, id: number): boolean {
  return db.prepare('DELETE FROM decision_log WHERE id = ?').run(id).changes > 0
}
