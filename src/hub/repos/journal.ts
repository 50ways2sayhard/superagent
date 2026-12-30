import type { Db } from '../store/db.ts'
import { forEachStringIdChunk } from './sql.ts'

export type FeedbackLabel = 'correct' | 'false_wake' | 'missed_wake' | 'bad_output'

export const FEEDBACK_LABELS: readonly FeedbackLabel[] = [
  'correct',
  'false_wake',
  'missed_wake',
  'bad_output',
]

export interface JournalEntryRecord {
  seq: number
  at: number
  kind: string
  triggerId?: string
  ticketId?: string
  assignmentId?: string
  ref?: string
  data: Record<string, any>
}

export interface TicketJournalEntry {
  seq: number
  at: number
  kind: string
  assignmentId?: string
  ref?: string
  data: Record<string, unknown>
}

type FullJournalRow = {
  seq: number
  at: number
  kind: string
  trigger_id: string | null
  ticket_id: string | null
  assignment_id: string | null
  ref: string | null
  data: string
}

function mapFullJournalRow(r: FullJournalRow): JournalEntryRecord {
  return {
    seq: r.seq,
    at: r.at,
    kind: r.kind,
    ...(r.trigger_id ? { triggerId: r.trigger_id } : {}),
    ...(r.ticket_id ? { ticketId: r.ticket_id } : {}),
    ...(r.assignment_id ? { assignmentId: r.assignment_id } : {}),
    ...(r.ref ? { ref: r.ref } : {}),
    data: JSON.parse(r.data) as Record<string, any>,
  }
}

type TicketJournalRow = {
  seq: number
  at: number
  kind: string
  assignment_id: string | null
  ref: string | null
  data: string
}

function parseJsonObject(raw: string): Record<string, unknown> {
  try {
    const parsed = JSON.parse(raw) as unknown
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
      return parsed as Record<string, unknown>
    }
  } catch {
    // ignore malformed json
  }
  return {}
}

export function insertJournalEntry(
  db: Db,
  entry: {
    at: number
    kind: string
    triggerId?: string | null
    ticketId?: string | null
    assignmentId?: string | null
    ref?: string | number | null
    data: Record<string, unknown>
  },
): void {
  db.prepare(
    'INSERT INTO journal (at, kind, trigger_id, ticket_id, assignment_id, ref, data) VALUES (?, ?, ?, ?, ?, ?, ?)',
  ).run(
    entry.at,
    entry.kind,
    entry.triggerId ?? null,
    entry.ticketId ?? null,
    entry.assignmentId ?? null,
    entry.ref == null ? null : String(entry.ref),
    JSON.stringify(entry.data),
  )
}

export function maxJournalAtByTicket(db: Db, ticketIds?: readonly string[]): Map<string, number> {
  const map = new Map<string, number>()
  if (ticketIds !== undefined) {
    const unique = [...new Set(ticketIds.filter(Boolean))]
    if (unique.length === 0) return map
    for (let i = 0; i < unique.length; i += 500) {
      const chunk = unique.slice(i, i + 500)
      const placeholders = chunk.map(() => '?').join(', ')
      const rows = db
        .prepare(
          `SELECT ticket_id, MAX(at) AS at FROM journal WHERE ticket_id IN (${placeholders}) GROUP BY ticket_id`,
        )
        .all(...chunk) as unknown as { ticket_id: string; at: number | null }[]
      for (const r of rows) {
        if (typeof r.at === 'number') map.set(r.ticket_id, r.at)
      }
    }
    return map
  }
  const rows = db
    .prepare(
      'SELECT ticket_id, MAX(at) AS at FROM journal WHERE ticket_id IS NOT NULL GROUP BY ticket_id',
    )
    .all() as unknown as { ticket_id: string; at: number | null }[]
  for (const r of rows) {
    if (typeof r.at === 'number') map.set(r.ticket_id, r.at)
  }
  return map
}

export function listTicketJournalSince(
  db: Db,
  ticketId: string,
  sinceSeq: number,
  limit: number,
): TicketJournalEntry[] {
  const rows = db
    .prepare(
      'SELECT seq, at, kind, assignment_id, ref, data FROM journal WHERE ticket_id = ? AND seq > ? ORDER BY seq ASC LIMIT ?',
    )
    .all(ticketId, sinceSeq, limit) as unknown as TicketJournalRow[]
  return rows.map((r) => ({
    seq: r.seq,
    at: r.at,
    kind: r.kind,
    ...(r.assignment_id ? { assignmentId: r.assignment_id } : {}),
    ...(r.ref ? { ref: r.ref } : {}),
    data: parseJsonObject(r.data),
  }))
}

export function maxReferencedReportIdBeforeSeq(
  db: Db,
  ticketId: string,
  sinceSeq: number,
): number | undefined {
  const row = db
    .prepare(
      "SELECT MAX(CAST(json_extract(data, '$.reportId') AS INTEGER)) AS maxId FROM journal WHERE ticket_id = ? AND seq <= ? AND json_type(data, '$.reportId') IN ('integer', 'real')",
    )
    .get(ticketId, sinceSeq) as { maxId: number | null } | undefined
  return typeof row?.maxId === 'number' ? row.maxId : undefined
}

export function getJournalTimestampBySeq(db: Db, seq: number): number | undefined {
  const row = db.prepare('SELECT at FROM journal WHERE seq = ?').get(seq) as
    | { at: number }
    | undefined
  return row?.at
}

export function getLatestPlacementWaitingData(
  db: Db,
  assignmentId: string,
): { rejected?: { profileId?: string; reason: string }[]; reasons?: string[] } | undefined {
  const row = db
    .prepare(
      "SELECT data FROM journal WHERE kind = 'placement.waiting' AND assignment_id = ? ORDER BY seq DESC LIMIT 1",
    )
    .get(assignmentId) as { data: string } | undefined
  if (!row) return undefined
  return parseJsonObject(row.data) as {
    rejected?: { profileId?: string; reason: string }[]
    reasons?: string[]
  }
}

export function listLatestPlacementWaitingDataByAssignments(
  db: Db,
  assignmentIds: readonly string[],
): Map<string, { rejected?: { profileId?: string; reason: string }[]; reasons?: string[] }> {
  const unique = [...new Set(assignmentIds.filter(Boolean))]
  const out = new Map<
    string,
    { rejected?: { profileId?: string; reason: string }[]; reasons?: string[] }
  >()
  if (unique.length === 0) return out
  for (let i = 0; i < unique.length; i += 500) {
    const chunk = unique.slice(i, i + 500)
    const placeholders = chunk.map(() => '?').join(', ')
    const rows = db
      .prepare(
        `SELECT j.assignment_id, j.data
           FROM journal j
           JOIN (
             SELECT assignment_id, MAX(seq) AS max_seq
               FROM journal
              WHERE kind = 'placement.waiting'
                AND assignment_id IN (${placeholders})
              GROUP BY assignment_id
           ) latest ON latest.max_seq = j.seq`,
      )
      .all(...chunk) as unknown as { assignment_id: string; data: string }[]
    for (const r of rows) {
      out.set(
        r.assignment_id,
        parseJsonObject(r.data) as {
          rejected?: { profileId?: string; reason: string }[]
          reasons?: string[]
        },
      )
    }
  }
  return out
}

export function getLatestTicketEndedAt(db: Db, ticketId: string): number | undefined {
  const row = db
    .prepare(
      "SELECT at FROM journal WHERE ticket_id = ? AND kind = 'ticket.ended' ORDER BY seq DESC LIMIT 1",
    )
    .get(ticketId) as { at: number } | undefined
  return row?.at
}

export function listTicketAssignmentEndedData(db: Db, ticketId: string): Record<string, unknown>[] {
  const rows = db
    .prepare("SELECT data FROM journal WHERE ticket_id = ? AND kind = 'assignment.ended'")
    .all(ticketId) as unknown as { data: string }[]
  return rows.map((r) => parseJsonObject(r.data))
}

export function insertFeedback(
  db: Db,
  input: {
    triggerId: string
    ticketId?: string
    label: FeedbackLabel
    by: string
    note?: string
    at: number
  },
): void {
  db.prepare(
    'INSERT INTO feedback (trigger_id, ticket_id, label, by_login, note, at) VALUES (?, ?, ?, ?, ?, ?)',
  ).run(
    input.triggerId,
    input.ticketId ?? null,
    input.label,
    input.by,
    input.note ?? null,
    input.at,
  )
}

export function listFeedbackLabels(db: Db, triggerId: string): FeedbackLabel[] {
  const rows = db
    .prepare('SELECT label FROM feedback WHERE trigger_id = ? ORDER BY id')
    .all(triggerId) as unknown as {
    label: FeedbackLabel
  }[]
  return rows.map((r) => r.label)
}

export function listJournalByTrigger(
  db: Db,
  triggerId: string,
  opts?: { sinceSeq?: number },
): JournalEntryRecord[] {
  const rows = (opts?.sinceSeq !== undefined
    ? db
        .prepare('SELECT * FROM journal WHERE trigger_id = ? AND seq > ? ORDER BY seq')
        .all(triggerId, opts.sinceSeq)
    : db
        .prepare('SELECT * FROM journal WHERE trigger_id = ? ORDER BY seq')
        .all(triggerId)) as unknown as FullJournalRow[]
  return rows.map(mapFullJournalRow)
}

export function getLatestAssignmentEndedJournal(
  db: Db,
  assignmentId: string,
): JournalEntryRecord | null {
  const row = db
    .prepare(
      "SELECT * FROM journal WHERE kind = 'assignment.ended' AND assignment_id = ? ORDER BY seq DESC LIMIT 1",
    )
    .get(assignmentId) as FullJournalRow | undefined
  return row ? mapFullJournalRow(row) : null
}

export function getLatestAssignmentStartedJournal(
  db: Db,
  assignmentId: string,
): JournalEntryRecord | null {
  const row = db
    .prepare(
      "SELECT * FROM journal WHERE kind = 'assignment.started' AND assignment_id = ? ORDER BY seq DESC LIMIT 1",
    )
    .get(assignmentId) as FullJournalRow | undefined
  return row ? mapFullJournalRow(row) : null
}

export function listTicketTimelineJournal(
  db: Db,
  ticketId: string,
  opts?: { sinceSeq?: number },
): JournalEntryRecord[] {
  const rows = (opts?.sinceSeq !== undefined
    ? db
        .prepare(
          `SELECT * FROM journal
             WHERE (ticket_id = ?
                OR trigger_id IN (SELECT trigger_id FROM decision WHERE ticket_id = ?))
               AND seq > ?
             ORDER BY seq`,
        )
        .all(ticketId, ticketId, opts.sinceSeq)
    : db
        .prepare(
          `SELECT * FROM journal WHERE ticket_id = ?
               OR trigger_id IN (SELECT trigger_id FROM decision WHERE ticket_id = ?)
             ORDER BY seq`,
        )
        .all(ticketId, ticketId)) as unknown as FullJournalRow[]
  return rows.map(mapFullJournalRow)
}

export function findLatestFilteredTriggerJournal(
  db: Db,
  ref: string,
): { triggerId?: string; data: Record<string, any> } | undefined {
  const row = db
    .prepare(
      "SELECT trigger_id, data FROM journal WHERE kind = 'trigger.filtered' AND (trigger_id = ? OR json_extract(data, '$.url') = ?) ORDER BY seq DESC LIMIT 1",
    )
    .get(ref, ref) as { trigger_id: string | null; data: string } | undefined
  if (!row) return undefined
  return {
    ...(row.trigger_id ? { triggerId: row.trigger_id } : {}),
    data: JSON.parse(row.data) as Record<string, any>,
  }
}

export function getTicketCreatedTriggerId(db: Db, ticketId: string): string | undefined {
  const row = db
    .prepare(
      "SELECT trigger_id FROM journal WHERE kind = 'ticket.created' AND ticket_id = ? ORDER BY seq LIMIT 1",
    )
    .get(ticketId) as { trigger_id: string | null } | undefined
  return row?.trigger_id ?? undefined
}

export function listFannedOutTicketIds(db: Db, triggerId: string): string[] {
  const rows = db
    .prepare(
      "SELECT ticket_id FROM journal WHERE kind = 'trigger.fanned_out' AND trigger_id = ? ORDER BY seq",
    )
    .all(triggerId) as unknown as { ticket_id: string }[]
  return rows.map((r) => r.ticket_id)
}

export function listAssignmentEndedJournalRows(
  db: Db,
  ticketIds?: string | readonly string[],
): { ticketId: string | null; assignmentId: string | null; data: string }[] {
  type RawEnded = {
    seq?: number
    ticket_id: string | null
    assignment_id: string | null
    data: string
  }
  if (typeof ticketIds === 'string') {
    const rows = db
      .prepare(
        "SELECT ticket_id, assignment_id, data FROM journal WHERE kind = 'assignment.ended' AND ticket_id = ? ORDER BY seq",
      )
      .all(ticketIds) as unknown as RawEnded[]
    return rows.map((r) => ({ ticketId: r.ticket_id, assignmentId: r.assignment_id, data: r.data }))
  }
  if (ticketIds !== undefined) {
    const collected: (RawEnded & { seq: number })[] = []
    let chunkCount = 0
    forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
      chunkCount++
      const rows = db
        .prepare(
          `SELECT seq, ticket_id, assignment_id, data FROM journal WHERE kind = 'assignment.ended' AND ticket_id IN (${placeholders}) ORDER BY seq`,
        )
        .all(...chunk) as unknown as (RawEnded & { seq: number })[]
      collected.push(...rows)
    })
    if (chunkCount > 1) collected.sort((a, b) => a.seq - b.seq)
    return collected.map((r) => ({
      ticketId: r.ticket_id,
      assignmentId: r.assignment_id,
      data: r.data,
    }))
  }
  const rows = db
    .prepare(
      "SELECT ticket_id, assignment_id, data FROM journal WHERE kind = 'assignment.ended' ORDER BY seq",
    )
    .all() as unknown as RawEnded[]
  return rows.map((r) => ({ ticketId: r.ticket_id, assignmentId: r.assignment_id, data: r.data }))
}

export interface AssignmentEndedRow {
  seq: number
  ticketId: string | null
  assignmentId: string | null
  data: string
  sessionRef: string | null
}

export function listAssignmentEndedRowsSince(db: Db, afterSeq = 0): AssignmentEndedRow[] {
  const rows = db
    .prepare(
      `SELECT j.seq, j.ticket_id, j.assignment_id, j.data, a.session_ref
         FROM journal j
         LEFT JOIN assignment a ON a.id = j.assignment_id
        WHERE j.kind = 'assignment.ended'
          AND j.seq > ?
        ORDER BY j.seq ASC`,
    )
    .all(afterSeq) as unknown as {
    seq: number
    ticket_id: string | null
    assignment_id: string | null
    data: string
    session_ref: string | null
  }[]
  return rows.map((r) => ({
    seq: r.seq,
    ticketId: r.ticket_id,
    assignmentId: r.assignment_id,
    data: r.data,
    sessionRef: r.session_ref,
  }))
}

export function getLatestCumulativeSessionCostUsd(db: Db, sessionRef: string): number | undefined {
  const row = db
    .prepare(
      `SELECT j.data
         FROM assignment a
         CROSS JOIN journal j ON j.assignment_id = a.id
        WHERE j.kind = 'assignment.ended'
          AND a.session_ref = ?
          AND json_extract(j.data, '$.usage.cumulative') = 1
          AND json_extract(j.data, '$.usage.costUsd') IS NOT NULL
        ORDER BY j.seq DESC
        LIMIT 1`,
    )
    .get(sessionRef) as { data: string } | undefined
  if (!row) return undefined
  try {
    const parsed = JSON.parse(row.data) as { usage?: { costUsd?: unknown; cumulative?: unknown } }
    if (
      parsed.usage?.cumulative === true &&
      typeof parsed.usage.costUsd === 'number' &&
      Number.isFinite(parsed.usage.costUsd) &&
      parsed.usage.costUsd >= 0
    ) {
      return parsed.usage.costUsd
    }
  } catch {
    return undefined
  }
  return undefined
}

export function countJournalByKind(db: Db, kind: string): number {
  return (db.prepare('SELECT COUNT(*) AS n FROM journal WHERE kind = ?').get(kind) as { n: number })
    .n
}

export function countJournalByKinds(db: Db, kinds: readonly string[]): Record<string, number> {
  const out: Record<string, number> = {}
  const uniqueKinds: string[] = []
  for (const kind of kinds) {
    if (!(kind in out)) {
      out[kind] = 0
      uniqueKinds.push(kind)
    }
  }
  if (uniqueKinds.length === 0) return out
  const placeholders = uniqueKinds.map(() => '?').join(', ')
  const rows = db
    .prepare(
      `SELECT kind, COUNT(*) AS n FROM journal WHERE kind IN (${placeholders}) GROUP BY kind`,
    )
    .all(...uniqueKinds) as unknown as { kind: string; n: number }[]
  for (const row of rows) {
    out[row.kind] = row.n
  }
  return out
}

export function countAssignmentEndedErrors(db: Db): number {
  return (
    db
      .prepare(
        "SELECT COUNT(*) AS n FROM journal WHERE kind = 'assignment.ended' AND json_extract(data, '$.outcome') = 'error'",
      )
      .get() as { n: number }
  ).n
}

export function getMaxJournalAtForTicket(db: Db, ticketId: string): number | undefined {
  const row = db.prepare('SELECT MAX(at) AS at FROM journal WHERE ticket_id = ?').get(ticketId) as
    | { at: number | null }
    | undefined
  return typeof row?.at === 'number' ? row.at : undefined
}

export function getLatestStartedAssignee(
  db: Db,
  ticketId: string,
): { assigneeJson: string; kind: string } | undefined {
  const row = db
    .prepare(
      `SELECT json_extract(j.data, '$.assignee') AS assignee, x.role AS kind
         FROM journal j JOIN assignment x ON x.id = j.assignment_id
        WHERE j.kind = 'assignment.started' AND j.ticket_id = ? AND json_extract(j.data, '$.assignee') IS NOT NULL
        ORDER BY j.seq DESC LIMIT 1`,
    )
    .get(ticketId) as { assignee: string; kind: string } | undefined
  return row ? { assigneeJson: row.assignee, kind: row.kind } : undefined
}

export function listLatestStartedAssigneesByTicket(
  db: Db,
  ticketIds?: readonly string[],
): Map<string, { assigneeJson: string; kind: string }> {
  type RawAssigneeRow = { ticket_id: string; assignee: string; kind: string | null }
  const out = new Map<string, { assigneeJson: string; kind: string }>()
  const addRows = (rows: RawAssigneeRow[]) => {
    for (const r of rows) {
      if (r.kind !== null) {
        out.set(r.ticket_id, { assigneeJson: r.assignee, kind: r.kind })
      } else {
        // Rare edge case: latest assignment.started references a missing assignment row.
        // Fall back to the single-ticket inner-join query to preserve exact parity.
        const fallback = getLatestStartedAssignee(db, r.ticket_id)
        if (fallback) out.set(r.ticket_id, fallback)
      }
    }
  }
  if (ticketIds !== undefined) {
    forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
      const rows = db
        .prepare(
          `SELECT j.ticket_id,
                  json_extract(j.data, '$.assignee') AS assignee,
                  x.role AS kind
             FROM (
               SELECT ticket_id, MAX(seq) AS max_seq
                 FROM journal
                WHERE kind = 'assignment.started'
                  AND ticket_id IS NOT NULL
                  AND ticket_id IN (${placeholders})
                  AND json_extract(data, '$.assignee') IS NOT NULL
                GROUP BY ticket_id
             ) latest
             JOIN journal j ON j.seq = latest.max_seq
             LEFT JOIN assignment x ON x.id = j.assignment_id`,
        )
        .all(...chunk) as unknown as RawAssigneeRow[]
      addRows(rows)
    })
    return out
  }
  const rows = db
    .prepare(
      `SELECT j.ticket_id,
              json_extract(j.data, '$.assignee') AS assignee,
              x.role AS kind
         FROM (
           SELECT ticket_id, MAX(seq) AS max_seq
             FROM journal
            WHERE kind = 'assignment.started'
              AND ticket_id IS NOT NULL
              AND json_extract(data, '$.assignee') IS NOT NULL
            GROUP BY ticket_id
         ) latest
         JOIN journal j ON j.seq = latest.max_seq
         LEFT JOIN assignment x ON x.id = j.assignment_id`,
    )
    .all() as unknown as RawAssigneeRow[]
  addRows(rows)
  return out
}

export function getPlanEarliestExecJournalAt(db: Db, planId: number): number | undefined {
  const row = db
    .prepare(
      `SELECT MIN(at) AS at FROM journal
        WHERE json_extract(data, '$.planId') = ?
          AND kind IN ('plan.executed', 'plan.backlog_started', 'ticket.created')`,
    )
    .get(planId) as { at: number | null } | undefined
  return typeof row?.at === 'number' ? row.at : undefined
}

export function getPlanLatestCompletedJournalAt(db: Db, planId: number): number | undefined {
  const row = db
    .prepare(
      `SELECT MAX(at) AS at FROM journal
        WHERE json_extract(data, '$.planId') = ?
          AND kind = 'plan.status_changed'
          AND json_extract(data, '$.to') = 'completed'`,
    )
    .get(planId) as { at: number | null } | undefined
  return typeof row?.at === 'number' ? row.at : undefined
}

export function listPlanTimelineJournal(
  db: Db,
  planId: number,
  limit = 100,
): { seq: number; at: number; kind: string; ticketId?: string; data: Record<string, unknown> }[] {
  const rows = db
    .prepare(
      `SELECT seq, at, kind, ticket_id, data
         FROM journal
        WHERE json_extract(data, '$.planId') = ?
        ORDER BY seq DESC
        LIMIT ?`,
    )
    .all(planId, limit) as unknown as {
    seq: number
    at: number
    kind: string
    ticket_id: string | null
    data: string
  }[]
  return rows.reverse().map((r) => ({
    seq: r.seq,
    at: r.at,
    kind: r.kind,
    ...(r.ticket_id ? { ticketId: r.ticket_id } : {}),
    data: JSON.parse(r.data) as Record<string, unknown>,
  }))
}

export function getFirstPassReviewStats(db: Db): { total: number; approved: number } {
  const row = db
    .prepare(
      `SELECT COUNT(*) AS total,
              COALESCE(SUM(CASE WHEN json_extract(data, '$.verdict') = 'approve' THEN 1 ELSE 0 END), 0) AS approved
         FROM journal
        WHERE kind = 'review.verdict'
          AND CAST(json_extract(data, '$.round') AS INTEGER) = 1`,
    )
    .get() as { total: number; approved: number } | undefined
  return {
    total: row?.total ?? 0,
    approved: row?.approved ?? 0,
  }
}
