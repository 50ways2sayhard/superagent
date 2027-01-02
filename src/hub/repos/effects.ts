import type { ChannelAddress } from '../../domain/trigger.ts'
import type { Db } from '../store/db.ts'

export const EFFECT_PRIORITY = {
  human: 0,
  normal: 10,
  background: 20,
} as const

export interface DueEffectRow {
  id: number
  kind: string
  payload: string
  attempts: number
  priority: number
}

export interface DueOutboxRow {
  id: number
  ticketId: string | null
  address: string
  body: string
  attempts: number
}

export function insertEffect(
  db: Db,
  kind: string,
  payload: unknown,
  nextAt: number,
  priority: number = EFFECT_PRIORITY.normal,
): number {
  return Number(
    db
      .prepare('INSERT INTO effect (kind, payload, next_at, priority) VALUES (?, ?, ?, ?)')
      .run(kind, JSON.stringify(payload), nextAt, priority).lastInsertRowid,
  )
}

export function insertOutbox(
  db: Db,
  ticketId: string | null,
  address: ChannelAddress,
  body: string,
  nextAt: number,
): number {
  return Number(
    db
      .prepare('INSERT INTO outbox (ticket_id, address, body, next_at) VALUES (?, ?, ?, ?)')
      .run(ticketId, JSON.stringify(address), body, nextAt).lastInsertRowid,
  )
}

export function listDueEffects(db: Db, now: number, onlyKinds?: string[]): DueEffectRow[] {
  const rows = db
    .prepare(
      `SELECT id, kind, payload, attempts, priority FROM effect
        WHERE done = 0
          AND next_at <= ?
          AND (claim_id IS NULL OR claim_lease_until IS NULL OR claim_lease_until <= ?)
        ORDER BY priority ASC, id ASC`,
    )
    .all(now, now) as unknown as DueEffectRow[]
  return rows
    .filter((r) => !onlyKinds || onlyKinds.includes(r.kind))
    .map((r) => ({
      id: r.id,
      kind: r.kind,
      payload: r.payload,
      attempts: r.attempts,
      priority: r.priority,
    }))
}

export function hasDueHumanEffect(db: Db, now: number, excludeIds?: readonly number[]): boolean {
  if (!excludeIds || excludeIds.length === 0) {
    return !!db
      .prepare(
        `SELECT 1 FROM effect
          WHERE done = 0
            AND next_at <= ?
            AND priority <= ?
            AND (claim_id IS NULL OR claim_lease_until IS NULL OR claim_lease_until <= ?)
          LIMIT 1`,
      )
      .get(now, EFFECT_PRIORITY.human, now)
  }
  const placeholders = excludeIds.map(() => '?').join(', ')
  return !!db
    .prepare(
      `SELECT 1 FROM effect
        WHERE done = 0
          AND next_at <= ?
          AND priority <= ?
          AND (claim_id IS NULL OR claim_lease_until IS NULL OR claim_lease_until <= ?)
          AND id NOT IN (${placeholders})
        LIMIT 1`,
    )
    .get(now, EFFECT_PRIORITY.human, now, ...excludeIds)
}

export function claimEffects(
  db: Db,
  ids: readonly number[],
  claimId: string,
  now: number,
  leaseUntil: number,
): number[] {
  if (ids.length === 0) return []
  const stmt = db.prepare(
    `UPDATE effect SET claim_id = ?, claim_lease_until = ?
      WHERE id = ?
        AND done = 0
        AND (claim_id IS NULL OR claim_lease_until IS NULL OR claim_lease_until <= ?)`,
  )
  const claimed: number[] = []
  for (const id of ids) {
    const res = stmt.run(claimId, leaseUntil, id, now)
    if (res.changes > 0) claimed.push(id)
  }
  return claimed
}

export function deferRelayEffects(
  db: Db,
  items: { id: number; reportId?: number }[],
  deferUntil: number,
  deadlineFloor: number,
): void {
  if (items.length === 0) return
  const updRelay = db.prepare(
    "UPDATE effect SET next_at = ?, payload = json_set(payload, '$.deferred', 1) WHERE id = ? AND done = 0",
  )
  const updDeadline = db.prepare(
    "UPDATE effect SET next_at = MAX(next_at, ?) WHERE kind = 'relay_deadline' AND done = 0 AND json_extract(payload, '$.reportId') = ?",
  )
  for (const item of items) {
    updRelay.run(deferUntil, item.id)
    if (item.reportId !== undefined) updDeadline.run(deadlineFloor, item.reportId)
  }
}

export function markEffectDone(db: Db, id: number): void {
  db.prepare(
    'UPDATE effect SET done = 1, attempts = attempts + 1, claim_id = NULL, claim_lease_until = NULL WHERE id = ?',
  ).run(id)
}

export function markEffectFailed(
  db: Db,
  id: number,
  opts: { giveUp: boolean; attempts: number; nextAt: number; lastError: string },
): void {
  db.prepare(
    'UPDATE effect SET done = ?, attempts = ?, next_at = ?, last_error = ?, claim_id = NULL, claim_lease_until = NULL WHERE id = ?',
  ).run(opts.giveUp ? -1 : 0, opts.attempts, opts.nextAt, opts.lastError, id)
}

export function renewEffectClaims(
  db: Db,
  ids: readonly number[],
  claimId: string,
  leaseUntil: number,
): number {
  if (ids.length === 0) return 0
  const stmt = db.prepare(
    'UPDATE effect SET claim_lease_until = ? WHERE id = ? AND claim_id = ? AND done = 0',
  )
  let renewed = 0
  for (const id of ids) {
    renewed += Number(stmt.run(leaseUntil, id, claimId).changes)
  }
  return renewed
}

export function releaseEffectClaims(db: Db, ids: readonly number[], claimId: string): void {
  if (ids.length === 0) return
  const stmt = db.prepare(
    'UPDATE effect SET claim_id = NULL, claim_lease_until = NULL WHERE id = ? AND claim_id = ? AND done = 0',
  )
  for (const id of ids) stmt.run(id, claimId)
}

export function reclaimAllActiveEffectClaims(db: Db): number {
  return Number(
    db
      .prepare(
        'UPDATE effect SET claim_id = NULL, claim_lease_until = NULL WHERE done = 0 AND (claim_id IS NOT NULL OR claim_lease_until IS NOT NULL)',
      )
      .run().changes,
  )
}

export function hasPendingRelayOrDeadlineForReport(db: Db, reportId: number): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM effect WHERE done = 0 AND kind IN ('relay', 'relay_deadline') AND json_extract(payload, '$.reportId') = ? LIMIT 1",
    )
    .get(reportId)
}

export function hasPendingRoleCardEffect(db: Db, ticketId: string): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM effect WHERE kind = 'role_card' AND done = 0 AND json_extract(payload, '$.ticketId') = ? LIMIT 1",
    )
    .get(ticketId)
}

export function listPendingRoleCardTicketIds(db: Db): Set<string> {
  const rows = db
    .prepare(
      "SELECT DISTINCT json_extract(payload, '$.ticketId') AS ticket_id FROM effect WHERE kind = 'role_card' AND done = 0 AND json_extract(payload, '$.ticketId') IS NOT NULL",
    )
    .all() as unknown as { ticket_id: string }[]
  return new Set(rows.map((r) => r.ticket_id))
}

export function hasPendingRoleFollowupEffect(db: Db, ticketId: string): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM effect WHERE kind = 'role_card' AND done = 0 AND json_extract(payload, '$.ticketId') = ? AND json_extract(payload, '$.kind') = 'followup'",
    )
    .get(ticketId)
}

export function hasPendingCancelForScope(
  db: Db,
  ticketId: string,
  sessionRef: string | null,
): boolean {
  if (sessionRef) {
    return !!db
      .prepare(
        `SELECT 1
           FROM effect e
           JOIN assignment a ON a.id = json_extract(e.payload, '$.assignmentId')
          WHERE e.kind = 'cancel'
            AND e.done = 0
            AND (a.ticket_id = ? OR a.session_ref = ?)
          LIMIT 1`,
      )
      .get(ticketId, sessionRef)
  }
  return !!db
    .prepare(
      `SELECT 1
         FROM effect e
         JOIN assignment a ON a.id = json_extract(e.payload, '$.assignmentId')
        WHERE e.kind = 'cancel'
          AND e.done = 0
          AND a.ticket_id = ?
        LIMIT 1`,
    )
    .get(ticketId)
}

export function hasOtherPendingRelayOrEval(db: Db, excludeTicketId: string): boolean {
  return !!db
    .prepare(
      `SELECT 1 FROM effect
        WHERE done = 0
          AND (
            kind = 'eval'
            OR (kind = 'relay' AND COALESCE(json_extract(payload, '$.ticketId'), '') != ?)
          )
        LIMIT 1`,
    )
    .get(excludeTicketId)
}

export function earliestPendingRelayAt(db: Db): number | undefined {
  const row = db
    .prepare("SELECT MIN(next_at) AS minAt FROM effect WHERE kind = 'relay' AND done = 0")
    .get() as { minAt: number | null } | undefined
  return typeof row?.minAt === 'number' ? row.minAt : undefined
}

export function supersedePendingRelayEffects(db: Db, ticketId: string): number[] {
  const rows = db
    .prepare(
      `SELECT id, payload FROM effect
        WHERE kind IN ('relay', 'relay_deadline')
          AND done = 0
          AND json_extract(payload, '$.ticketId') = ?`,
    )
    .all(ticketId) as unknown as { id: number; payload: string }[]
  if (rows.length === 0) return []
  const seenReportIds = new Set<number>()
  const doneStmt = db.prepare('UPDATE effect SET done = 1 WHERE id = ?')
  for (const row of rows) {
    doneStmt.run(row.id)
    try {
      const parsed = JSON.parse(row.payload) as { reportId?: number }
      if (typeof parsed.reportId === 'number') seenReportIds.add(parsed.reportId)
    } catch {
      // ignore malformed payload
    }
  }
  return [...seenReportIds]
}

export function completeRelayDeadlineForReport(db: Db, reportId: number): void {
  db.prepare(
    "UPDATE effect SET done = 1 WHERE kind = 'relay_deadline' AND done = 0 AND json_extract(payload, '$.reportId') = ?",
  ).run(reportId)
}

export function cancelPendingLaterEffect(db: Db, ticketId: string, key: string): void {
  db.prepare(
    "UPDATE effect SET done = 1 WHERE kind = 'internal' AND done = 0 AND json_extract(payload, '$.kind') = 'later' AND json_extract(payload, '$.ticketId') = ? AND json_extract(payload, '$.key') = ?",
  ).run(ticketId, key)
}

export function cancelPendingEffectsForTicket(
  db: Db,
  ticketId: string,
  kinds: readonly string[],
): void {
  if (kinds.length === 0) return
  const placeholders = kinds.map(() => '?').join(', ')
  db.prepare(
    `UPDATE effect SET done = 1 WHERE done = 0 AND kind IN (${placeholders}) AND json_extract(payload, '$.ticketId') = ?`,
  ).run(...kinds, ticketId)
}

export function wakeDeferredRelays(db: Db, now: number): void {
  db.prepare(
    "UPDATE effect SET next_at = ? WHERE kind = 'relay' AND done = 0 AND json_extract(payload, '$.deferred') = 1 AND next_at > ?",
  ).run(now, now)
}

export function countDeadEffects(db: Db): number {
  return (db.prepare('SELECT COUNT(*) n FROM effect WHERE done = -1').get() as { n: number }).n
}

export function retryDeadEffect(db: Db, id: number, nextAt: number): boolean {
  return (
    db.prepare('UPDATE effect SET done = 0, next_at = ? WHERE id = ? AND done = -1').run(nextAt, id)
      .changes > 0
  )
}

export function dismissDeadEffect(db: Db, id: number): boolean {
  return db.prepare('UPDATE effect SET done = 1 WHERE id = ? AND done = -1').run(id).changes > 0
}

export function listDueOutbox(db: Db, now: number): DueOutboxRow[] {
  const rows = db
    .prepare(
      'SELECT id, ticket_id, address, body, attempts FROM outbox WHERE sent = 0 AND next_at <= ? ORDER BY id',
    )
    .all(now) as unknown as {
    id: number
    ticket_id: string | null
    address: string
    body: string
    attempts: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    ticketId: r.ticket_id,
    address: r.address,
    body: r.body,
    attempts: r.attempts,
  }))
}

export function markOutboxSent(db: Db, id: number): void {
  db.prepare('UPDATE outbox SET sent = 1, attempts = attempts + 1 WHERE id = ?').run(id)
}

export function markOutboxFailed(
  db: Db,
  id: number,
  opts: { giveUp: boolean; attempts: number; nextAt: number; lastError: string },
): void {
  db.prepare(
    'UPDATE outbox SET sent = ?, attempts = ?, next_at = ?, last_error = ? WHERE id = ?',
  ).run(opts.giveUp ? -1 : 0, opts.attempts, opts.nextAt, opts.lastError, id)
}

export function countDeadOutbox(db: Db): number {
  return (db.prepare('SELECT COUNT(*) n FROM outbox WHERE sent = -1').get() as { n: number }).n
}

export function retryDeadOutbox(db: Db, id: number, nextAt: number): boolean {
  return (
    db.prepare('UPDATE outbox SET sent = 0, next_at = ? WHERE id = ? AND sent = -1').run(nextAt, id)
      .changes > 0
  )
}

export function dismissDeadOutbox(db: Db, id: number): boolean {
  return db.prepare('UPDATE outbox SET sent = 1 WHERE id = ? AND sent = -1').run(id).changes > 0
}

export function listDeadEffects(
  db: Db,
): { id: number; kind: string; payload: string; lastError: string }[] {
  const rows = db
    .prepare('SELECT id, kind, payload, last_error FROM effect WHERE done = -1 ORDER BY id')
    .all() as unknown as { id: number; kind: string; payload: string; last_error: string }[]
  return rows.map((r) => ({ id: r.id, kind: r.kind, payload: r.payload, lastError: r.last_error }))
}

export function listDeadOutbox(
  db: Db,
): { id: number; ticketId: string | null; lastError: string }[] {
  const rows = db
    .prepare('SELECT id, ticket_id, last_error FROM outbox WHERE sent = -1 ORDER BY id')
    .all() as unknown as { id: number; ticket_id: string | null; last_error: string }[]
  return rows.map((r) => ({ id: r.id, ticketId: r.ticket_id, lastError: r.last_error }))
}

export function getDeadEffectById(
  db: Db,
  id: number,
): { id: number; kind: string; lastError: string | null } | undefined {
  const row = db
    .prepare('SELECT id, kind, last_error FROM effect WHERE id = ? AND done = -1')
    .get(id) as { id: number; kind: string; last_error: string | null } | undefined
  return row ? { id: row.id, kind: row.kind, lastError: row.last_error } : undefined
}

export function getDeadOutboxById(
  db: Db,
  id: number,
): { id: number; lastError: string | null } | undefined {
  const row = db.prepare('SELECT id, last_error FROM outbox WHERE id = ? AND sent = -1').get(id) as
    | { id: number; last_error: string | null }
    | undefined
  return row ? { id: row.id, lastError: row.last_error } : undefined
}

export function getLatestEvalFailureError(db: Db, triggerId: string): string | undefined {
  const row = db
    .prepare(
      "SELECT last_error FROM effect WHERE kind = 'eval' AND done = -1 AND json_extract(payload, '$.triggerId') = ? ORDER BY id DESC LIMIT 1",
    )
    .get(triggerId) as { last_error: string | null } | undefined
  return row?.last_error ?? undefined
}

export function getNextPendingRetryEffect(
  db: Db,
  ticketId: string,
): { nextAt: number; afterId: string | null } | undefined {
  const row = db
    .prepare(
      "SELECT next_at, json_extract(payload, '$.after') AS afterId FROM effect WHERE kind = 'retry' AND done = 0 AND json_extract(payload, '$.ticketId') = ? ORDER BY next_at LIMIT 1",
    )
    .get(ticketId) as { next_at: number; afterId: string | null } | undefined
  return row ? { nextAt: row.next_at, afterId: row.afterId } : undefined
}

export function listNextPendingRetryEffectsByTicket(
  db: Db,
): Map<string, { nextAt: number; afterId: string | null; retryAttempt?: number }> {
  const rows = db
    .prepare(
      `SELECT json_extract(e.payload, '$.ticketId') AS ticket_id,
              e.next_at,
              json_extract(e.payload, '$.after') AS after_id,
              a.attempt AS after_attempt
         FROM effect e
         LEFT JOIN assignment a ON a.id = json_extract(e.payload, '$.after')
        WHERE e.kind = 'retry' AND e.done = 0 AND json_extract(e.payload, '$.ticketId') IS NOT NULL
        ORDER BY e.next_at ASC, e.id ASC`,
    )
    .all() as unknown as {
    ticket_id: string
    next_at: number
    after_id: string | null
    after_attempt: number | null
  }[]
  const out = new Map<string, { nextAt: number; afterId: string | null; retryAttempt?: number }>()
  for (const r of rows) {
    if (out.has(r.ticket_id)) continue
    out.set(r.ticket_id, {
      nextAt: r.next_at,
      afterId: r.after_id,
      ...(typeof r.after_attempt === 'number' ? { retryAttempt: r.after_attempt } : {}),
    })
  }
  return out
}

export function listPendingTicketBoardEffects(db: Db): {
  pendingRoleCardTickets: Set<string>
  retryEffects: Map<string, { nextAt: number; afterId: string | null; retryAttempt?: number }>
} {
  const rows = db
    .prepare(
      `SELECT e.kind,
              json_extract(e.payload, '$.ticketId') AS ticket_id,
              e.next_at,
              json_extract(e.payload, '$.after') AS after_id,
              a.attempt AS after_attempt
         FROM effect e
         LEFT JOIN assignment a ON e.kind = 'retry' AND a.id = json_extract(e.payload, '$.after')
        WHERE e.kind IN ('role_card', 'retry')
          AND e.done = 0
          AND json_extract(e.payload, '$.ticketId') IS NOT NULL
        ORDER BY e.next_at ASC, e.id ASC`,
    )
    .all() as unknown as {
    kind: string
    ticket_id: string
    next_at: number
    after_id: string | null
    after_attempt: number | null
  }[]
  const pendingRoleCardTickets = new Set<string>()
  const retryEffects = new Map<
    string,
    { nextAt: number; afterId: string | null; retryAttempt?: number }
  >()
  for (const r of rows) {
    if (r.kind === 'role_card') {
      pendingRoleCardTickets.add(r.ticket_id)
    } else if (r.kind === 'retry' && !retryEffects.has(r.ticket_id)) {
      retryEffects.set(r.ticket_id, {
        nextAt: r.next_at,
        afterId: r.after_id,
        ...(typeof r.after_attempt === 'number' ? { retryAttempt: r.after_attempt } : {}),
      })
    }
  }
  return { pendingRoleCardTickets, retryEffects }
}

export function hasPendingRetryEffect(db: Db, ticketId: string): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM effect WHERE kind = 'retry' AND done = 0 AND json_extract(payload, '$.ticketId') = ?",
    )
    .get(ticketId)
}

export function listSentOutboxForTicket(
  db: Db,
  ticketId: string,
  opts?: { afterId?: number; limitDesc?: number; limit?: number },
): { id: number; body: string; at: number }[] {
  type RawOutbox = { id: number; body: string; at: number }
  if (typeof opts?.limitDesc === 'number') {
    const rows = db
      .prepare(
        'SELECT id, body, next_at AS at FROM outbox WHERE ticket_id = ? AND sent = 1 ORDER BY id DESC LIMIT ?',
      )
      .all(ticketId, opts.limitDesc) as unknown as RawOutbox[]
    return rows.reverse().map((r) => ({ id: r.id, body: r.body, at: r.at }))
  }
  const hasLimit = typeof opts?.limit === 'number' && Number.isFinite(opts.limit) && opts.limit > 0
  const limitClause = hasLimit ? ' LIMIT ?' : ''
  const limitParam = hasLimit ? [Math.floor(opts.limit!)] : []
  const rows =
    typeof opts?.afterId === 'number'
      ? (db
          .prepare(
            `SELECT id, body, next_at AS at FROM outbox WHERE ticket_id = ? AND sent = 1 AND id > ? ORDER BY id${limitClause}`,
          )
          .all(ticketId, opts.afterId, ...limitParam) as unknown as RawOutbox[])
      : (db
          .prepare(
            `SELECT id, body, next_at AS at FROM outbox WHERE ticket_id = ? AND sent = 1 ORDER BY id${limitClause}`,
          )
          .all(ticketId, ...limitParam) as unknown as RawOutbox[])
  return rows.map((r) => ({ id: r.id, body: r.body, at: r.at }))
}

export function hasUnsentOutboxOrRelayForTicket(db: Db, ticketId: string): boolean {
  return !!(
    db.prepare('SELECT 1 FROM outbox WHERE ticket_id = ? AND sent = 0').get(ticketId) ||
    db
      .prepare(
        "SELECT 1 FROM effect WHERE kind = 'relay_deadline' AND done = 0 AND json_extract(payload, '$.ticketId') = ? AND NOT EXISTS (SELECT 1 FROM hub_state WHERE key = 'report_delivered:' || json_extract(payload, '$.reportId'))",
      )
      .get(ticketId)
  )
}

export function hasPendingPlanCardEffect(db: Db, planId: number): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM effect WHERE kind = 'plan_card' AND done = 0 AND json_extract(payload, '$.planId') = ? LIMIT 1",
    )
    .get(planId)
}

export function listPendingPlanCardPlanIds(db: Db): Set<number> {
  const rows = db
    .prepare(
      "SELECT DISTINCT json_extract(payload, '$.planId') AS plan_id FROM effect WHERE kind = 'plan_card' AND done = 0 AND json_extract(payload, '$.planId') IS NOT NULL",
    )
    .all() as unknown as { plan_id: number | string }[]
  const out = new Set<number>()
  for (const r of rows) {
    const n = Number(r.plan_id)
    if (Number.isInteger(n)) out.add(n)
  }
  return out
}

export function listSentOutboxBodies(db: Db): string[] {
  const rows = db
    .prepare('SELECT body FROM outbox WHERE sent = 1 ORDER BY id ASC')
    .all() as unknown as { body: string }[]
  const out: string[] = []
  for (const row of rows) {
    const trimmed = typeof row.body === 'string' ? row.body.trim() : ''
    if (trimmed) out.push(trimmed)
  }
  return out
}
