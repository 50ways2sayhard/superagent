import type {
  ActivityKind,
  ActivityMeta,
  ActivityView,
  AssignmentRole,
  ContextItem,
  Report,
  TodoProgressItem,
} from '../../protocol/assignment.ts'
import type { GitDiffTarget } from '../../protocol/git-diff.ts'
import type { Db } from '../store/db.ts'
import { tableExists } from './kv.ts'
import {
  forEachPositiveIntIdChunk,
  forEachStringIdChunk,
  parseExtractedDiffTargetRows,
} from './sql.ts'

export interface ReportSummaryRow {
  id: number
  assignmentId: string
  status: string
  data: string
  at: number
}

type RawReportRow = {
  id: number
  assignment_id: string
  status: string
  data: string
  at: number
}

function mapReportRow(r: RawReportRow): ReportSummaryRow {
  return {
    id: r.id,
    assignmentId: r.assignment_id,
    status: r.status,
    data: r.data,
    at: r.at,
  }
}

export function hasActiveAssignment(db: Db, ticketId: string): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM assignment WHERE ticket_id = ? AND status IN ('pending', 'running') LIMIT 1",
    )
    .get(ticketId)
}

export function getFirstWorkAssignmentId(db: Db, ticketId: string): string | undefined {
  const row = db
    .prepare(
      "SELECT id FROM assignment WHERE ticket_id = ? AND role = 'work' ORDER BY created_at ASC, rowid ASC LIMIT 1",
    )
    .get(ticketId) as { id: string } | undefined
  return row?.id
}

export function maxAssignmentAtByTicket(
  db: Db,
  ticketIds?: readonly string[],
): Map<string, number> {
  const map = new Map<string, number>()
  if (ticketIds !== undefined) {
    const unique = [...new Set(ticketIds.filter(Boolean))]
    if (unique.length === 0) return map
    for (let i = 0; i < unique.length; i += 500) {
      const chunk = unique.slice(i, i + 500)
      const placeholders = chunk.map(() => '?').join(', ')
      const rows = db
        .prepare(
          `SELECT ticket_id, MAX(created_at) AS at FROM assignment WHERE ticket_id IN (${placeholders}) GROUP BY ticket_id`,
        )
        .all(...chunk) as unknown as { ticket_id: string; at: number | null }[]
      for (const r of rows) {
        if (typeof r.at === 'number') map.set(r.ticket_id, r.at)
      }
    }
    return map
  }
  const rows = db
    .prepare('SELECT ticket_id, MAX(created_at) AS at FROM assignment GROUP BY ticket_id')
    .all() as unknown as { ticket_id: string; at: number | null }[]
  for (const r of rows) {
    if (typeof r.at === 'number') map.set(r.ticket_id, r.at)
  }
  return map
}

export function listNonProgressReportsForTicket(db: Db, ticketId: string): ReportSummaryRow[] {
  const rows = db
    .prepare(
      "SELECT id, assignment_id, status, data, at FROM report WHERE ticket_id = ? AND status != 'progress' ORDER BY id ASC",
    )
    .all(ticketId) as unknown as RawReportRow[]
  return rows.map(mapReportRow)
}

export function listNonProgressReportDiffTargetsForPlan(db: Db, planId: number): GitDiffTarget[] {
  const rows = db
    .prepare(
      `SELECT json_extract(r.data, '$.diffTargets') AS diff_targets
         FROM ticket t
         JOIN report r ON r.ticket_id = t.id
        WHERE t.plan_id = ?
          AND r.status != 'progress'
          AND json_valid(r.data)
          AND json_type(r.data, '$.diffTargets') = 'array'
          AND json_array_length(r.data, '$.diffTargets') > 0
        ORDER BY r.id ASC`,
    )
    .all(planId) as unknown as { diff_targets: string | null }[]
  return parseExtractedDiffTargetRows(rows)
}

export function listNonProgressReportDiffTargetsForTicket(
  db: Db,
  ticketId: string,
): GitDiffTarget[] {
  const rows = db
    .prepare(
      `SELECT json_extract(data, '$.diffTargets') AS diff_targets
         FROM report
        WHERE ticket_id = ?
          AND status != 'progress'
          AND json_valid(data)
          AND json_type(data, '$.diffTargets') = 'array'
          AND json_array_length(data, '$.diffTargets') > 0
        ORDER BY id ASC`,
    )
    .all(ticketId) as unknown as { diff_targets: string | null }[]
  return parseExtractedDiffTargetRows(rows)
}

export function listTicketAssignmentOrder(
  db: Db,
  ticketId: string,
): { id: string; rowid: number; createdAt: number }[] {
  const rows = db
    .prepare(
      'SELECT id, rowid, created_at FROM assignment WHERE ticket_id = ? ORDER BY created_at ASC, rowid ASC',
    )
    .all(ticketId) as unknown as { id: string; rowid: number; created_at: number }[]
  return rows.map((r) => ({ id: r.id, rowid: r.rowid, createdAt: r.created_at }))
}

export function listLatestNonProgressReportsForTicket(
  db: Db,
  ticketId: string,
  limit: number,
): ReportSummaryRow[] {
  const rows = db
    .prepare(
      "SELECT id, assignment_id, status, data, at FROM report WHERE ticket_id = ? AND status != 'progress' ORDER BY id DESC LIMIT ?",
    )
    .all(ticketId, limit) as unknown as RawReportRow[]
  return rows.reverse().map(mapReportRow)
}

export function listNonProgressReportsAfterId(
  db: Db,
  ticketId: string,
  afterId: number,
  limit: number,
): ReportSummaryRow[] {
  const rows = db
    .prepare(
      "SELECT id, assignment_id, status, data, at FROM report WHERE ticket_id = ? AND status != 'progress' AND id > ? ORDER BY id ASC LIMIT ?",
    )
    .all(ticketId, afterId, limit) as unknown as RawReportRow[]
  return rows.map(mapReportRow)
}

export function listNonProgressReportsInTimeWindow(
  db: Db,
  ticketId: string,
  afterAt: number,
  upToAt: number,
  limit: number,
): ReportSummaryRow[] {
  const rows = db
    .prepare(
      "SELECT id, assignment_id, status, data, at FROM report WHERE ticket_id = ? AND status != 'progress' AND at > ? AND at <= ? ORDER BY id ASC LIMIT ?",
    )
    .all(ticketId, afterAt, upToAt, limit) as unknown as RawReportRow[]
  return rows.map(mapReportRow)
}

export function getAssignmentTicketId(db: Db, assignmentId: string): string {
  const row = db.prepare('SELECT ticket_id FROM assignment WHERE id = ?').get(assignmentId) as {
    ticket_id: string
  }
  return row.ticket_id
}

export function getAssignmentCancelScope(
  db: Db,
  assignmentId: string,
): { ticketId: string; sessionRef: string | null } | undefined {
  const row = db
    .prepare('SELECT ticket_id, session_ref FROM assignment WHERE id = ?')
    .get(assignmentId) as { ticket_id: string; session_ref: string | null } | undefined
  if (!row) return undefined
  return {
    ticketId: row.ticket_id,
    sessionRef: row.session_ref,
  }
}

export function getAssignmentStatusAndRole(
  db: Db,
  assignmentId: string,
): { ticketId: string; status: string; role: AssignmentRole; attempt: number } | undefined {
  const row = db
    .prepare('SELECT ticket_id, status, role, attempt FROM assignment WHERE id = ?')
    .get(assignmentId) as
    | { ticket_id: string; status: string; role: AssignmentRole; attempt: number }
    | undefined
  if (!row) return undefined
  return {
    ticketId: row.ticket_id,
    status: row.status,
    role: row.role,
    attempt: row.attempt,
  }
}

export function insertAssignmentWithDepth(
  db: Db,
  input: {
    id: string
    ticketId: string
    role: AssignmentRole
    prompt: string
    context: ContextItem[]
    resumeRef?: string | null
    attempt: number
    createdAt: number
    depth: number
  },
): void {
  db.prepare(
    'INSERT INTO assignment (id, ticket_id, status, role, prompt, context, session_ref, attempt, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
  ).run(
    input.id,
    input.ticketId,
    'pending',
    input.role,
    input.prompt,
    JSON.stringify(input.context),
    input.resumeRef ?? null,
    input.attempt,
    input.createdAt,
  )
  db.prepare('INSERT INTO assignment_depth (assignment_id, depth) VALUES (?, ?)').run(
    input.id,
    input.depth,
  )
}

export function getLatestAssignmentDepth(db: Db, ticketId: string): number {
  const row = db
    .prepare(
      'SELECT d.depth FROM assignment a JOIN assignment_depth d ON d.assignment_id = a.id WHERE a.ticket_id = ? ORDER BY a.created_at DESC, a.rowid DESC LIMIT 1',
    )
    .get(ticketId) as { depth: number } | undefined
  return row?.depth ?? 0
}

export function getAssignmentDepth(db: Db, assignmentId: string): number {
  const row = db
    .prepare('SELECT depth FROM assignment_depth WHERE assignment_id = ?')
    .get(assignmentId) as { depth: number } | undefined
  return row?.depth ?? 0
}

export function findActiveAssignmentId(db: Db, ticketId: string): { id: string } | undefined {
  const row = db
    .prepare("SELECT id FROM assignment WHERE ticket_id = ? AND status != 'ended'")
    .get(ticketId) as { id: string } | undefined
  return row ? { id: row.id } : undefined
}

export function hasAnyUnqueuedPendingAssignment(db: Db): boolean {
  return !!db
    .prepare(
      `SELECT 1 FROM assignment a
        WHERE a.status = 'pending'
          AND NOT EXISTS (
            SELECT 1 FROM hub_state s WHERE s.key = 'worker_slot_wait:' || a.id
          )
        LIMIT 1`,
    )
    .get()
}

export function getLatestWriterSession(db: Db, ticketId: string): string | undefined {
  const row = db
    .prepare(
      "SELECT session_ref FROM assignment WHERE ticket_id = ? AND role = 'work' AND accepted = 1 AND session_ref IS NOT NULL AND session_ref != '' ORDER BY created_at DESC, rowid DESC LIMIT 1",
    )
    .get(ticketId) as { session_ref: string } | undefined
  return row?.session_ref
}

export function getAssignmentForLaunch(
  db: Db,
  assignmentId: string,
):
  | {
      id: string
      ticketId: string
      status: string
      role: AssignmentRole
      prompt: string
      context: ContextItem[]
      sessionRef: string | null
      shortName: string
    }
  | undefined {
  const row = db
    .prepare(
      'SELECT a.id, a.ticket_id, a.status, a.role, a.prompt, a.context, a.session_ref, t.short_name FROM assignment a JOIN ticket t ON t.id = a.ticket_id WHERE a.id = ?',
    )
    .get(assignmentId) as
    | {
        id: string
        ticket_id: string
        status: string
        role: AssignmentRole
        prompt: string
        context: string
        session_ref: string | null
        short_name: string
      }
    | undefined
  if (!row) return undefined
  return {
    id: row.id,
    ticketId: row.ticket_id,
    status: row.status,
    role: row.role,
    prompt: row.prompt,
    context: JSON.parse(row.context) as ContextItem[],
    sessionRef: row.session_ref,
    shortName: row.short_name,
  }
}

export function getLastLaunchedProfile(
  db: Db,
  filter: { ticketId: string; role: AssignmentRole } | { sessionRef: string; role: AssignmentRole },
): string | undefined {
  const where =
    'ticketId' in filter ? 'x.ticket_id = ? AND x.role = ?' : 'x.session_ref = ? AND x.role = ?'
  const firstArg = 'ticketId' in filter ? filter.ticketId : filter.sessionRef
  const row = db
    .prepare(
      `SELECT json_extract(j.data, '$.profile') AS profile FROM assignment x CROSS JOIN journal j ON j.assignment_id = x.id
         WHERE j.kind = 'assignment.launched' AND json_extract(j.data, '$.profile') IS NOT NULL AND ${where} ORDER BY j.seq DESC LIMIT 1`,
    )
    .get(firstArg, filter.role) as { profile: string } | undefined
  return row?.profile
}

export function markAssignmentRunning(db: Db, assignmentId: string, sessionRef: string): void {
  db.prepare(
    "UPDATE assignment SET status = 'running', session_ref = ? WHERE id = ? AND status != 'ended'",
  ).run(sessionRef, assignmentId)
}

export function markAssignmentAccepted(db: Db, assignmentId: string): void {
  db.prepare('UPDATE assignment SET accepted = 1 WHERE id = ?').run(assignmentId)
}

export function markAssignmentEnded(
  db: Db,
  assignmentId: string,
  endedReason: string,
  failure: string | null,
  onlyIfOpen = false,
): void {
  const sql = onlyIfOpen
    ? "UPDATE assignment SET status = 'ended', ended_reason = ?, failure = ? WHERE id = ? AND status != 'ended'"
    : "UPDATE assignment SET status = 'ended', ended_reason = ?, failure = ? WHERE id = ?"
  db.prepare(sql).run(endedReason, failure, assignmentId)
}

export function listOpenAssignmentIds(db: Db, ticketId: string): string[] {
  const rows = db
    .prepare("SELECT id FROM assignment WHERE ticket_id = ? AND status != 'ended'")
    .all(ticketId) as unknown as { id: string }[]
  return rows.map((r) => r.id)
}

export function getLatestAssignmentForRetry(
  db: Db,
  ticketId: string,
):
  | {
      id: string
      role: AssignmentRole
      prompt: string
      context: ContextItem[]
      sessionRef: string | null
      accepted: boolean
      attempt: number
      failure: string | null
      endedReason: string | null
    }
  | undefined {
  const row = db
    .prepare(
      'SELECT id, role, prompt, context, session_ref, accepted, attempt, failure, ended_reason FROM assignment WHERE ticket_id = ? ORDER BY created_at DESC, rowid DESC LIMIT 1',
    )
    .get(ticketId) as
    | {
        id: string
        role: AssignmentRole
        prompt: string
        context: string
        session_ref: string | null
        accepted: number
        attempt: number
        failure: string | null
        ended_reason: string | null
      }
    | undefined
  if (!row) return undefined
  return {
    id: row.id,
    role: row.role,
    prompt: row.prompt,
    context: JSON.parse(row.context) as ContextItem[],
    sessionRef: row.session_ref,
    accepted: Boolean(row.accepted),
    attempt: row.attempt,
    failure: row.failure,
    endedReason: row.ended_reason,
  }
}

export function getLatestTaskAssignmentPrompt(
  db: Db,
  ticketId: string,
  role: AssignmentRole,
): string | undefined {
  const row = db
    .prepare(
      `SELECT a.prompt
         FROM assignment a
         LEFT JOIN journal j
           ON j.assignment_id = a.id AND j.kind = 'assignment.created'
        WHERE a.ticket_id = ?
          AND a.role = ?
          AND NOT (
            COALESCE(json_extract(j.data, '$.cause'), '') IN ('retry', 'recovery')
            AND COALESCE(json_extract(j.data, '$.resume'), 0) = 1
          )
        ORDER BY a.created_at DESC, a.rowid DESC
        LIMIT 1`,
    )
    .get(ticketId, role) as { prompt: string } | undefined
  return row?.prompt
}

export function listRunningAssignments(db: Db): {
  id: string
  ticketId: string
  role: AssignmentRole
  prompt: string
  context: ContextItem[]
  sessionRef: string | null
  accepted: boolean
  createdAt: number
}[] {
  const rows = db
    .prepare(
      "SELECT id, ticket_id, role, prompt, context, session_ref, accepted, created_at FROM assignment WHERE status = 'running'",
    )
    .all() as unknown as {
    id: string
    ticket_id: string
    role: AssignmentRole
    prompt: string
    context: string
    session_ref: string | null
    accepted: number
    created_at: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    ticketId: r.ticket_id,
    role: r.role,
    prompt: r.prompt,
    context: JSON.parse(r.context) as ContextItem[],
    sessionRef: r.session_ref,
    accepted: Boolean(r.accepted),
    createdAt: r.created_at,
  }))
}

export function listOrphanedPendingAssignmentIds(db: Db): string[] {
  const rows = db
    .prepare(
      `SELECT a.id FROM assignment a WHERE a.status = 'pending' AND NOT EXISTS (
         SELECT 1 FROM effect e WHERE e.kind = 'launch' AND e.done = 0 AND json_extract(e.payload, '$.assignmentId') = a.id)
       ORDER BY a.created_at ASC, a.rowid ASC`,
    )
    .all() as unknown as { id: string }[]
  return rows.map((r) => r.id)
}

export function listAssignmentsForTicket(
  db: Db,
  ticketId: string,
): { id: string; role: string; status: string }[] {
  const rows = db
    .prepare(
      'SELECT id, role, status FROM assignment WHERE ticket_id = ? ORDER BY created_at, rowid',
    )
    .all(ticketId) as unknown as { id: string; role: string; status: string }[]
  return rows.map((r) => ({ id: r.id, role: r.role, status: r.status }))
}

export type ReportOrigin = 'worker' | 'role' | 'review' | 'handback' | 'system'

export interface DeliverableReportRow {
  id: number
  ticketId: string
  assignmentId: string
  assignmentRole: string | null
  origin: string | null
  status: string
  data: string
  at: number
  shortName: string
  placement: string | null
  mandate: string
  planId: number | null
  planSlug: string | null
  planTitle: string | null
}

export function insertReport(
  db: Db,
  input: {
    ticketId: string
    assignmentId: string
    status: string
    data: unknown
    at: number
    origin?: ReportOrigin
  },
): number {
  return Number(
    db
      .prepare(
        'INSERT INTO report (ticket_id, assignment_id, status, data, at, origin) VALUES (?, ?, ?, ?, ?, ?)',
      )
      .run(
        input.ticketId,
        input.assignmentId,
        input.status,
        JSON.stringify(input.data),
        input.at,
        input.origin ?? null,
      ).lastInsertRowid,
  )
}

export function getReportStatus(db: Db, reportId: number): string | undefined {
  const row = db.prepare('SELECT status FROM report WHERE id = ?').get(reportId) as
    | { status: string }
    | undefined
  return row?.status
}

export function getReportBasicById(
  db: Db,
  reportId: number,
):
  | { id: number; ticketId: string; assignmentId: string; status: string; data: string; at: number }
  | undefined {
  const row = db
    .prepare('SELECT id, ticket_id, assignment_id, status, data, at FROM report WHERE id = ?')
    .get(reportId) as
    | {
        id: number
        ticket_id: string
        assignment_id: string
        status: string
        data: string
        at: number
      }
    | undefined
  return row
    ? {
        id: row.id,
        ticketId: row.ticket_id,
        assignmentId: row.assignment_id,
        status: row.status,
        data: row.data,
        at: row.at,
      }
    : undefined
}

export function hasNewerNonProgressReport(
  db: Db,
  ticketId: string,
  afterReportId: number,
): boolean {
  return !!db
    .prepare("SELECT 1 FROM report WHERE ticket_id = ? AND id > ? AND status != 'progress' LIMIT 1")
    .get(ticketId, afterReportId)
}

export function getReportStatusAndRole(
  db: Db,
  reportId: number,
): { status: string; role: string } | undefined {
  const row = db
    .prepare(
      'SELECT r.status, a.role FROM report r JOIN assignment a ON a.id = r.assignment_id WHERE r.id = ?',
    )
    .get(reportId) as { status: string; role: string } | undefined
  return row ? { status: row.status, role: row.role } : undefined
}

export function getPreviousReadyAssignmentRowid(db: Db, ticketId: string): number | undefined {
  const row = db
    .prepare(
      "SELECT a.rowid AS n FROM report r JOIN assignment a ON a.id = r.assignment_id WHERE r.ticket_id = ? AND r.status = 'ready' AND r.id < (SELECT max(id) FROM report WHERE ticket_id = ?) ORDER BY r.id DESC LIMIT 1",
    )
    .get(ticketId, ticketId) as { n: number } | undefined
  return row?.n
}

export function getLatestReviewVerdict(
  db: Db,
  ticketId: string,
): { assignmentRowid: number; report: Report } | undefined {
  const row = db
    .prepare(
      `SELECT a.rowid AS n, r.data FROM report r JOIN assignment a ON a.id = r.assignment_id
         WHERE a.ticket_id = ? AND a.role = 'review' AND r.status = 'ready' ORDER BY r.id DESC LIMIT 1`,
    )
    .get(ticketId) as { n: number; data: string } | undefined
  if (!row) return undefined
  return { assignmentRowid: row.n, report: JSON.parse(row.data) as Report }
}

export function countCompletedReviewRounds(db: Db, ticketId: string): number {
  const row = db
    .prepare(
      "SELECT COUNT(*) AS n FROM report r JOIN assignment a ON a.id = r.assignment_id WHERE a.ticket_id = ? AND a.role = 'review' AND r.status = 'ready'",
    )
    .get(ticketId) as { n: number }
  return row.n
}

interface RawActivityRow {
  id: number
  assignment_id: string
  kind: string
  text: string
  meta: string | null
  at: number
}

function normalizeActivityKind(kind: string): ActivityKind {
  if (kind === 'tool' || kind === 'thinking' || kind === 'todo') return kind
  return 'text'
}

function normalizeTodos(raw: unknown): TodoProgressItem[] | undefined {
  if (!Array.isArray(raw)) return undefined
  const out: TodoProgressItem[] = []
  for (const entry of raw) {
    if (out.length >= 50) break
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) continue
    const row = entry as Record<string, unknown>
    if (typeof row.content !== 'string' || !row.content.trim()) continue
    const status =
      row.status === 'completed' || row.status === 'in_progress' || row.status === 'pending'
        ? row.status
        : 'pending'
    const activeForm =
      typeof row.activeForm === 'string' && row.activeForm.trim() ? row.activeForm : undefined
    out.push({
      content: row.content,
      status,
      ...(activeForm ? { activeForm } : {}),
    })
  }
  return out.length > 0 ? out : undefined
}

function parseActivityMeta(raw: string | null | undefined): ActivityMeta | undefined {
  if (!raw) return undefined
  try {
    const parsed = JSON.parse(raw) as unknown
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return undefined
    const m = parsed as Record<string, unknown>
    const out: ActivityMeta = {}
    if (typeof m.callId === 'string' && m.callId) out.callId = m.callId
    if (typeof m.tool === 'string' && m.tool) out.tool = m.tool
    if (typeof m.target === 'string' && m.target) out.target = m.target
    if (m.status === 'running' || m.status === 'ok' || m.status === 'error') out.status = m.status
    if (typeof m.durationMs === 'number' && Number.isFinite(m.durationMs))
      out.durationMs = m.durationMs
    if (typeof m.detail === 'string' && m.detail) out.detail = m.detail
    if (typeof m.output === 'string' && m.output) out.output = m.output
    if (typeof m.inputSummary === 'string' && m.inputSummary) out.inputSummary = m.inputSummary
    if (typeof m.thinkingText === 'string' && m.thinkingText) out.thinkingText = m.thinkingText
    const todos = normalizeTodos(m.todos)
    if (todos) out.todos = todos
    if (m.actor === 'worker' || m.actor === 'role') out.actor = m.actor
    if (typeof m.role === 'string' && m.role) out.role = m.role
    return Object.keys(out).length > 0 ? out : undefined
  } catch {
    return undefined
  }
}

function serializeActivityMeta(meta?: ActivityMeta): string | null {
  if (!meta) return null
  const clean: ActivityMeta = {}
  if (meta.callId) clean.callId = meta.callId
  if (meta.tool) clean.tool = meta.tool
  if (meta.target) clean.target = meta.target
  if (meta.status) clean.status = meta.status
  if (typeof meta.durationMs === 'number' && Number.isFinite(meta.durationMs)) {
    clean.durationMs = Math.max(0, Math.round(meta.durationMs))
  }
  if (meta.detail) clean.detail = meta.detail
  if (meta.output) clean.output = meta.output
  if (meta.inputSummary) clean.inputSummary = meta.inputSummary
  if (meta.thinkingText) clean.thinkingText = meta.thinkingText
  const todos = normalizeTodos(meta.todos)
  if (todos) clean.todos = todos
  if (meta.actor === 'worker' || meta.actor === 'role') clean.actor = meta.actor
  if (meta.role) clean.role = meta.role
  return Object.keys(clean).length > 0 ? JSON.stringify(clean) : null
}

function mapActivityRow(r: RawActivityRow): ActivityView {
  const meta = parseActivityMeta(r.meta)
  return {
    id: r.id,
    assignmentId: r.assignment_id,
    kind: normalizeActivityKind(r.kind),
    text: r.text,
    ...(meta ? { meta } : {}),
    at: r.at,
  }
}

export function appendActivityIfChanged(
  db: Db,
  input: {
    ticketId: string
    assignmentId: string
    kind: ActivityKind
    text: string
    meta?: ActivityMeta
    at: number
  },
): boolean {
  const last = db
    .prepare('SELECT kind, text FROM activity WHERE assignment_id = ? ORDER BY id DESC LIMIT 1')
    .get(input.assignmentId) as { kind: string; text: string } | undefined
  if (last && last.kind === input.kind && last.text === input.text) return false
  insertActivity(db, input)
  return true
}

export function insertActivity(
  db: Db,
  input: {
    ticketId: string
    assignmentId: string
    kind: ActivityKind
    text: string
    meta?: ActivityMeta
    at: number
  },
): ActivityView {
  const metaJson = serializeActivityMeta(input.meta)
  const info = db
    .prepare(
      'INSERT INTO activity (ticket_id, assignment_id, kind, text, meta, at) VALUES (?, ?, ?, ?, ?, ?)',
    )
    .run(input.ticketId, input.assignmentId, input.kind, input.text, metaJson, input.at)
  const id = Number(info.lastInsertRowid)
  const cleanMeta = parseActivityMeta(metaJson)
  return {
    id,
    assignmentId: input.assignmentId,
    kind: input.kind,
    text: input.text,
    ...(cleanMeta ? { meta: cleanMeta } : {}),
    at: input.at,
  }
}

function updateActivityMeta(db: Db, id: number, meta: ActivityMeta | undefined): void {
  db.prepare('UPDATE activity SET meta = ? WHERE id = ?').run(serializeActivityMeta(meta), id)
}

function settleLatestThinkingForAssignment(
  db: Db,
  assignmentId: string,
  at: number,
  finalStatus: 'ok' | 'error' = 'ok',
): ActivityView | undefined {
  const last = db
    .prepare(
      'SELECT id, assignment_id, kind, text, meta, at FROM activity WHERE assignment_id = ? ORDER BY id DESC LIMIT 1',
    )
    .get(assignmentId) as RawActivityRow | undefined
  if (!last || last.kind !== 'thinking') return undefined
  const parsed = parseActivityMeta(last.meta)
  if (parsed?.status && parsed.status !== 'running') return undefined
  const nextMeta: ActivityMeta = {
    ...parsed,
    status: finalStatus,
    durationMs: parsed?.durationMs ?? Math.max(0, at - last.at),
  }
  updateActivityMeta(db, last.id, nextMeta)
  return {
    id: last.id,
    assignmentId: last.assignment_id,
    kind: 'thinking',
    text: last.text,
    meta: nextMeta,
    at: last.at,
  }
}

/**
 * Records one worker or role activity event in `activity`.
 *
 * - `thinking` is deduplicated while running; if an enriched `thinkingText` or settled `status`
 *   arrives for the active thinking row, it updates the row in-place.
 * - `tool` completion with a matching `callId` updates the `running` row in-place (`status`,
 *   `durationMs`, `detail`, `output`), preserving `inputSummary`, `todos`, `actor`, and `role`.
 * - A following non-thinking step settles the prior running `thinking` row so timestamps stop accurately.
 */
export function recordAssignmentActivity(
  db: Db,
  input: {
    ticketId: string
    assignmentId: string
    kind: ActivityKind
    text: string
    meta?: ActivityMeta
    at: number
  },
): ActivityView[] {
  if (input.kind === 'thinking') {
    const last = db
      .prepare(
        'SELECT id, assignment_id, kind, text, meta, at FROM activity WHERE assignment_id = ? ORDER BY id DESC LIMIT 1',
      )
      .get(input.assignmentId) as RawActivityRow | undefined
    const lastMeta = last ? parseActivityMeta(last.meta) : undefined
    if (
      last &&
      last.kind === 'thinking' &&
      (lastMeta?.status === undefined || lastMeta.status === 'running')
    ) {
      const incomingText = input.meta?.thinkingText?.trim()
      const incomingSettled = input.meta?.status === 'ok' || input.meta?.status === 'error'
      const textChanged = Boolean(incomingText && incomingText !== lastMeta?.thinkingText)
      if (!textChanged && !incomingSettled) {
        return []
      }
      const mergedMeta: ActivityMeta = {
        ...lastMeta,
        ...(input.meta?.actor ? { actor: input.meta.actor } : {}),
        ...(input.meta?.role ? { role: input.meta.role } : {}),
        ...(incomingText ? { thinkingText: incomingText } : {}),
        ...(incomingSettled
          ? {
              status: input.meta!.status,
              durationMs: input.meta?.durationMs ?? Math.max(0, input.at - last.at),
            }
          : { status: lastMeta?.status ?? 'running' }),
      }
      updateActivityMeta(db, last.id, mergedMeta)
      return [
        {
          id: last.id,
          assignmentId: last.assignment_id,
          kind: 'thinking',
          text: last.text,
          meta: mergedMeta,
          at: last.at,
        },
      ]
    }
    const thinkingMeta: ActivityMeta = {
      status: input.meta?.status ?? 'running',
      ...(input.meta?.thinkingText ? { thinkingText: input.meta.thinkingText } : {}),
      ...(input.meta?.actor ? { actor: input.meta.actor } : {}),
      ...(input.meta?.role ? { role: input.meta.role } : {}),
    }
    return [
      insertActivity(db, {
        ticketId: input.ticketId,
        assignmentId: input.assignmentId,
        kind: 'thinking',
        text: '正在思考…',
        meta: thinkingMeta,
        at: input.at,
      }),
    ]
  }

  const changed: ActivityView[] = []

  if (
    input.kind === 'tool' &&
    input.meta?.callId &&
    (input.meta.status === 'ok' || input.meta.status === 'error')
  ) {
    const recentTools = db
      .prepare(
        "SELECT id, assignment_id, kind, text, meta, at FROM activity WHERE assignment_id = ? AND kind = 'tool' ORDER BY id DESC LIMIT 40",
      )
      .all(input.assignmentId) as unknown as RawActivityRow[]
    const match = recentTools.find((r) => parseActivityMeta(r.meta)?.callId === input.meta?.callId)
    if (match) {
      const prevMeta = parseActivityMeta(match.meta)
      const actor = input.meta.actor ?? prevMeta?.actor
      const role = input.meta.role ?? prevMeta?.role
      const inputSummary = input.meta.inputSummary ?? prevMeta?.inputSummary
      const todos = input.meta.todos ?? prevMeta?.todos
      const mergedMeta: ActivityMeta = {
        callId: input.meta.callId,
        tool: input.meta.tool || prevMeta?.tool || match.text,
        ...(input.meta.target || prevMeta?.target
          ? { target: input.meta.target || prevMeta?.target }
          : {}),
        status: input.meta.status,
        durationMs: input.meta.durationMs ?? Math.max(0, input.at - match.at),
        ...(input.meta.detail ? { detail: input.meta.detail } : {}),
        ...(input.meta.output ? { output: input.meta.output } : {}),
        ...(inputSummary ? { inputSummary } : {}),
        ...(todos ? { todos } : {}),
        ...(actor ? { actor } : {}),
        ...(role ? { role } : {}),
      }
      updateActivityMeta(db, match.id, mergedMeta)
      changed.push({
        id: match.id,
        assignmentId: match.assignment_id,
        kind: 'tool',
        text: match.text,
        meta: mergedMeta,
        at: match.at,
      })
      return changed
    }
  }

  const settledThinking = settleLatestThinkingForAssignment(db, input.assignmentId, input.at, 'ok')
  if (settledThinking) changed.push(settledThinking)

  const nextMeta = input.meta ? { ...input.meta } : undefined
  if (input.kind === 'tool' && nextMeta?.callId && !nextMeta.status) {
    nextMeta.status = 'running'
  }
  changed.push(
    insertActivity(db, {
      ticketId: input.ticketId,
      assignmentId: input.assignmentId,
      kind: input.kind,
      text: input.text,
      ...(nextMeta ? { meta: nextMeta } : {}),
      at: input.at,
    }),
  )
  return changed
}

/** Settles any lingering `status: 'running'` activity rows when an assignment ends or fails. */
export function settleRunningActivities(
  db: Db,
  assignmentId: string,
  finalStatus: 'ok' | 'error',
  at: number,
): ActivityView[] {
  const rows = db
    .prepare(
      'SELECT id, assignment_id, kind, text, meta, at FROM activity WHERE assignment_id = ? ORDER BY id DESC LIMIT 50',
    )
    .all(assignmentId) as unknown as RawActivityRow[]
  const settled: ActivityView[] = []
  for (const r of rows) {
    const meta = parseActivityMeta(r.meta)
    if (meta?.status !== 'running') continue
    const nextMeta: ActivityMeta = {
      ...meta,
      status: finalStatus,
      durationMs: meta.durationMs ?? Math.max(0, at - r.at),
    }
    updateActivityMeta(db, r.id, nextMeta)
    settled.push({
      id: r.id,
      assignmentId: r.assignment_id,
      kind: normalizeActivityKind(r.kind),
      text: r.text,
      meta: nextMeta,
      at: r.at,
    })
  }
  return settled.reverse()
}

export function listRunningLiveAssignmentsLastActive(
  db: Db,
): { id: string; ticketId: string; lastAt: number }[] {
  const rows = db
    .prepare(
      `SELECT a.id, a.ticket_id, (SELECT MAX(at) FROM journal j WHERE j.assignment_id = a.id AND j.kind != 'ticket.stalled') AS last_at
       FROM assignment a JOIN ticket t ON t.id = a.ticket_id
       WHERE a.status = 'running' AND t.ended IS NULL AND t.archived IS NULL ORDER BY a.created_at`,
    )
    .all() as unknown as { id: string; ticket_id: string; last_at: number }[]
  return rows.map((r) => ({ id: r.id, ticketId: r.ticket_id, lastAt: r.last_at }))
}

export function listRunningUnstalledAssignmentProgress(
  db: Db,
  stalledKeyPrefix: string,
): { id: string; ticketId: string; lastProgressAt: number }[] {
  const rows = db
    .prepare(
      `SELECT a.id,
              a.ticket_id,
              MAX(
                COALESCE(a.created_at, 0),
                COALESCE((SELECT MAX(act.at) FROM activity act WHERE act.assignment_id = a.id), 0),
                COALESCE((SELECT MAX(rep.at) FROM report rep WHERE rep.assignment_id = a.id), 0)
              ) AS last_progress_at
       FROM assignment a
       JOIN ticket t ON t.id = a.ticket_id
       WHERE a.status = 'running'
         AND t.ended IS NULL
         AND t.archived IS NULL
         AND NOT EXISTS (
           SELECT 1 FROM hub_state s WHERE s.key = ? || a.ticket_id
         )`,
    )
    .all(stalledKeyPrefix) as unknown as {
    id: string
    ticket_id: string
    last_progress_at: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    ticketId: r.ticket_id,
    lastProgressAt: r.last_progress_at,
  }))
}

export function listUnplacedLiveAssignments(
  db: Db,
): { id: string; ticketId: string; waiting: string | null }[] {
  const rows = db
    .prepare(
      `SELECT a.id, a.ticket_id,
         (SELECT data FROM journal j WHERE j.assignment_id = a.id AND j.kind = 'placement.waiting' ORDER BY j.seq DESC LIMIT 1) AS waiting
       FROM assignment a JOIN ticket t ON t.id = a.ticket_id
       WHERE t.ended IS NULL AND t.archived IS NULL AND a.ended_reason = 'unplaced'
         AND a.id = (SELECT x.id FROM assignment x WHERE x.ticket_id = a.ticket_id ORDER BY x.created_at DESC, x.rowid DESC LIMIT 1)
       ORDER BY a.created_at`,
    )
    .all() as unknown as { id: string; ticket_id: string; waiting: string | null }[]
  return rows.map((r) => ({ id: r.id, ticketId: r.ticket_id, waiting: r.waiting }))
}

export interface LatestAssignmentSummary {
  id: string
  status: string
  role: string
  endedReason: string | null
  failure: string | null
  createdAt: number
}

export function getLatestAssignmentSummary(
  db: Db,
  ticketId: string,
): LatestAssignmentSummary | undefined {
  const row = db
    .prepare(
      'SELECT id, status, role, ended_reason, failure, created_at FROM assignment WHERE ticket_id = ? ORDER BY created_at DESC, rowid DESC LIMIT 1',
    )
    .get(ticketId) as
    | {
        id: string
        status: string
        role: string
        ended_reason: string | null
        failure: string | null
        created_at: number
      }
    | undefined
  if (!row) return undefined
  return {
    id: row.id,
    status: row.status,
    role: row.role,
    endedReason: row.ended_reason,
    failure: row.failure,
    createdAt: row.created_at,
  }
}

const SQLITE_ERROR_CODE = 1

function isMissingTicketSummaryError(db: Db, err: unknown): boolean {
  if (!(err instanceof Error)) return false
  const sqliteErr = err as Error & { code?: unknown; errcode?: unknown }
  if (sqliteErr.code !== 'ERR_SQLITE_ERROR' || sqliteErr.errcode !== SQLITE_ERROR_CODE) {
    return false
  }
  return !tableExists(db, 'ticket_summary')
}

export function listLatestAssignmentSummariesByTicket(
  db: Db,
  ticketIds?: readonly string[],
): Map<string, LatestAssignmentSummary> {
  type RawLatestRow = {
    id: string
    ticket_id: string
    status: string
    role: string
    ended_reason: string | null
    failure: string | null
    created_at: number
  }
  const out = new Map<string, LatestAssignmentSummary>()
  const addRows = (rows: RawLatestRow[]) => {
    for (const r of rows) {
      out.set(r.ticket_id, {
        id: r.id,
        status: r.status,
        role: r.role,
        endedReason: r.ended_reason,
        failure: r.failure,
        createdAt: r.created_at,
      })
    }
  }
  if (ticketIds !== undefined) {
    try {
      forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
        const rows = db
          .prepare(
            `SELECT asg.id, s.ticket_id, asg.status, asg.role, asg.ended_reason, asg.failure, asg.created_at
               FROM ticket_summary s
               JOIN assignment asg ON asg.id = s.latest_assignment_id
              WHERE s.ticket_id IN (${placeholders})
                AND s.latest_assignment_id IS NOT NULL`,
          )
          .all(...chunk) as unknown as RawLatestRow[]
        addRows(rows)
      })
      return out
    } catch (err) {
      if (!isMissingTicketSummaryError(db, err)) throw err
      out.clear()
      forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
        const rows = db
          .prepare(
            `SELECT id, ticket_id, status, role, ended_reason, failure, created_at
               FROM (
                 SELECT id, ticket_id, status, role, ended_reason, failure, created_at,
                        ROW_NUMBER() OVER (PARTITION BY ticket_id ORDER BY created_at DESC, rowid DESC) AS rn
                   FROM assignment
                  WHERE ticket_id IN (${placeholders})
               )
              WHERE rn = 1`,
          )
          .all(...chunk) as unknown as RawLatestRow[]
        addRows(rows)
      })
      return out
    }
  }
  try {
    const rows = db
      .prepare(
        `SELECT asg.id, s.ticket_id, asg.status, asg.role, asg.ended_reason, asg.failure, asg.created_at
           FROM ticket_summary s
           JOIN assignment asg ON asg.id = s.latest_assignment_id
          WHERE s.latest_assignment_id IS NOT NULL`,
      )
      .all() as unknown as RawLatestRow[]
    addRows(rows)
    return out
  } catch (err) {
    if (!isMissingTicketSummaryError(db, err)) throw err
    const rows = db
      .prepare(
        `SELECT id, ticket_id, status, role, ended_reason, failure, created_at
           FROM (
             SELECT id, ticket_id, status, role, ended_reason, failure, created_at,
                    ROW_NUMBER() OVER (PARTITION BY ticket_id ORDER BY created_at DESC, rowid DESC) AS rn
               FROM assignment
           )
          WHERE rn = 1`,
      )
      .all() as unknown as RawLatestRow[]
    addRows(rows)
    return out
  }
}

export function listRecentAssignmentsForTicket(
  db: Db,
  ticketId: string,
  limit: number,
): {
  id: string
  status: string
  role: string
  endedReason: string | null
  failure: string | null
  createdAt: number
}[] {
  const rows = db
    .prepare(
      'SELECT id, status, role, ended_reason, failure, created_at FROM assignment WHERE ticket_id = ? ORDER BY created_at DESC, rowid DESC LIMIT ?',
    )
    .all(ticketId, limit) as unknown as {
    id: string
    status: string
    role: string
    ended_reason: string | null
    failure: string | null
    created_at: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    status: r.status,
    role: r.role,
    endedReason: r.ended_reason,
    failure: r.failure,
    createdAt: r.created_at,
  }))
}

export function hasAssignmentWithStatus(
  db: Db,
  ticketId: string,
  status: 'pending' | 'running',
): boolean {
  return !!db
    .prepare('SELECT 1 FROM assignment WHERE ticket_id = ? AND status = ? LIMIT 1')
    .get(ticketId, status)
}

export function listActiveAssignmentStatusSets(
  db: Db,
  ticketIds?: readonly string[],
): {
  running: Set<string>
  pending: Set<string>
} {
  const running = new Set<string>()
  const pending = new Set<string>()
  if (ticketIds !== undefined) {
    forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
      const rows = db
        .prepare(
          `SELECT DISTINCT ticket_id, status FROM assignment WHERE ticket_id IN (${placeholders}) AND status IN ('running', 'pending')`,
        )
        .all(...chunk) as unknown as { ticket_id: string; status: string }[]
      for (const r of rows) {
        if (r.status === 'running') running.add(r.ticket_id)
        else if (r.status === 'pending') pending.add(r.ticket_id)
      }
    })
    return { running, pending }
  }
  const rows = db
    .prepare(
      "SELECT DISTINCT ticket_id, status FROM assignment WHERE status IN ('running', 'pending')",
    )
    .all() as unknown as { ticket_id: string; status: string }[]
  for (const r of rows) {
    if (r.status === 'running') running.add(r.ticket_id)
    else if (r.status === 'pending') pending.add(r.ticket_id)
  }
  return { running, pending }
}

type RawDeliverableRow = {
  id: number
  ticket_id: string
  assignment_id: string
  assignment_role: string | null
  origin: string | null
  status: string
  data: string
  at: number
  short_name: string
  placement: string | null
  mandate: string
  plan_id: number | null
  plan_slug: string | null
  plan_title: string | null
}

const JS_WHITESPACE_SQL_CHAR =
  'char(9, 10, 11, 12, 13, 32, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288, 65279)'

const COMPACT_REPORT_DATA_SQL = `CASE
  WHEN json_valid(r.data) AND json_type(r.data) = 'object' THEN json_object(
    'pr', CASE WHEN json_type(r.data, '$.pr') = 'text' THEN json_extract(r.data, '$.pr') ELSE NULL END,
    'diffTargets', CASE WHEN json_type(r.data, '$.diffTargets') = 'array' THEN json(json_extract(r.data, '$.diffTargets')) ELSE NULL END,
    'files', CASE WHEN json_type(r.data, '$.files') = 'array' THEN json(json_extract(r.data, '$.files')) ELSE NULL END,
    'hasSummary', CASE WHEN json_type(r.data, '$.summary') = 'text' AND trim(json_extract(r.data, '$.summary'), ${JS_WHITESPACE_SQL_CHAR}) != '' THEN json('true') ELSE json('false') END,
    'deliverable', CASE WHEN json_type(r.data, '$.deliverable') = 'object' THEN json_object(
      'kind', CASE WHEN json_type(r.data, '$.deliverable.kind') = 'text' THEN json_extract(r.data, '$.deliverable.kind') ELSE NULL END,
      'title', CASE WHEN json_type(r.data, '$.deliverable.title') = 'text' THEN json_extract(r.data, '$.deliverable.title') ELSE NULL END,
      'links', CASE WHEN json_type(r.data, '$.deliverable.links') = 'array' THEN json(json_extract(r.data, '$.deliverable.links')) ELSE NULL END,
      'hasBody', CASE WHEN json_type(r.data, '$.deliverable.body') = 'text' AND trim(json_extract(r.data, '$.deliverable.body'), ${JS_WHITESPACE_SQL_CHAR}) != '' THEN json('true') ELSE json('false') END
    ) ELSE NULL END
  )
  ELSE ''
END AS data`

function reportRowsBaseSql(
  statusCondition: string,
  withPlanTable: boolean,
  withTicketTitleJoin = false,
  includeBody = true,
): string {
  const planSelect = withPlanTable
    ? 't.plan_id, p.slug AS plan_slug, p.title AS plan_title'
    : 'NULL AS plan_id, NULL AS plan_slug, NULL AS plan_title'
  const planJoin = withPlanTable ? '\n  LEFT JOIN plan p ON p.id = t.plan_id' : ''
  const titleJoin = withTicketTitleJoin
    ? "\n  LEFT JOIN hub_state hs ON hs.key = 'ticket_title:' || r.ticket_id"
    : ''
  const dataSelect = includeBody ? 'r.data' : COMPACT_REPORT_DATA_SQL
  return `SELECT r.id, r.ticket_id, r.assignment_id, a.role AS assignment_role, r.origin, r.status, ${dataSelect}, r.at, t.short_name, t.placement, t.mandate, ${planSelect}
  FROM report r
  JOIN ticket t ON t.id = r.ticket_id
  LEFT JOIN assignment a ON a.id = r.assignment_id${planJoin}${titleJoin}
 WHERE ${statusCondition}
   AND COALESCE(a.role, 'work') != 'review'
   AND (r.origin IS NULL OR r.origin NOT IN ('review', 'system', 'handback'))
   AND r.assignment_id NOT LIKE 'A-handback-%'`
}

const DELIVERABLE_STATUS_SQL = `r.status = 'ready'`
const STEP_PROCESS_STATUS_SQL = `r.status != 'progress'`

function mapDeliverableRow(r: RawDeliverableRow): DeliverableReportRow {
  return {
    id: r.id,
    ticketId: r.ticket_id,
    assignmentId: r.assignment_id,
    assignmentRole: r.assignment_role,
    origin: r.origin,
    status: r.status,
    data: r.data,
    at: r.at,
    shortName: r.short_name,
    placement: r.placement,
    mandate: r.mandate,
    planId: typeof r.plan_id === 'number' ? r.plan_id : null,
    planSlug: r.plan_slug ?? null,
    planTitle: r.plan_title ?? null,
  }
}

const INITIATOR_PLACEMENT_SQL =
  "t.placement IS NOT NULL AND json_valid(t.placement) AND json_type(t.placement, '$.initiator') = 'text' AND trim(json_extract(t.placement, '$.initiator')) = ?"

const REPORT_PRODUCIBLE_DELIVERABLE_KINDS = new Set([
  'document',
  'report',
  'pr',
  'diff',
  'file',
  'link',
])

function isSqlLikeAsciiSafe(value: string): boolean {
  return /^[\x20-\x7e]+$/.test(value)
}

export function canPushDeliverableQueryPreFilter(
  query?: string,
  queryProjectIds?: readonly string[],
): boolean {
  const trimmedQuery = query !== undefined ? query.trim() : ''
  if (trimmedQuery.length === 0 || !isSqlLikeAsciiSafe(trimmedQuery)) return false
  if (queryProjectIds && queryProjectIds.length > 0) {
    const uniqueCount = new Set(queryProjectIds.map((id) => id.trim()).filter(Boolean)).size
    if (uniqueCount > 500) return false
  }
  return true
}

function buildDeliverableKindsSqlClause(kinds: readonly string[]): string | null {
  const unique = [...new Set(kinds.filter((k) => REPORT_PRODUCIBLE_DELIVERABLE_KINDS.has(k)))]
  if (unique.length === 0) return null
  const nonTypedGuard =
    "(json_extract(r.data, '$.deliverable.kind') IS NULL OR json_extract(r.data, '$.deliverable.kind') NOT IN ('handoff', 'document', 'report'))"
  const parts: string[] = []
  for (const kind of unique) {
    if (kind === 'document') {
      parts.push("json_extract(r.data, '$.deliverable.kind') = 'document'")
    } else if (kind === 'report') {
      parts.push("json_extract(r.data, '$.deliverable.kind') = 'report'")
    } else if (kind === 'diff') {
      parts.push(
        "((json_extract(r.data, '$.deliverable.kind') IS NULL OR json_extract(r.data, '$.deliverable.kind') NOT IN ('document', 'report')) AND json_type(r.data, '$.diffTargets') = 'array' AND json_array_length(r.data, '$.diffTargets') > 0)",
      )
    } else if (kind === 'file') {
      parts.push(
        `(${nonTypedGuard} AND json_type(r.data, '$.files') = 'array' AND json_array_length(r.data, '$.files') > 0)`,
      )
    } else if (kind === 'link') {
      parts.push(
        `(${nonTypedGuard} AND json_type(r.data, '$.deliverable.links') = 'array' AND json_array_length(r.data, '$.deliverable.links') > 0)`,
      )
    } else if (kind === 'pr') {
      parts.push(
        `((json_extract(r.data, '$.deliverable.kind') IS NULL OR json_extract(r.data, '$.deliverable.kind') NOT IN ('document', 'report')) AND ((json_type(r.data, '$.pr') = 'text' AND trim(json_extract(r.data, '$.pr')) != '') OR (${nonTypedGuard} AND EXISTS (SELECT 1 FROM report r2 WHERE r2.ticket_id = r.ticket_id AND r2.status = 'ready' AND json_valid(r2.data) AND json_type(r2.data, '$.pr') = 'text' AND trim(json_extract(r2.data, '$.pr')) != ''))))`,
      )
    }
  }
  return `json_valid(r.data) AND (${parts.join(' OR ')})`
}

export interface DeliverableReportRowFilter {
  ticketId?: string
  planId?: number
  initiator?: string
  query?: string
  queryProjectIds?: readonly string[]
  kinds?: readonly string[]
  limit?: number
  beforeAt?: number
  beforeId?: number
}

export function listDeliverableReportRows(
  db: Db,
  ticketIdOrFilter?: string | DeliverableReportRowFilter,
): DeliverableReportRow[] {
  const filter: DeliverableReportRowFilter =
    typeof ticketIdOrFilter === 'string' ? { ticketId: ticketIdOrFilter } : (ticketIdOrFilter ?? {})
  const trimmedInitiator = filter.initiator !== undefined ? filter.initiator.trim() : undefined
  if (trimmedInitiator !== undefined && !trimmedInitiator) return []
  const hasPlanTable = tableExists(db, 'plan')
  if (typeof filter.planId === 'number' && !hasPlanTable) return []

  const hasKindFilter = Array.isArray(filter.kinds) && filter.kinds.length > 0
  const kindClause = hasKindFilter ? buildDeliverableKindsSqlClause(filter.kinds!) : undefined
  if (hasKindFilter && kindClause === null) return []

  const trimmedQuery = filter.query !== undefined ? filter.query.trim() : ''
  const uniqueQueryProjectIds = filter.queryProjectIds
    ? [...new Set(filter.queryProjectIds.map((id) => id.trim()).filter(Boolean))]
    : []
  const applyQueryPreFilter = canPushDeliverableQueryPreFilter(trimmedQuery, uniqueQueryProjectIds)

  const baseSql = reportRowsBaseSql(DELIVERABLE_STATUS_SQL, hasPlanTable, applyQueryPreFilter)
  const clauses: string[] = []
  const params: (string | number)[] = []

  if (filter.ticketId) {
    clauses.push('r.ticket_id = ?')
    params.push(filter.ticketId)
  }
  if (typeof filter.planId === 'number') {
    clauses.push('t.plan_id = ?')
    params.push(filter.planId)
  }
  if (trimmedInitiator !== undefined) {
    clauses.push(INITIATOR_PLACEMENT_SQL)
    params.push(trimmedInitiator)
  }
  // Avoid conjunctively requiring both kindClause and queryClause on the same report row:
  // single-ticket PR inheritance and cross-ticket PR merges can match kind on one row and
  // query on another. When query pre-filtering is active, push only the more selective
  // queryClause (after the non-report-producible kindClause === null short-circuit above).
  if (applyQueryPreFilter) {
    const rawLike = `%${escapeLikeLiteral(trimmedQuery)}%`
    const jsonEscaped = JSON.stringify(trimmedQuery).slice(1, -1)
    const jsonLike = `%${escapeLikeLiteral(jsonEscaped)}%`
    const queryParts: string[] = [
      "r.data LIKE ? ESCAPE '\\'",
      "r.ticket_id LIKE ? ESCAPE '\\'",
      "t.short_name LIKE ? ESCAPE '\\'",
      "t.placement LIKE ? ESCAPE '\\'",
      "hs.value LIKE ? ESCAPE '\\'",
    ]
    params.push(jsonLike, rawLike, rawLike, jsonLike, rawLike)
    if (hasPlanTable) {
      queryParts.push("p.title LIKE ? ESCAPE '\\'", "p.slug LIKE ? ESCAPE '\\'")
      params.push(rawLike, rawLike)
    }
    if (uniqueQueryProjectIds.length > 0) {
      const placeholders = uniqueQueryProjectIds.map(() => '?').join(', ')
      queryParts.push(
        `(t.placement IS NOT NULL AND json_valid(t.placement) AND json_type(t.placement, '$.projectId') = 'text' AND trim(json_extract(t.placement, '$.projectId')) IN (${placeholders}))`,
      )
      params.push(...uniqueQueryProjectIds)
    }
    clauses.push(`(${queryParts.join(' OR ')})`)
  } else if (kindClause) {
    clauses.push(kindClause)
  }
  if (typeof filter.beforeAt === 'number' && typeof filter.beforeId === 'number') {
    clauses.push('(r.at, r.id) < (?, ?)')
    params.push(filter.beforeAt, filter.beforeId)
  }

  const extraWhere = clauses.length > 0 ? ` AND ${clauses.join(' AND ')}` : ''
  const flooredLimit =
    typeof filter.limit === 'number' && Number.isFinite(filter.limit) && filter.limit > 0
      ? Math.floor(filter.limit)
      : undefined
  if (flooredLimit === 0) return []
  const limitSql = flooredLimit !== undefined ? ' LIMIT ?' : ''
  if (flooredLimit !== undefined) params.push(flooredLimit)

  const rows = db
    .prepare(`${baseSql}${extraWhere} ORDER BY r.at DESC, r.id DESC${limitSql}`)
    .all(...params) as unknown as RawDeliverableRow[]
  return rows.map(mapDeliverableRow)
}

export function getDeliverableReportRowById(
  db: Db,
  reportId: number,
  opts?: {
    ticketId?: string
    planId?: number
    initiator?: string
    includeStepProcessReports?: boolean
  },
): DeliverableReportRow | null {
  if (!Number.isInteger(reportId) || reportId <= 0) return null
  const trimmedInitiator = opts?.initiator !== undefined ? opts.initiator.trim() : undefined
  if (trimmedInitiator !== undefined && !trimmedInitiator) return null
  const hasPlanTable = tableExists(db, 'plan')
  if (typeof opts?.planId === 'number' && !hasPlanTable) return null

  const statusSql = opts?.includeStepProcessReports
    ? STEP_PROCESS_STATUS_SQL
    : DELIVERABLE_STATUS_SQL
  const baseSql = reportRowsBaseSql(statusSql, hasPlanTable)
  const clauses: string[] = ['r.id = ?']
  const params: (string | number)[] = [reportId]
  if (opts?.ticketId) {
    clauses.push('r.ticket_id = ?')
    params.push(opts.ticketId)
  }
  if (typeof opts?.planId === 'number') {
    clauses.push('t.plan_id = ?')
    params.push(opts.planId)
  }
  if (trimmedInitiator !== undefined) {
    clauses.push(INITIATOR_PLACEMENT_SQL)
    params.push(trimmedInitiator)
  }

  const row = db
    .prepare(`${baseSql} AND ${clauses.join(' AND ')} LIMIT 1`)
    .get(...params) as unknown as RawDeliverableRow | undefined
  return row ? mapDeliverableRow(row) : null
}

function queryReportRowsForTickets(
  db: Db,
  statusCondition: string,
  ticketIds: string[],
  opts?: {
    planId?: number
    initiator?: string
    excludeReportIds?: readonly number[]
    includeBody?: boolean
  },
): DeliverableReportRow[] {
  if (ticketIds.length === 0) return []
  const trimmedInitiator = opts?.initiator !== undefined ? opts.initiator.trim() : undefined
  if (trimmedInitiator !== undefined && !trimmedInitiator) return []
  const hasPlanTable = tableExists(db, 'plan')
  if (typeof opts?.planId === 'number' && !hasPlanTable) return []

  const includeBody = opts?.includeBody !== false
  const baseSql = reportRowsBaseSql(statusCondition, hasPlanTable, false, includeBody)
  const extraClauses: string[] = []
  const extraParams: (string | number)[] = []
  if (typeof opts?.planId === 'number') {
    extraClauses.push('t.plan_id = ?')
    extraParams.push(opts.planId)
  }
  if (trimmedInitiator !== undefined) {
    extraClauses.push(INITIATOR_PLACEMENT_SQL)
    extraParams.push(trimmedInitiator)
  }
  const uniqueExcludeReportIds = opts?.excludeReportIds
    ? [...new Set(opts.excludeReportIds.filter((id) => Number.isInteger(id) && id > 0))]
    : []
  if (uniqueExcludeReportIds.length > 0 && uniqueExcludeReportIds.length <= 200) {
    extraClauses.push(`r.id NOT IN (${uniqueExcludeReportIds.map(() => '?').join(', ')})`)
    extraParams.push(...uniqueExcludeReportIds)
  }
  const extraWhere = extraClauses.length > 0 ? ` AND ${extraClauses.join(' AND ')}` : ''

  const out: DeliverableReportRow[] = []
  let chunkCount = 0
  forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
    chunkCount++
    const rows = db
      .prepare(
        `${baseSql} AND r.ticket_id IN (${placeholders})${extraWhere} ORDER BY r.at DESC, r.id DESC`,
      )
      .all(...chunk, ...extraParams) as unknown as RawDeliverableRow[]
    for (const r of rows) out.push(mapDeliverableRow(r))
  })
  if (chunkCount > 1) {
    out.sort((a, b) => b.at - a.at || b.id - a.id)
  }
  return out
}

export function listDeliverableReportRowsForTickets(
  db: Db,
  ticketIds: string[],
  opts?: {
    planId?: number
    initiator?: string
    excludeReportIds?: readonly number[]
    includeBody?: boolean
  },
): DeliverableReportRow[] {
  return queryReportRowsForTickets(db, DELIVERABLE_STATUS_SQL, ticketIds, opts)
}

export function listDeliverableReportRowsForPlans(
  db: Db,
  planIds: readonly number[],
  opts?: { initiator?: string },
): DeliverableReportRow[] {
  if (planIds.length === 0) return []
  const trimmedInitiator = opts?.initiator !== undefined ? opts.initiator.trim() : undefined
  if (trimmedInitiator !== undefined && !trimmedInitiator) return []
  if (!tableExists(db, 'plan')) return []

  const baseSql = reportRowsBaseSql(DELIVERABLE_STATUS_SQL, true)
  const extraWhere = trimmedInitiator !== undefined ? ` AND ${INITIATOR_PLACEMENT_SQL}` : ''
  const extraParams = trimmedInitiator !== undefined ? [trimmedInitiator] : []
  const out: DeliverableReportRow[] = []
  let chunkCount = 0
  forEachPositiveIntIdChunk(planIds, (chunk, placeholders) => {
    chunkCount++
    const rows = db
      .prepare(
        `${baseSql} AND t.plan_id IN (${placeholders})${extraWhere} ORDER BY r.at DESC, r.id DESC`,
      )
      .all(...chunk, ...extraParams) as unknown as RawDeliverableRow[]
    for (const r of rows) out.push(mapDeliverableRow(r))
  })
  if (chunkCount > 1) {
    out.sort((a, b) => b.at - a.at || b.id - a.id)
  }
  return out
}

function escapeLikeLiteral(value: string): string {
  return value.replace(/[\\%_]/g, '\\$&')
}

export function listDeliverableReportRowsForPrs(
  db: Db,
  normalizedPrUrls: readonly string[],
  opts?: { planId?: number; initiator?: string; excludeTicketIds?: readonly string[] },
): DeliverableReportRow[] {
  const uniquePrs = [...new Set(normalizedPrUrls.map((u) => u.trim()).filter(Boolean))]
  if (uniquePrs.length === 0) return []
  const trimmedInitiator = opts?.initiator !== undefined ? opts.initiator.trim() : undefined
  if (trimmedInitiator !== undefined && !trimmedInitiator) return []
  const hasPlanTable = tableExists(db, 'plan')
  if (typeof opts?.planId === 'number' && !hasPlanTable) return []

  const baseSql = reportRowsBaseSql(DELIVERABLE_STATUS_SQL, hasPlanTable)
  const extraClauses: string[] = ["json_valid(r.data) AND json_type(r.data, '$.pr') = 'text'"]
  const extraParams: (string | number)[] = []
  if (typeof opts?.planId === 'number') {
    extraClauses.push('t.plan_id = ?')
    extraParams.push(opts.planId)
  }
  if (trimmedInitiator !== undefined) {
    extraClauses.push(INITIATOR_PLACEMENT_SQL)
    extraParams.push(trimmedInitiator)
  }
  const uniqueExclude = opts?.excludeTicketIds
    ? [...new Set(opts.excludeTicketIds.filter(Boolean))]
    : []
  if (uniqueExclude.length > 0 && uniqueExclude.length <= 200) {
    extraClauses.push(`r.ticket_id NOT IN (${uniqueExclude.map(() => '?').join(', ')})`)
    extraParams.push(...uniqueExclude)
  }
  const extraWhere = extraClauses.length > 0 ? ` AND ${extraClauses.join(' AND ')}` : ''

  const PR_CHUNK_SIZE = 50
  const out: DeliverableReportRow[] = []
  let chunkCount = 0
  for (let i = 0; i < uniquePrs.length; i += PR_CHUNK_SIZE) {
    chunkCount++
    const chunk = uniquePrs.slice(i, i + PR_CHUNK_SIZE)
    const prPredicates: string[] = []
    const prParams: string[] = []
    for (const normPr of chunk) {
      const esc = escapeLikeLiteral(normPr)
      prPredicates.push(
        "(lower(rtrim(trim(json_extract(r.data, '$.pr')), '/')) = ? OR trim(json_extract(r.data, '$.pr')) LIKE ? ESCAPE '\\' OR trim(json_extract(r.data, '$.pr')) LIKE ? ESCAPE '\\' OR trim(json_extract(r.data, '$.pr')) LIKE ? ESCAPE '\\')",
      )
      prParams.push(normPr.toLowerCase(), `${esc}/%`, `${esc}?%`, `${esc}#%`)
    }
    const rows = db
      .prepare(
        `${baseSql}${extraWhere} AND (${prPredicates.join(' OR ')}) ORDER BY r.at DESC, r.id DESC`,
      )
      .all(...extraParams, ...prParams) as unknown as RawDeliverableRow[]
    for (const r of rows) out.push(mapDeliverableRow(r))
  }
  if (chunkCount > 1) {
    out.sort((a, b) => b.at - a.at || b.id - a.id)
  }
  return out
}

export interface DeliverableCountReportRow {
  id: number
  ticketId: string
  assignmentId: string
  origin: string | null
  data: string
  at: number
  hasRole: boolean
  longLived: boolean
}

type RawDeliverableCountRow = {
  id: number
  ticket_id: string
  assignment_id: string
  origin: string | null
  data: string
  at: number
  has_role: number
  long_lived: number
}

const TICKET_HAS_ROLE_SQL = `CASE
  WHEN t.placement IS NOT NULL
    AND json_valid(t.placement)
    AND json_type(t.placement) = 'object'
    AND json_type(t.placement, '$.role') = 'text'
    AND json_extract(t.placement, '$.role') != ''
  THEN 1
  ELSE 0
END AS has_role`

const TICKET_LONG_LIVED_SQL = `CASE
  WHEN json_valid(t.mandate)
    AND json_type(t.mandate) = 'object'
    AND (
      json_type(t.mandate, '$.longLived') IN ('true', 'object', 'array')
      OR (json_type(t.mandate, '$.longLived') IN ('integer', 'real') AND json_extract(t.mandate, '$.longLived') != 0)
      OR (json_type(t.mandate, '$.longLived') = 'text' AND json_extract(t.mandate, '$.longLived') != '')
    )
  THEN 1
  ELSE 0
END AS long_lived`

export function listDeliverableCountReportRowsForTickets(
  db: Db,
  ticketIds: readonly string[],
): DeliverableCountReportRow[] {
  const uniqueIds = [...new Set(ticketIds.filter(Boolean))]
  if (uniqueIds.length === 0) return []
  const out: DeliverableCountReportRow[] = []
  for (let i = 0; i < uniqueIds.length; i += 500) {
    const chunk = uniqueIds.slice(i, i + 500)
    const placeholders = chunk.map(() => '?').join(', ')
    const rows = db
      .prepare(
        `SELECT r.id, r.ticket_id, r.assignment_id, r.origin, ${COMPACT_REPORT_DATA_SQL}, r.at, ${TICKET_HAS_ROLE_SQL}, ${TICKET_LONG_LIVED_SQL}
           FROM report r
           JOIN ticket t ON t.id = r.ticket_id
           LEFT JOIN assignment a ON a.id = r.assignment_id
          WHERE ${DELIVERABLE_STATUS_SQL}
            AND COALESCE(a.role, 'work') != 'review'
            AND (r.origin IS NULL OR r.origin NOT IN ('review', 'system', 'handback'))
            AND r.assignment_id NOT LIKE 'A-handback-%'
            AND r.ticket_id IN (${placeholders})
          ORDER BY r.at DESC, r.id DESC`,
      )
      .all(...chunk) as unknown as RawDeliverableCountRow[]
    for (const r of rows) {
      out.push({
        id: r.id,
        ticketId: r.ticket_id,
        assignmentId: r.assignment_id,
        origin: r.origin,
        data: r.data,
        at: r.at,
        hasRole: Boolean(r.has_role),
        longLived: Boolean(r.long_lived),
      })
    }
  }
  return out
}

export function listStepProcessReportRowsForTickets(
  db: Db,
  ticketIds: string[],
  opts?: {
    planId?: number
    initiator?: string
    excludeReportIds?: readonly number[]
    includeBody?: boolean
  },
): DeliverableReportRow[] {
  return queryReportRowsForTickets(db, STEP_PROCESS_STATUS_SQL, ticketIds, opts)
}

export function getReportStatusAndData(
  db: Db,
  reportId: number,
): { status: string; data: string } | undefined {
  const row = db.prepare('SELECT status, data FROM report WHERE id = ?').get(reportId) as
    | { status: string; data: string }
    | undefined
  return row ? { status: row.status, data: row.data } : undefined
}

export function getReportsStatusAndDataByIds(
  db: Db,
  reportIds: readonly number[],
): Map<number, { status: string; data: string }> {
  const unique = [...new Set(reportIds.filter((id) => Number.isFinite(id)))]
  const out = new Map<number, { status: string; data: string }>()
  if (unique.length === 0) return out
  for (let i = 0; i < unique.length; i += 500) {
    const chunk = unique.slice(i, i + 500)
    const placeholders = chunk.map(() => '?').join(', ')
    const rows = db
      .prepare(`SELECT id, status, data FROM report WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: number; status: string; data: string }[]
    for (const r of rows) {
      out.set(r.id, { status: r.status, data: r.data })
    }
  }
  return out
}

export function getLatestReportForAssignment(
  db: Db,
  assignmentId: string,
): { status: string; data: string } | undefined {
  const row = db
    .prepare('SELECT status, data FROM report WHERE assignment_id = ? ORDER BY id DESC LIMIT 1')
    .get(assignmentId) as { status: string; data: string } | undefined
  return row ? { status: row.status, data: row.data } : undefined
}

export function listLatestReportsByAssignments(
  db: Db,
  assignmentIds: readonly string[],
): Map<string, { status: string; data: string }> {
  const unique = [...new Set(assignmentIds.filter(Boolean))]
  const out = new Map<string, { status: string; data: string }>()
  if (unique.length === 0) return out
  for (let i = 0; i < unique.length; i += 500) {
    const chunk = unique.slice(i, i + 500)
    const placeholders = chunk.map(() => '?').join(', ')
    const rows = db
      .prepare(
        `SELECT r.assignment_id, r.status, r.data
           FROM report r
           JOIN (
             SELECT assignment_id, MAX(id) AS max_id
               FROM report
              WHERE assignment_id IN (${placeholders})
              GROUP BY assignment_id
           ) latest ON latest.max_id = r.id`,
      )
      .all(...chunk) as unknown as { assignment_id: string; status: string; data: string }[]
    for (const r of rows) {
      out.set(r.assignment_id, { status: r.status, data: r.data })
    }
  }
  return out
}

export function listTicketActivityAfter(
  db: Db,
  ticketId: string,
  afterId: number,
  limit?: number,
): ActivityView[] {
  const rows = db
    .prepare(
      `SELECT id, assignment_id, kind, text, meta, at FROM activity WHERE ticket_id = ? AND id > ? ORDER BY id DESC${limit ? ' LIMIT ?' : ''}`,
    )
    .all(
      ...(limit ? [ticketId, afterId, limit] : [ticketId, afterId]),
    ) as unknown as RawActivityRow[]
  return rows.reverse().map(mapActivityRow)
}

export function listRecentTicketActivities(db: Db, ticketId: string, limit = 5): ActivityView[] {
  const rows = db
    .prepare(
      'SELECT id, assignment_id, kind, text, meta, at FROM activity WHERE ticket_id = ? ORDER BY id DESC LIMIT ?',
    )
    .all(ticketId, limit) as unknown as RawActivityRow[]
  return rows.reverse().map(mapActivityRow)
}

export function mapSlimActivitySummary(r: {
  id: number
  assignment_id: string
  kind: string
  text: string
  meta: string | null
  at: number
}): ActivityView {
  const mapped = mapActivityRow(r)
  if (mapped.meta) {
    const { output: _, inputSummary: __, thinkingText: ___, ...slimMeta } = mapped.meta
    mapped.meta = Object.keys(slimMeta).length > 0 ? slimMeta : undefined
  }
  if (!mapped.meta) delete mapped.meta
  return mapped
}

export function listTicketActivitySummaries(
  db: Db,
  ticketIds?: string | readonly string[],
): Map<string, { latest: ActivityView; count: number }> {
  type RawSummaryRow = RawActivityRow & { ticket_id: string; cnt: number }
  const out = new Map<string, { latest: ActivityView; count: number }>()
  const addRows = (rows: RawSummaryRow[]) => {
    for (const r of rows) {
      out.set(r.ticket_id, {
        latest: mapSlimActivitySummary(r),
        count: r.cnt,
      })
    }
  }
  if (typeof ticketIds === 'string') {
    try {
      const rows = db
        .prepare(
          `SELECT s.ticket_id, a.id, a.assignment_id, a.kind, a.text, a.meta, a.at, s.activity_count AS cnt
             FROM ticket_summary s
             JOIN activity a ON a.id = s.latest_activity_id
            WHERE s.ticket_id = ?
              AND s.latest_activity_id IS NOT NULL`,
        )
        .all(ticketIds) as unknown as RawSummaryRow[]
      addRows(rows)
      return out
    } catch (err) {
      if (!isMissingTicketSummaryError(db, err)) throw err
      const rows = db
        .prepare(
          `SELECT a.ticket_id, a.id, a.assignment_id, a.kind, a.text, a.meta, a.at, stats.cnt
             FROM (
               SELECT ticket_id, MAX(id) AS max_id, COUNT(*) AS cnt
                 FROM activity
                WHERE ticket_id = ?
                GROUP BY ticket_id
             ) stats
             JOIN activity a ON a.id = stats.max_id`,
        )
        .all(ticketIds) as unknown as RawSummaryRow[]
      addRows(rows)
      return out
    }
  }
  if (ticketIds !== undefined) {
    try {
      forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
        const rows = db
          .prepare(
            `SELECT s.ticket_id, a.id, a.assignment_id, a.kind, a.text, a.meta, a.at, s.activity_count AS cnt
               FROM ticket_summary s
               JOIN activity a ON a.id = s.latest_activity_id
              WHERE s.ticket_id IN (${placeholders})
                AND s.latest_activity_id IS NOT NULL`,
          )
          .all(...chunk) as unknown as RawSummaryRow[]
        addRows(rows)
      })
      return out
    } catch (err) {
      if (!isMissingTicketSummaryError(db, err)) throw err
      out.clear()
      forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
        const rows = db
          .prepare(
            `SELECT a.ticket_id, a.id, a.assignment_id, a.kind, a.text, a.meta, a.at, stats.cnt
               FROM (
                 SELECT ticket_id, MAX(id) AS max_id, COUNT(*) AS cnt
                   FROM activity
                  WHERE ticket_id IN (${placeholders})
                  GROUP BY ticket_id
               ) stats
               JOIN activity a ON a.id = stats.max_id`,
          )
          .all(...chunk) as unknown as RawSummaryRow[]
        addRows(rows)
      })
      return out
    }
  }
  try {
    const rows = db
      .prepare(
        `SELECT s.ticket_id, a.id, a.assignment_id, a.kind, a.text, a.meta, a.at, s.activity_count AS cnt
           FROM ticket_summary s
           JOIN activity a ON a.id = s.latest_activity_id
          WHERE s.latest_activity_id IS NOT NULL`,
      )
      .all() as unknown as RawSummaryRow[]
    addRows(rows)
    return out
  } catch (err) {
    if (!isMissingTicketSummaryError(db, err)) throw err
    const rows = db
      .prepare(
        `SELECT a.ticket_id, a.id, a.assignment_id, a.kind, a.text, a.meta, a.at, stats.cnt
           FROM (
             SELECT ticket_id, MAX(id) AS max_id, COUNT(*) AS cnt
               FROM activity
              GROUP BY ticket_id
           ) stats
           JOIN activity a ON a.id = stats.max_id`,
      )
      .all() as unknown as RawSummaryRow[]
    addRows(rows)
    return out
  }
}

export function getLatestNonProgressReport(db: Db, ticketId: string): ReportSummaryRow | undefined {
  const row = db
    .prepare(
      "SELECT id, assignment_id, status, data, at FROM report WHERE ticket_id = ? AND status != 'progress' ORDER BY id DESC LIMIT 1",
    )
    .get(ticketId) as RawReportRow | undefined
  return row ? mapReportRow(row) : undefined
}

export function listLatestNonProgressReportsForTickets(
  db: Db,
  ticketIds: readonly string[],
): Map<string, ReportSummaryRow> {
  const out = new Map<string, ReportSummaryRow>()
  type RawTicketReportRow = RawReportRow & { ticket_id: string }
  forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
    const rows = db
      .prepare(
        `SELECT r.ticket_id, r.id, r.assignment_id, r.status, r.data, r.at
           FROM (
             SELECT ticket_id, MAX(id) AS max_id
               FROM report
              WHERE ticket_id IN (${placeholders}) AND status != 'progress'
              GROUP BY ticket_id
           ) latest
           JOIN report r ON r.id = latest.max_id`,
      )
      .all(...chunk) as unknown as RawTicketReportRow[]
    for (const r of rows) {
      out.set(r.ticket_id, mapReportRow(r))
    }
  })
  return out
}

export function getReportWithTicketPlan(
  db: Db,
  reportId: number,
):
  | {
      id: number
      ticketId: string
      status: string
      data: string
      at: number
      planId: number | null
    }
  | undefined {
  const row = db
    .prepare(
      `SELECT r.id, r.ticket_id, r.status, r.data, r.at, t.plan_id
         FROM report r
         JOIN ticket t ON t.id = r.ticket_id
        WHERE r.id = ?`,
    )
    .get(reportId) as
    | {
        id: number
        ticket_id: string
        status: string
        data: string
        at: number
        plan_id: number | null
      }
    | undefined
  if (!row) return undefined
  return {
    id: row.id,
    ticketId: row.ticket_id,
    status: row.status,
    data: row.data,
    at: row.at,
    planId: row.plan_id,
  }
}

export function getReportWithContext(
  db: Db,
  reportId: number,
):
  | {
      ticketId: string
      assignmentId: string
      status: string
      data: string
      role: 'work' | 'review'
      shortName: string
      ended: string | null
      mandate: string
    }
  | undefined {
  const row = db
    .prepare(
      `SELECT r.ticket_id, r.assignment_id, r.status, r.data, a.role, t.short_name, t.ended, t.mandate
         FROM report r
         JOIN assignment a ON a.id = r.assignment_id
         JOIN ticket t ON t.id = r.ticket_id
        WHERE r.id = ?`,
    )
    .get(reportId) as
    | {
        ticket_id: string
        assignment_id: string
        status: string
        data: string
        role: 'work' | 'review'
        short_name: string
        ended: string | null
        mandate: string
      }
    | undefined
  if (!row) return undefined
  return {
    ticketId: row.ticket_id,
    assignmentId: row.assignment_id,
    status: row.status,
    data: row.data,
    role: row.role,
    shortName: row.short_name,
    ended: row.ended,
    mandate: row.mandate,
  }
}

export function getReportTicketSummary(
  db: Db,
  reportId: number,
): { ticketId: string; status: string; data: string } | undefined {
  const row = db
    .prepare('SELECT ticket_id, status, data FROM report WHERE id = ?')
    .get(reportId) as { ticket_id: string; status: string; data: string } | undefined
  if (!row) return undefined
  return { ticketId: row.ticket_id, status: row.status, data: row.data }
}

export function listAssignmentsDetailedForTicket(
  db: Db,
  ticketId: string,
): {
  id: string
  role: string
  status: string
  accepted: boolean
  endedReason: string | null
  sessionRef: string | null
}[] {
  const rows = db
    .prepare(
      'SELECT id, role, status, accepted, ended_reason, session_ref FROM assignment WHERE ticket_id = ? ORDER BY created_at, rowid',
    )
    .all(ticketId) as unknown as {
    id: string
    role: string
    status: string
    accepted: number
    ended_reason: string | null
    session_ref: string | null
  }[]
  return rows.map((a) => ({
    id: a.id,
    role: a.role,
    status: a.status,
    accepted: !!a.accepted,
    endedReason: a.ended_reason,
    sessionRef: a.session_ref,
  }))
}

export function hasSoloBlockingWorkAssignment(db: Db, ticketId: string): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM assignment WHERE ticket_id = ? AND role = 'work' AND (status != 'ended' OR accepted = 1) LIMIT 1",
    )
    .get(ticketId)
}

export function hasAnyWorkAssignment(db: Db, ticketId: string): boolean {
  return !!db
    .prepare("SELECT 1 FROM assignment WHERE ticket_id = ? AND role = 'work' LIMIT 1")
    .get(ticketId)
}

export function getAssignmentForSteer(
  db: Db,
  assignmentId: string,
  ticketId: string,
):
  | { id: string; status: string; role: string; sessionRef: string | null; accepted: boolean }
  | undefined {
  const row = db
    .prepare(
      'SELECT id, status, role, session_ref, accepted FROM assignment WHERE id = ? AND ticket_id = ?',
    )
    .get(assignmentId, ticketId) as
    | { id: string; status: string; role: string; session_ref: string | null; accepted: number }
    | undefined
  if (!row) return undefined
  return {
    id: row.id,
    status: row.status,
    role: row.role,
    sessionRef: row.session_ref,
    accepted: !!row.accepted,
  }
}

export function getAssignmentForReviewFollowUp(
  db: Db,
  assignmentId: string,
): { sessionRef: string | null; prompt: string; context: string } | undefined {
  const row = db
    .prepare('SELECT session_ref, prompt, context FROM assignment WHERE id = ?')
    .get(assignmentId) as
    | { session_ref: string | null; prompt: string; context: string }
    | undefined
  if (!row) return undefined
  return { sessionRef: row.session_ref, prompt: row.prompt, context: row.context }
}

export function hasUnreportedActiveWorkAssignment(db: Db, ticketId: string): boolean {
  return !!db
    .prepare(
      `SELECT 1
         FROM assignment a
        WHERE a.ticket_id = ?
          AND a.role = 'work'
          AND a.status IN ('pending', 'running')
          AND NOT EXISTS (
            SELECT 1 FROM report r
             WHERE r.assignment_id = a.id
               AND r.status != 'progress'
          )
        LIMIT 1`,
    )
    .get(ticketId)
}

export function hasActiveWorkAssignment(db: Db, ticketId: string): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM assignment WHERE ticket_id = ? AND role = 'work' AND status IN ('pending', 'running') LIMIT 1",
    )
    .get(ticketId)
}

export function hasWorkerReadyReport(db: Db, ticketId: string): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM report r JOIN assignment a ON a.id = r.assignment_id WHERE r.ticket_id = ? AND a.role = 'work' AND r.status = 'ready' LIMIT 1",
    )
    .get(ticketId)
}

export function getLatestWorkAssignmentId(db: Db, ticketId: string): string | undefined {
  const row = db
    .prepare(
      "SELECT id FROM assignment WHERE ticket_id = ? AND role = 'work' ORDER BY created_at DESC, rowid DESC LIMIT 1",
    )
    .get(ticketId) as { id: string } | undefined
  return row?.id
}

export function insertEndedDirectAssignmentWithDepth(
  db: Db,
  input: { id: string; ticketId: string; endedReason: string; createdAt: number; depth: number },
): void {
  db.prepare(
    "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, session_ref, accepted, attempt, ended_reason, created_at) VALUES (?, ?, 'ended', 'work', '', '[]', NULL, 0, 1, ?, ?)",
  ).run(input.id, input.ticketId, input.endedReason, input.createdAt)
  db.prepare('INSERT INTO assignment_depth (assignment_id, depth) VALUES (?, ?)').run(
    input.id,
    input.depth,
  )
}

export function appendTicketActivityIfChanged(
  db: Db,
  input: {
    ticketId: string
    assignmentId: string
    kind: ActivityKind
    text: string
    meta?: ActivityMeta
    at: number
  },
): ActivityView | undefined {
  const last = db
    .prepare('SELECT kind, text FROM activity WHERE ticket_id = ? ORDER BY id DESC LIMIT 1')
    .get(input.ticketId) as { kind: string; text: string } | undefined
  if (last && last.kind === input.kind && last.text === input.text) return undefined
  return insertActivity(db, input)
}
