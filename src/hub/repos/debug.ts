// Read-only diagnostic SQLite queries encapsulated inside `src/hub/repos/`.
// Never exposes `user.token_hash` or mutates any table.
import type { Db } from '../store/db.ts'
import { escapeLikePrefix } from './kv.ts'
import { forEachStringIdChunk } from './sql.ts'

export type QueueStateFilter = 'pending' | 'retrying' | 'dead' | 'all'

export interface DebugJournalFilter {
  kind?: string
  kindPrefix?: string
  ticketId?: string
  triggerId?: string
  assignmentId?: string
  sinceMs?: number
  untilMs?: number
  afterSeq?: number
  limit: number
}

export interface DebugJournalRow {
  seq: number
  at: number
  kind: string
  triggerId?: string
  ticketId?: string
  assignmentId?: string
  ref?: string
  data: Record<string, unknown>
}

export interface DebugTriggerFilter {
  disposition?: string
  source?: string
  threadId?: string
  sinceMs?: number
  untilMs?: number
  limit: number
}

export interface DebugTriggerRow {
  id: string
  threadId: string
  disposition: string
  reason?: string
  receivedAt: number
  data: string
  decision?: {
    decision: string
    strength: string
    basis: string
    note?: string
    ticketId?: string
    at: number
  }
}

export interface DebugEffectRow {
  id: number
  kind: string
  payload: string
  attempts: number
  nextAt: number
  done: number
  state: 'pending' | 'retrying' | 'dead'
  lastError?: string
}

export interface DebugOutboxRow {
  id: number
  ticketId?: string
  address: string
  body: string
  attempts: number
  nextAt: number
  sent: number
  state: 'pending' | 'retrying' | 'dead'
  lastError?: string
}

export interface DebugQueueCounts {
  pending: number
  retrying: number
  dead: number
}

export interface DebugAssignmentRecord {
  id: string
  ticketId: string
  status: string
  role: string
  prompt: string
  context: string
  sessionRef?: string
  accepted: boolean
  attempt: number
  depth: number
  failure?: string
  endedReason?: string
  createdAt: number
}

export interface DebugReportRecord {
  id: number
  ticketId: string
  assignmentId: string
  status: string
  origin?: string
  data: string
  at: number
}

function parseJsonSafe(raw: string): Record<string, unknown> {
  try {
    const v = JSON.parse(raw) as unknown
    if (v && typeof v === 'object' && !Array.isArray(v)) return v as Record<string, unknown>
  } catch {
    // ignore malformed json
  }
  return {}
}

export function queryJournalDebug(
  db: Db,
  filter: DebugJournalFilter,
): { total: number; entries: DebugJournalRow[] } {
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (filter.kind) {
    clauses.push('kind = ?')
    params.push(filter.kind)
  }
  if (filter.kindPrefix) {
    clauses.push("kind LIKE ? ESCAPE '\\'")
    params.push(escapeLikePrefix(filter.kindPrefix))
  }
  if (filter.ticketId) {
    clauses.push('ticket_id = ?')
    params.push(filter.ticketId)
  }
  if (filter.triggerId) {
    clauses.push('trigger_id = ?')
    params.push(filter.triggerId)
  }
  if (filter.assignmentId) {
    clauses.push('assignment_id = ?')
    params.push(filter.assignmentId)
  }
  if (typeof filter.sinceMs === 'number') {
    clauses.push('at >= ?')
    params.push(filter.sinceMs)
  }
  if (typeof filter.untilMs === 'number') {
    clauses.push('at <= ?')
    params.push(filter.untilMs)
  }
  if (typeof filter.afterSeq === 'number') {
    clauses.push('seq > ?')
    params.push(filter.afterSeq)
  }
  const where = clauses.length > 0 ? `WHERE ${clauses.join(' AND ')}` : ''
  const total = (
    db.prepare(`SELECT COUNT(*) AS n FROM journal ${where}`).get(...params) as { n: number }
  ).n
  const order = typeof filter.afterSeq === 'number' ? 'ORDER BY seq ASC' : 'ORDER BY seq DESC'
  const rows = db
    .prepare(
      `SELECT seq, at, kind, trigger_id, ticket_id, assignment_id, ref, data FROM journal ${where} ${order} LIMIT ?`,
    )
    .all(...params, filter.limit) as unknown as {
    seq: number
    at: number
    kind: string
    trigger_id: string | null
    ticket_id: string | null
    assignment_id: string | null
    ref: string | null
    data: string
  }[]
  const entries = rows.map((r) => ({
    seq: r.seq,
    at: r.at,
    kind: r.kind,
    ...(r.trigger_id ? { triggerId: r.trigger_id } : {}),
    ...(r.ticket_id ? { ticketId: r.ticket_id } : {}),
    ...(r.assignment_id ? { assignmentId: r.assignment_id } : {}),
    ...(r.ref ? { ref: r.ref } : {}),
    data: parseJsonSafe(r.data),
  }))
  return { total, entries }
}

export function queryTriggersDebug(
  db: Db,
  filter: DebugTriggerFilter,
): { total: number; items: DebugTriggerRow[] } {
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (filter.disposition) {
    clauses.push('t.disposition = ?')
    params.push(filter.disposition)
  }
  if (filter.source) {
    clauses.push("json_extract(t.data, '$.source') = ?")
    params.push(filter.source)
  }
  if (filter.threadId) {
    clauses.push('t.thread_id = ?')
    params.push(filter.threadId)
  }
  if (typeof filter.sinceMs === 'number') {
    clauses.push('t.received_at >= ?')
    params.push(filter.sinceMs)
  }
  if (typeof filter.untilMs === 'number') {
    clauses.push('t.received_at <= ?')
    params.push(filter.untilMs)
  }
  const where = clauses.length > 0 ? `WHERE ${clauses.join(' AND ')}` : ''
  const total = (
    db.prepare(`SELECT COUNT(*) AS n FROM trigger t ${where}`).get(...params) as { n: number }
  ).n
  const rows = db
    .prepare(
      `SELECT t.id, t.thread_id, t.disposition, t.reason, t.received_at, t.data,
              d.decision AS dec_decision, d.strength AS dec_strength, d.basis AS dec_basis,
              d.note AS dec_note, d.ticket_id AS dec_ticket_id, d.at AS dec_at
         FROM trigger t
         LEFT JOIN decision d ON d.id = (
           SELECT id FROM decision WHERE trigger_id = t.id ORDER BY id DESC LIMIT 1
         )
         ${where}
        ORDER BY t.received_at DESC, t.rowid DESC
        LIMIT ?`,
    )
    .all(...params, filter.limit) as unknown as {
    id: string
    thread_id: string
    disposition: string
    reason: string | null
    received_at: number
    data: string
    dec_decision: string | null
    dec_strength: string | null
    dec_basis: string | null
    dec_note: string | null
    dec_ticket_id: string | null
    dec_at: number | null
  }[]
  const items: DebugTriggerRow[] = rows.map((r) => ({
    id: r.id,
    threadId: r.thread_id,
    disposition: r.disposition,
    ...(r.reason ? { reason: r.reason } : {}),
    receivedAt: r.received_at,
    data: r.data,
    ...(r.dec_decision
      ? {
          decision: {
            decision: r.dec_decision,
            strength: r.dec_strength ?? '',
            basis: r.dec_basis ?? '',
            ...(r.dec_note ? { note: r.dec_note } : {}),
            ...(r.dec_ticket_id ? { ticketId: r.dec_ticket_id } : {}),
            at: r.dec_at ?? r.received_at,
          },
        }
      : {}),
  }))
  return { total, items }
}

export function countEffectQueueStates(db: Db): DebugQueueCounts {
  const row = db
    .prepare(
      `SELECT
         SUM(CASE WHEN done = 0 AND attempts = 0 THEN 1 ELSE 0 END) AS pending,
         SUM(CASE WHEN done = 0 AND attempts > 0 THEN 1 ELSE 0 END) AS retrying,
         SUM(CASE WHEN done = -1 THEN 1 ELSE 0 END) AS dead
       FROM effect`,
    )
    .get() as { pending: number | null; retrying: number | null; dead: number | null }
  return {
    pending: row.pending ?? 0,
    retrying: row.retrying ?? 0,
    dead: row.dead ?? 0,
  }
}

export function countOutboxQueueStates(db: Db): DebugQueueCounts {
  const row = db
    .prepare(
      `SELECT
         SUM(CASE WHEN sent = 0 AND attempts = 0 THEN 1 ELSE 0 END) AS pending,
         SUM(CASE WHEN sent = 0 AND attempts > 0 THEN 1 ELSE 0 END) AS retrying,
         SUM(CASE WHEN sent = -1 THEN 1 ELSE 0 END) AS dead
       FROM outbox`,
    )
    .get() as { pending: number | null; retrying: number | null; dead: number | null }
  return {
    pending: row.pending ?? 0,
    retrying: row.retrying ?? 0,
    dead: row.dead ?? 0,
  }
}

export function queryEffectsDebug(
  db: Db,
  opts: { state: QueueStateFilter; kind?: string; ticketId?: string; limit: number },
): DebugEffectRow[] {
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (opts.state === 'pending') clauses.push('done = 0 AND attempts = 0')
  else if (opts.state === 'retrying') clauses.push('done = 0 AND attempts > 0')
  else if (opts.state === 'dead') clauses.push('done = -1')
  else clauses.push('done <= 0')

  if (opts.kind) {
    clauses.push('kind = ?')
    params.push(opts.kind)
  }
  if (opts.ticketId) {
    clauses.push("json_extract(payload, '$.ticketId') = ?")
    params.push(opts.ticketId)
  }
  const rows = db
    .prepare(
      `SELECT id, kind, payload, attempts, next_at, done, last_error FROM effect WHERE ${clauses.join(' AND ')} ORDER BY id DESC LIMIT ?`,
    )
    .all(...params, opts.limit) as unknown as {
    id: number
    kind: string
    payload: string
    attempts: number
    next_at: number
    done: number
    last_error: string | null
  }[]
  return rows.map((r) => ({
    id: r.id,
    kind: r.kind,
    payload: r.payload,
    attempts: r.attempts,
    nextAt: r.next_at,
    done: r.done,
    state: r.done === -1 ? 'dead' : r.attempts > 0 ? 'retrying' : 'pending',
    ...(r.last_error ? { lastError: r.last_error } : {}),
  }))
}

export function queryOutboxDebug(
  db: Db,
  opts: { state: QueueStateFilter; ticketId?: string; limit: number },
): DebugOutboxRow[] {
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (opts.state === 'pending') clauses.push('sent = 0 AND attempts = 0')
  else if (opts.state === 'retrying') clauses.push('sent = 0 AND attempts > 0')
  else if (opts.state === 'dead') clauses.push('sent = -1')
  else clauses.push('sent <= 0')

  if (opts.ticketId) {
    clauses.push('ticket_id = ?')
    params.push(opts.ticketId)
  }
  const rows = db
    .prepare(
      `SELECT id, ticket_id, address, body, attempts, next_at, sent, last_error FROM outbox WHERE ${clauses.join(' AND ')} ORDER BY id DESC LIMIT ?`,
    )
    .all(...params, opts.limit) as unknown as {
    id: number
    ticket_id: string | null
    address: string
    body: string
    attempts: number
    next_at: number
    sent: number
    last_error: string | null
  }[]
  return rows.map((r) => ({
    id: r.id,
    ...(r.ticket_id ? { ticketId: r.ticket_id } : {}),
    address: r.address,
    body: r.body,
    attempts: r.attempts,
    nextAt: r.next_at,
    sent: r.sent,
    state: r.sent === -1 ? 'dead' : r.attempts > 0 ? 'retrying' : 'pending',
    ...(r.last_error ? { lastError: r.last_error } : {}),
  }))
}

export function getAssignmentDebugRecord(
  db: Db,
  assignmentId: string,
): DebugAssignmentRecord | undefined {
  const row = db
    .prepare(
      `SELECT a.id, a.ticket_id, a.status, a.role, a.prompt, a.context, a.session_ref,
              a.accepted, a.attempt, a.failure, a.ended_reason, a.created_at,
              COALESCE(d.depth, 0) AS depth
         FROM assignment a
         LEFT JOIN assignment_depth d ON d.assignment_id = a.id
        WHERE a.id = ?`,
    )
    .get(assignmentId) as
    | {
        id: string
        ticket_id: string
        status: string
        role: string
        prompt: string
        context: string
        session_ref: string | null
        accepted: number
        attempt: number
        failure: string | null
        ended_reason: string | null
        created_at: number
        depth: number
      }
    | undefined
  if (!row) return undefined
  return {
    id: row.id,
    ticketId: row.ticket_id,
    status: row.status,
    role: row.role,
    prompt: row.prompt,
    context: row.context,
    ...(row.session_ref ? { sessionRef: row.session_ref } : {}),
    accepted: Boolean(row.accepted),
    attempt: row.attempt,
    depth: row.depth,
    ...(row.failure ? { failure: row.failure } : {}),
    ...(row.ended_reason ? { endedReason: row.ended_reason } : {}),
    createdAt: row.created_at,
  }
}

export function listTicketAssignmentsDebug(
  db: Db,
  ticketId: string,
  limit = 50,
): DebugAssignmentRecord[] {
  const rows = db
    .prepare(
      `SELECT a.id, a.ticket_id, a.status, a.role, a.prompt, a.context, a.session_ref,
              a.accepted, a.attempt, a.failure, a.ended_reason, a.created_at,
              COALESCE(d.depth, 0) AS depth
         FROM assignment a
         LEFT JOIN assignment_depth d ON d.assignment_id = a.id
        WHERE a.ticket_id = ?
        ORDER BY a.created_at DESC, a.rowid DESC
        LIMIT ?`,
    )
    .all(ticketId, limit) as unknown as {
    id: string
    ticket_id: string
    status: string
    role: string
    prompt: string
    context: string
    session_ref: string | null
    accepted: number
    attempt: number
    failure: string | null
    ended_reason: string | null
    created_at: number
    depth: number
  }[]
  return rows.map((row) => ({
    id: row.id,
    ticketId: row.ticket_id,
    status: row.status,
    role: row.role,
    prompt: row.prompt,
    context: row.context,
    ...(row.session_ref ? { sessionRef: row.session_ref } : {}),
    accepted: Boolean(row.accepted),
    attempt: row.attempt,
    depth: row.depth,
    ...(row.failure ? { failure: row.failure } : {}),
    ...(row.ended_reason ? { endedReason: row.ended_reason } : {}),
    createdAt: row.created_at,
  }))
}

export function listReportsForAssignmentDebug(
  db: Db,
  assignmentId: string,
  limit = 20,
): DebugReportRecord[] {
  const rows = db
    .prepare(
      'SELECT id, ticket_id, assignment_id, status, origin, data, at FROM report WHERE assignment_id = ? ORDER BY id DESC LIMIT ?',
    )
    .all(assignmentId, limit) as unknown as {
    id: number
    ticket_id: string
    assignment_id: string
    status: string
    origin: string | null
    data: string
    at: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    ticketId: r.ticket_id,
    assignmentId: r.assignment_id,
    status: r.status,
    ...(r.origin ? { origin: r.origin } : {}),
    data: r.data,
    at: r.at,
  }))
}

export function listTicketReportsDebug(db: Db, ticketId: string, limit = 20): DebugReportRecord[] {
  const rows = db
    .prepare(
      'SELECT id, ticket_id, assignment_id, status, origin, data, at FROM report WHERE ticket_id = ? ORDER BY id DESC LIMIT ?',
    )
    .all(ticketId, limit) as unknown as {
    id: number
    ticket_id: string
    assignment_id: string
    status: string
    origin: string | null
    data: string
    at: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    ticketId: r.ticket_id,
    assignmentId: r.assignment_id,
    status: r.status,
    ...(r.origin ? { origin: r.origin } : {}),
    data: r.data,
    at: r.at,
  }))
}

export function listTicketSubscriptionsDebug(db: Db, ticketId: string): string[] {
  const rows = db
    .prepare('SELECT thread_id FROM subscription WHERE ticket_id = ? ORDER BY thread_id')
    .all(ticketId) as unknown as { thread_id: string }[]
  return rows.map((r) => r.thread_id)
}

export function listTicketDepsDebug(
  db: Db,
  opts?: { ticketId?: string; limit?: number },
): { ticketId: string; dependsOn: string; createdAt: number }[] {
  const limit = opts?.limit ?? 100
  const rows = opts?.ticketId
    ? (db
        .prepare(
          'SELECT ticket_id, depends_on, created_at FROM ticket_dep WHERE ticket_id = ? OR depends_on = ? ORDER BY created_at DESC LIMIT ?',
        )
        .all(opts.ticketId, opts.ticketId, limit) as unknown as {
        ticket_id: string
        depends_on: string
        created_at: number
      }[])
    : (db
        .prepare(
          'SELECT ticket_id, depends_on, created_at FROM ticket_dep ORDER BY created_at DESC LIMIT ?',
        )
        .all(limit) as unknown as { ticket_id: string; depends_on: string; created_at: number }[])
  return rows.map((r) => ({
    ticketId: r.ticket_id,
    dependsOn: r.depends_on,
    createdAt: r.created_at,
  }))
}

export function listCronJobStateDebug(db: Db, limit = 100): { job: string; since: number }[] {
  const rows = db
    .prepare('SELECT job, since FROM cron_job ORDER BY job LIMIT ?')
    .all(limit) as unknown as { job: string; since: number }[]
  return rows.map((r) => ({ job: r.job, since: r.since }))
}

export function listWhitelistedHubState(
  db: Db,
  allowedKeys: readonly string[],
): { key: string; value: string }[] {
  if (allowedKeys.length === 0) return []
  const placeholders = allowedKeys.map(() => '?').join(', ')
  const rows = db
    .prepare(`SELECT key, value FROM hub_state WHERE key IN (${placeholders}) ORDER BY key`)
    .all(...allowedKeys) as unknown as { key: string; value: string }[]
  return rows.map((r) => ({ key: r.key, value: r.value }))
}

export function listActiveAssignmentsOnClosedTickets(db: Db): {
  assignmentId: string
  ticketId: string
  status: string
  ticketEnded: string | null
  ticketArchived: string | null
}[] {
  const rows = db
    .prepare(
      `SELECT a.id AS assignment_id, a.ticket_id, a.status, t.ended AS ticket_ended, t.archived AS ticket_archived
         FROM assignment a
         JOIN ticket t ON t.id = a.ticket_id
        WHERE a.status IN ('pending', 'running')
          AND (t.ended IS NOT NULL OR t.archived IS NOT NULL)
        ORDER BY a.created_at DESC
        LIMIT 50`,
    )
    .all() as unknown as {
    assignment_id: string
    ticket_id: string
    status: string
    ticket_ended: string | null
    ticket_archived: string | null
  }[]
  return rows.map((r) => ({
    assignmentId: r.assignment_id,
    ticketId: r.ticket_id,
    status: r.status,
    ticketEnded: r.ticket_ended,
    ticketArchived: r.ticket_archived,
  }))
}

export function listPlanStepDanglingTickets(
  db: Db,
): { planId: number; planSlug: string; stepKey: string; ticketId: string }[] {
  const rows = db
    .prepare(
      `SELECT p.id AS plan_id, p.slug AS plan_slug, s.step_key, s.ticket_id
         FROM plan_step s
         JOIN plan p ON p.id = s.plan_id
         LEFT JOIN ticket t ON t.id = s.ticket_id
        WHERE s.ticket_id IS NOT NULL AND t.id IS NULL
        ORDER BY p.id, s.sort_order
        LIMIT 50`,
    )
    .all() as unknown as {
    plan_id: number
    plan_slug: string
    step_key: string
    ticket_id: string
  }[]
  return rows.map((r) => ({
    planId: r.plan_id,
    planSlug: r.plan_slug,
    stepKey: r.step_key,
    ticketId: r.ticket_id,
  }))
}

export function countPendingQuestionsDebug(db: Db): { count: number; oldestCreatedAt?: number } {
  const row = db
    .prepare(
      "SELECT COUNT(*) AS n, MIN(created_at) AS oldest FROM user_question WHERE status = 'pending'",
    )
    .get() as { n: number; oldest: number | null }
  return {
    count: row.n,
    ...(typeof row.oldest === 'number' ? { oldestCreatedAt: row.oldest } : {}),
  }
}

export function listTriggerLinkedTicketIds(
  db: Db,
  triggerIds: readonly string[],
): Map<string, Set<string>> {
  const out = new Map<string, Set<string>>()
  const add = (triggerId: string, ticketId: string) => {
    let set = out.get(triggerId)
    if (!set) {
      set = new Set<string>()
      out.set(triggerId, set)
    }
    set.add(ticketId)
  }
  forEachStringIdChunk(triggerIds, (chunk, placeholders) => {
    const decRows = db
      .prepare(
        `SELECT trigger_id, ticket_id FROM decision WHERE trigger_id IN (${placeholders}) AND ticket_id IS NOT NULL`,
      )
      .all(...chunk) as unknown as { trigger_id: string; ticket_id: string }[]
    for (const r of decRows) add(r.trigger_id, r.ticket_id)

    const inputRows = db
      .prepare(
        `SELECT trigger_id, ticket_id FROM input WHERE trigger_id IN (${placeholders}) AND ticket_id IS NOT NULL`,
      )
      .all(...chunk) as unknown as { trigger_id: string; ticket_id: string }[]
    for (const r of inputRows) add(r.trigger_id, r.ticket_id)
  })
  return out
}

export function listAssignmentTicketIds(
  db: Db,
  assignmentIds: readonly string[],
): Map<string, string> {
  const out = new Map<string, string>()
  forEachStringIdChunk(assignmentIds, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT id, ticket_id FROM assignment WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: string; ticket_id: string }[]
    for (const r of rows) {
      out.set(r.id, r.ticket_id)
    }
  })
  return out
}
