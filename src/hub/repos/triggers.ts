import type { Trigger } from '../../domain/trigger.ts'
import type { Db } from '../store/db.ts'
import { escapeLikePrefix } from './kv.ts'
import {
  actorTextPairKey,
  forEachActorTextPairChunk,
  forEachStringIdChunk,
  type ActorTextPair,
} from './sql.ts'

export function getTriggerRecord(
  db: Db,
  triggerId: string,
): { disposition: string; trigger: Trigger | null } | undefined {
  const row = db.prepare('SELECT disposition, data FROM trigger WHERE id = ?').get(triggerId) as
    | { disposition: string; data: string }
    | undefined
  if (!row) return undefined
  let trigger: Trigger | null = null
  try {
    trigger = JSON.parse(row.data) as Trigger
  } catch {
    trigger = null
  }
  return { disposition: row.disposition, trigger }
}

export function hasQueuedHandbackTrigger(db: Db, sourceTicketId: string): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM trigger WHERE disposition = 'queued' AND json_extract(data, '$.meta.handbackFrom') = ? LIMIT 1",
    )
    .get(sourceTicketId)
}

export function listQueuedHandbackTicketIds(db: Db): Set<string> {
  const rows = db
    .prepare(
      "SELECT DISTINCT json_extract(data, '$.meta.handbackFrom') AS ticket_id FROM trigger WHERE disposition = 'queued' AND json_extract(data, '$.meta.handbackFrom') IS NOT NULL",
    )
    .all() as unknown as { ticket_id: string }[]
  return new Set(rows.map((r) => r.ticket_id))
}

export function findLatestDecisionRef(
  db: Db,
  ref: string,
): { triggerId: string; ticketId?: string } | undefined {
  const byTrigger = db
    .prepare(
      'SELECT trigger_id, ticket_id FROM decision WHERE trigger_id = ? ORDER BY id DESC LIMIT 1',
    )
    .get(ref) as { trigger_id: string; ticket_id: string | null } | undefined
  if (byTrigger) {
    return {
      triggerId: byTrigger.trigger_id,
      ...(byTrigger.ticket_id ? { ticketId: byTrigger.ticket_id } : {}),
    }
  }
  const byTicket = db
    .prepare(
      'SELECT trigger_id, ticket_id FROM decision WHERE ticket_id = ? ORDER BY id DESC LIMIT 1',
    )
    .get(ref) as { trigger_id: string; ticket_id: string | null } | undefined
  if (byTicket) {
    return {
      triggerId: byTicket.trigger_id,
      ...(byTicket.ticket_id ? { ticketId: byTicket.ticket_id } : {}),
    }
  }
  return undefined
}

export function triggerExists(db: Db, triggerId: string): boolean {
  return !!db.prepare('SELECT 1 FROM trigger WHERE id = ?').get(triggerId)
}

export function loadTriggerById(db: Db, triggerId: string): Trigger {
  const row = db.prepare('SELECT data FROM trigger WHERE id = ?').get(triggerId) as { data: string }
  return JSON.parse(row.data) as Trigger
}

export function insertTriggerRow(
  db: Db,
  input: {
    id: string
    threadId: string
    trigger: Trigger
    disposition: string
    reason: string | null
    receivedAt: number
  },
): void {
  db.prepare(
    'INSERT INTO trigger (id, thread_id, data, disposition, reason, received_at) VALUES (?, ?, ?, ?, ?, ?)',
  ).run(
    input.id,
    input.threadId,
    JSON.stringify(input.trigger),
    input.disposition,
    input.reason,
    input.receivedAt,
  )
}

export function getTriggerDisposition(db: Db, triggerId: string): string | undefined {
  const row = db.prepare('SELECT disposition FROM trigger WHERE id = ?').get(triggerId) as
    | { disposition: string }
    | undefined
  return row?.disposition
}

export function updateTriggerDisposition(
  db: Db,
  triggerId: string,
  disposition: string,
  opts?: { reason?: string; onlyIfQueued?: boolean },
): void {
  const where = opts?.onlyIfQueued ? "id = ? AND disposition = 'queued'" : 'id = ?'
  if (opts?.reason !== undefined) {
    db.prepare(`UPDATE trigger SET disposition = ?, reason = ? WHERE ${where}`).run(
      disposition,
      opts.reason,
      triggerId,
    )
  } else {
    db.prepare(`UPDATE trigger SET disposition = ? WHERE ${where}`).run(disposition, triggerId)
  }
}

export function insertDecisionRow(
  db: Db,
  input: {
    triggerId: string
    threadId: string
    strength: string
    basis: string
    decision: string
    note: string | null
    ticketId: string | null
    policyVersion: string
    candidate: unknown
    at: number
  },
): void {
  db.prepare(
    'INSERT INTO decision (trigger_id, thread_id, strength, basis, decision, note, ticket_id, policy_version, candidate, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
  ).run(
    input.triggerId,
    input.threadId,
    input.strength,
    input.basis,
    input.decision,
    input.note,
    input.ticketId,
    input.policyVersion,
    JSON.stringify(input.candidate),
    input.at,
  )
}

export function findLatestTriggerByPrefix(
  db: Db,
  prefix: string,
): { id: string; receivedAt: number } | undefined {
  const row = db
    .prepare(
      "SELECT id, received_at FROM trigger WHERE id LIKE ? ESCAPE '\\' ORDER BY received_at DESC LIMIT 1",
    )
    .get(escapeLikePrefix(prefix)) as { id: string; received_at: number } | undefined
  return row ? { id: row.id, receivedAt: row.received_at } : undefined
}

export function findLatestTicketIdForTriggerDecision(
  db: Db,
  triggerId: string,
): string | undefined {
  const row = db
    .prepare(
      'SELECT ticket_id FROM decision WHERE trigger_id = ? AND ticket_id IS NOT NULL ORDER BY id DESC LIMIT 1',
    )
    .get(triggerId) as { ticket_id: string } | undefined
  return row?.ticket_id
}

export function listLatestTicketIdsByTriggerDecisions(
  db: Db,
  triggerIds: readonly string[],
): Map<string, string> {
  const out = new Map<string, string>()
  forEachStringIdChunk(triggerIds, (chunk, placeholders) => {
    const rows = db
      .prepare(
        `SELECT trigger_id, ticket_id FROM decision WHERE trigger_id IN (${placeholders}) AND ticket_id IS NOT NULL ORDER BY id DESC`,
      )
      .all(...chunk) as unknown as { trigger_id: string; ticket_id: string }[]
    for (const r of rows) {
      if (!out.has(r.trigger_id)) out.set(r.trigger_id, r.ticket_id)
    }
  })
  return out
}

export function listLatestTicketIdsByDecisionActorTextPairs(
  db: Db,
  pairs: readonly ActorTextPair[],
): Map<string, string> {
  const out = new Map<string, string>()
  const bestIdByKey = new Map<string, number>()
  forEachActorTextPairChunk(pairs, (_chunk, valuesSql, params) => {
    const rows = db
      .prepare(
        `WITH pairs(author, text) AS (VALUES ${valuesSql})
         SELECT pairs.author, pairs.text, decision.ticket_id, decision.id
           FROM pairs
           JOIN decision
             ON decision.ticket_id IS NOT NULL
            AND json_extract(decision.candidate, '$.actor') = pairs.author
            AND json_extract(decision.candidate, '$.text') = pairs.text`,
      )
      .all(...params) as unknown as {
      author: string
      text: string
      ticket_id: string
      id: number
    }[]
    for (const r of rows) {
      const key = actorTextPairKey(r.author, r.text)
      const prevId = bestIdByKey.get(key)
      if (prevId === undefined || r.id > prevId) {
        bestIdByKey.set(key, r.id)
        out.set(key, r.ticket_id)
      }
    }
  })
  return out
}

export function findTriggerByIdOrUrl(
  db: Db,
  ref: string,
): { id: string; disposition: string; reason: string | null } | undefined {
  const row = db
    .prepare(
      "SELECT id, disposition, reason FROM trigger WHERE id = ? OR json_extract(data, '$.meta.url') = ? LIMIT 1",
    )
    .get(ref, ref) as { id: string; disposition: string; reason: string | null } | undefined
  return row ? { id: row.id, disposition: row.disposition, reason: row.reason } : undefined
}

export function getTriggerSummary(
  db: Db,
  triggerId: string,
): { id: string; disposition: string; reason: string | null } | undefined {
  const row = db
    .prepare('SELECT id, disposition, reason FROM trigger WHERE id = ?')
    .get(triggerId) as { id: string; disposition: string; reason: string | null } | undefined
  return row ? { id: row.id, disposition: row.disposition, reason: row.reason } : undefined
}

export function getTriggerDataAndReceivedAt(
  db: Db,
  triggerId: string,
  opts?: { excludeImages?: boolean },
): { data: string; receivedAt: number; imageCount?: number } | undefined {
  if (opts?.excludeImages) {
    const row = db
      .prepare(
        "SELECT json_remove(data, '$.meta.images') AS data, CASE WHEN json_type(data, '$.meta.images') = 'array' THEN json_array_length(json_extract(data, '$.meta.images')) ELSE 0 END AS image_count, received_at FROM trigger WHERE id = ?",
      )
      .get(triggerId) as { data: string; image_count: number; received_at: number } | undefined
    return row
      ? {
          data: row.data,
          receivedAt: row.received_at,
          ...(row.image_count > 0 ? { imageCount: row.image_count } : {}),
        }
      : undefined
  }
  const row = db.prepare('SELECT data, received_at FROM trigger WHERE id = ?').get(triggerId) as
    | { data: string; received_at: number }
    | undefined
  return row ? { data: row.data, receivedAt: row.received_at } : undefined
}

export function countTriggersByDisposition(db: Db): Record<string, number> {
  const rows = db
    .prepare(
      'SELECT disposition, COUNT(*) AS n FROM trigger GROUP BY disposition ORDER BY disposition',
    )
    .all() as unknown as { disposition: string; n: number }[]
  const dispositions: Record<string, number> = {}
  for (const r of rows) dispositions[r.disposition] = r.n
  return dispositions
}

export function getLatestDecisionForTrigger(
  db: Db,
  triggerId: string,
): { decision: string; note: string | null; ticketId: string | null } | undefined {
  const row = db
    .prepare(
      'SELECT decision, note, ticket_id FROM decision WHERE trigger_id = ? ORDER BY id DESC LIMIT 1',
    )
    .get(triggerId) as
    | { decision: string; note: string | null; ticket_id: string | null }
    | undefined
  return row ? { decision: row.decision, note: row.note, ticketId: row.ticket_id } : undefined
}

export function listAllDecisionRows(db: Db): {
  triggerId: string
  threadId: string
  strength: string
  basis: string
  decision: string
  note?: string
  ticketId?: string
  policyVersion: string
  candidate: unknown
  at: number
}[] {
  const rows = db.prepare('SELECT * FROM decision ORDER BY id').all() as unknown as {
    trigger_id: string
    thread_id: string
    strength: string
    basis: string
    decision: string
    note: string | null
    ticket_id: string | null
    policy_version: string
    candidate: string
    at: number
  }[]
  return rows.map((r) => ({
    triggerId: r.trigger_id,
    threadId: r.thread_id,
    strength: r.strength,
    basis: r.basis,
    decision: r.decision,
    ...(r.note ? { note: r.note } : {}),
    ...(r.ticket_id ? { ticketId: r.ticket_id } : {}),
    policyVersion: r.policy_version,
    candidate: JSON.parse(r.candidate) as unknown,
    at: r.at,
  }))
}

export function findTicketIdByDecisionActorText(
  db: Db,
  author: string,
  text: string,
): string | undefined {
  const row = db
    .prepare(
      "SELECT ticket_id FROM decision WHERE ticket_id IS NOT NULL AND json_extract(candidate, '$.actor') = ? AND json_extract(candidate, '$.text') = ? ORDER BY id DESC LIMIT 1",
    )
    .get(author, text) as { ticket_id: string } | undefined
  return row?.ticket_id
}

export function getLatestDecisionNoteForTicket(db: Db, ticketId: string): string | undefined {
  const row = db
    .prepare(
      'SELECT note FROM decision WHERE ticket_id = ? AND note IS NOT NULL ORDER BY id DESC LIMIT 1',
    )
    .get(ticketId) as { note: string | null } | undefined
  return row?.note ?? undefined
}

export function listRecentThreadTriggers(db: Db, threadId: string, limit: number): Trigger[] {
  const rows = db
    .prepare('SELECT data FROM trigger WHERE thread_id = ? ORDER BY received_at DESC LIMIT ?')
    .all(threadId, limit) as unknown as { data: string }[]
  return rows.map((r) => JSON.parse(r.data) as Trigger).reverse()
}

export function getLatestThreadTrigger(
  db: Db,
  threadId: string,
): { id: string; trigger: Trigger } | undefined {
  const row = db
    .prepare('SELECT id, data FROM trigger WHERE thread_id = ? ORDER BY received_at DESC LIMIT 1')
    .get(threadId) as { id: string; data: string } | undefined
  if (!row) return undefined
  return { id: row.id, trigger: JSON.parse(row.data) as Trigger }
}

export function listRecentQueuedTriggersForThread(
  db: Db,
  threadId: string,
  limit: number,
): { id: string; data: string }[] {
  const rows = db
    .prepare(
      "SELECT id, data FROM trigger WHERE thread_id = ? AND disposition = 'queued' ORDER BY received_at DESC LIMIT ?",
    )
    .all(threadId, limit) as unknown as { id: string; data: string }[]
  return rows.map((r) => ({ id: r.id, data: r.data }))
}

export function getTriggerActorLogin(db: Db, triggerId: string): string | undefined {
  const row = db
    .prepare(
      "SELECT CASE WHEN json_valid(data) THEN json_extract(data, '$.actor.login') END AS login FROM trigger WHERE id = ?",
    )
    .get(triggerId) as { login: unknown } | undefined
  return typeof row?.login === 'string' ? row.login : undefined
}

export function listTriggerActorLoginsByIds(
  db: Db,
  triggerIds: readonly string[],
): Map<string, string> {
  const out = new Map<string, string>()
  forEachStringIdChunk(triggerIds, (chunk, placeholders) => {
    const rows = db
      .prepare(
        `SELECT id, CASE WHEN json_valid(data) THEN json_extract(data, '$.actor.login') END AS login FROM trigger WHERE id IN (${placeholders})`,
      )
      .all(...chunk) as unknown as { id: string; login: unknown }[]
    for (const r of rows) {
      if (typeof r.login === 'string') out.set(r.id, r.login)
    }
  })
  return out
}
