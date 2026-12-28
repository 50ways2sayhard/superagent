// Decision log (`decision_log`, §5.3, §11, §13): human rulings ("decided" or "wont_do") with the
// person's exact words and date. Injected into Agent context (`context.json`) as data so agents
// act on settled decisions and do not re-ask or revive rejected work.
import type { ContextItem } from '../../protocol/assignment.ts'
import { journal } from '../store/journal.ts'
import {
  DECISION_LOG_KINDS,
  deleteDecisionLogRow,
  getDecisionLogById,
  insertDecisionLog,
  listAllDecisionLog,
  updateDecisionLogRow,
  type DecisionLogEntry,
  type DecisionLogKind,
} from '../repos/decision-log.ts'
import { tx, type Db } from '../store/db.ts'

export { DECISION_LOG_KINDS, type DecisionLogEntry, type DecisionLogKind }

export function recordDecisionLog(
  c: { db: Db; now: () => number; log?: (e: Record<string, unknown>) => void },
  input: {
    kind: DecisionLogKind
    topic: string
    quote: string
    by: string
    scope?: string
    ticketId?: string
  },
): DecisionLogEntry {
  return tx(c.db, () => {
    const at = c.now()
    const entry = insertDecisionLog(c.db, { ...input, at })
    journal(
      c,
      'decision_log.recorded',
      { ...(input.ticketId ? { ticketId: input.ticketId } : {}), ref: `D-${entry.id}` },
      {
        id: entry.id,
        kind: input.kind,
        topic: input.topic,
        by: input.by,
        ...(input.scope ? { scope: input.scope } : {}),
      },
    )
    return entry
  })
}

export function listDecisionLog(
  db: Db,
  filter?: { scope?: string; topic?: string },
): DecisionLogEntry[] {
  return listAllDecisionLog(db).filter((r) => {
    if (
      filter?.scope !== undefined &&
      r.scope !== undefined &&
      !scopeMatches(r.scope, filter.scope)
    )
      return false
    if (filter?.topic && !r.topic.toLowerCase().includes(filter.topic.toLowerCase())) return false
    return true
  })
}

// Standing rulings applicable to a Ticket's scope, formatted as untrusted data items for `context.json`.
export function decisionLogContext(db: Db, scope?: string): ContextItem[] {
  const entries = listDecisionLog(db, { scope })
  return entries.map((e) => ({
    source: 'decision_log',
    author: e.by,
    url: `superagent://decision-log/${e.id}`,
    title: `[${e.kind}] ${e.topic} (${new Date(e.at).toISOString().slice(0, 10)})`,
    text: e.quote,
  }))
}

export function updateDecisionLog(
  c: { db: Db; now: () => number; log?: (e: Record<string, unknown>) => void },
  id: number,
  input: {
    kind?: DecisionLogKind
    topic?: string
    quote?: string
    scope?: string | null
    by: string
  },
): DecisionLogEntry | null {
  return tx(c.db, () => {
    const existing = getDecisionLogById(c.db, id)
    if (!existing) return null
    const kind = input.kind ?? existing.kind
    const topic = input.topic !== undefined ? input.topic : existing.topic
    const quote = input.quote !== undefined ? input.quote : existing.quote
    const scope = input.scope !== undefined ? input.scope : (existing.scope ?? null)
    updateDecisionLogRow(c.db, id, { kind, topic, quote, scope })
    journal(
      c,
      'decision_log.updated',
      { ...(existing.ticketId ? { ticketId: existing.ticketId } : {}), ref: `D-${id}` },
      { id, kind, topic, by: input.by, ...(scope ? { scope } : {}) },
    )
    return {
      id,
      kind,
      topic,
      quote,
      by: existing.by,
      ...(scope ? { scope } : {}),
      ...(existing.ticketId ? { ticketId: existing.ticketId } : {}),
      at: existing.at,
    }
  })
}

export function deleteDecisionLog(
  c: { db: Db; now: () => number; log?: (e: Record<string, unknown>) => void },
  id: number,
  by: string,
): boolean {
  return tx(c.db, () => {
    const existing = getDecisionLogById(c.db, id)
    if (!existing) return false
    if (deleteDecisionLogRow(c.db, id)) {
      journal(
        c,
        'decision_log.deleted',
        { ...(existing.ticketId ? { ticketId: existing.ticketId } : {}), ref: `D-${id}` },
        { id, by },
      )
      return true
    }
    return false
  })
}

function scopeMatches(pattern: string, value: string): boolean {
  return pattern.endsWith('*') ? value.startsWith(pattern.slice(0, -1)) : pattern === value
}
