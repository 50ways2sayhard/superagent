import type { Db } from '../store/db.ts'
import { tableExists } from './kv.ts'
import { forEachStringIdChunk } from './sql.ts'

export type QuestionCallerKind = 'router' | 'role' | 'plan'
export type QuestionStatus = 'pending' | 'answered' | 'dismissed' | 'declined'

/** Who answers: the person, or the Router answering a PlanSession's question. */
export type QuestionTargetKind = 'human' | 'router'

export interface QuestionOptionPayload {
  key: string
  label?: string
  description?: string
}

export interface QuestionItemPayload {
  id: string
  prompt: string
  multiSelect?: boolean
  options?: QuestionOptionPayload[]
  freeTextPlaceholder?: string
}

export interface QuestionAnswerItem {
  questionId: string
  selectedKeys?: string[]
  text?: string
}

export interface UserQuestionRecord {
  id: string
  callerKind: QuestionCallerKind
  targetKind: QuestionTargetKind
  role?: string
  ticketId?: string
  planId?: number
  triggerId?: string
  threadId?: string
  channelTo: string
  initiator: string
  title?: string
  context?: string
  relatedTicketIds?: string[]
  questions: QuestionItemPayload[]
  status: QuestionStatus
  answers?: QuestionAnswerItem[]
  declineReason?: string
  answeredBy?: string
  answeredAt?: number
  createdAt: number
  whyBlocked?: string
}

export interface QuestionTargetMeta {
  id: string
  initiator: string
  ticketId?: string
  planId?: number
  to?: string
}

type RawUserQuestionRow = {
  id: string
  caller_kind: string
  role: string | null
  ticket_id: string | null
  plan_id: number | null
  trigger_id: string | null
  thread_id: string | null
  channel_to: string
  initiator: string
  title: string | null
  context_markdown: string | null
  related_ticket_ids_json: string | null
  questions_json: string
  status: string
  answers_json: string | null
  answered_by: string | null
  answered_at: number | null
  created_at: number
  target_kind: string | null
  decline_reason: string | null
  why_blocked: string | null
}

function parseQuestionItems(raw: string): QuestionItemPayload[] {
  try {
    return JSON.parse(raw) as QuestionItemPayload[]
  } catch {
    return []
  }
}

function parseRelatedTicketIds(raw: string | null): string[] | undefined {
  if (!raw) return undefined
  try {
    const parsed = JSON.parse(raw) as unknown
    if (!Array.isArray(parsed)) return undefined
    const out = parsed
      .filter((item): item is string => typeof item === 'string')
      .map((s) => s.trim())
      .filter(Boolean)
    return out.length > 0 ? out : undefined
  } catch {
    return undefined
  }
}

function parseAnswerItems(raw: string | null): QuestionAnswerItem[] | undefined {
  if (!raw) return undefined
  try {
    const parsed = JSON.parse(raw) as QuestionAnswerItem[]
    return Array.isArray(parsed) && parsed.length > 0 ? parsed : undefined
  } catch {
    return undefined
  }
}

function mapQuestionRow(row: RawUserQuestionRow): UserQuestionRecord {
  const answers = parseAnswerItems(row.answers_json)
  const relatedTicketIds = parseRelatedTicketIds(row.related_ticket_ids_json)
  return {
    id: row.id,
    callerKind: row.caller_kind as QuestionCallerKind,
    targetKind: row.target_kind === 'router' ? 'router' : 'human',
    ...(row.role ? { role: row.role } : {}),
    ...(row.ticket_id ? { ticketId: row.ticket_id } : {}),
    ...(typeof row.plan_id === 'number' ? { planId: row.plan_id } : {}),
    ...(row.trigger_id ? { triggerId: row.trigger_id } : {}),
    ...(row.thread_id ? { threadId: row.thread_id } : {}),
    channelTo: row.channel_to,
    initiator: row.initiator,
    ...(row.title ? { title: row.title } : {}),
    ...(row.context_markdown ? { context: row.context_markdown } : {}),
    ...(relatedTicketIds ? { relatedTicketIds } : {}),
    questions: parseQuestionItems(row.questions_json),
    status: row.status as QuestionStatus,
    ...(answers ? { answers } : {}),
    ...(row.decline_reason ? { declineReason: row.decline_reason } : {}),
    ...(row.answered_by ? { answeredBy: row.answered_by } : {}),
    ...(typeof row.answered_at === 'number' ? { answeredAt: row.answered_at } : {}),
    createdAt: row.created_at,
    ...(row.why_blocked ? { whyBlocked: row.why_blocked } : {}),
  }
}

export function getQuestionTargetMeta(db: Db, questionId: string): QuestionTargetMeta | undefined {
  if (!tableExists(db, 'user_question')) return undefined
  const row = db
    .prepare('SELECT id, initiator, ticket_id, plan_id, channel_to FROM user_question WHERE id = ?')
    .get(questionId) as
    | {
        id: string
        initiator: string
        ticket_id: string | null
        plan_id: number | null
        channel_to: string | null
      }
    | undefined
  if (!row) return undefined
  return {
    id: row.id,
    initiator: row.initiator,
    ...(row.ticket_id ? { ticketId: row.ticket_id } : {}),
    ...(typeof row.plan_id === 'number' ? { planId: row.plan_id } : {}),
    ...(row.channel_to ? { to: row.channel_to } : {}),
  }
}

export interface PendingHumanQuestionBriefRow {
  id: string
  callerKind: string
  ticketId?: string
  planId?: number
  initiator: string
  createdAt: number
}

type RawPendingHumanQuestionRow = {
  id: string
  caller_kind: string
  ticket_id: string | null
  plan_id: number | null
  initiator: string
  created_at: number
}

function mapPendingHumanQuestionRow(r: RawPendingHumanQuestionRow): PendingHumanQuestionBriefRow {
  return {
    id: r.id,
    callerKind: r.caller_kind,
    ...(r.ticket_id ? { ticketId: r.ticket_id } : {}),
    ...(typeof r.plan_id === 'number' ? { planId: r.plan_id } : {}),
    initiator: r.initiator,
    createdAt: r.created_at,
  }
}

export function getPendingHumanQuestionBriefRow(
  db: Db,
  questionId: string,
  initiator?: string,
): PendingHumanQuestionBriefRow | undefined {
  if (!tableExists(db, 'user_question')) return undefined
  const row = initiator
    ? (db
        .prepare(
          "SELECT id, caller_kind, ticket_id, plan_id, initiator, created_at FROM user_question WHERE id = ? AND status = 'pending' AND target_kind = 'human' AND initiator = ?",
        )
        .get(questionId, initiator) as RawPendingHumanQuestionRow | undefined)
    : (db
        .prepare(
          "SELECT id, caller_kind, ticket_id, plan_id, initiator, created_at FROM user_question WHERE id = ? AND status = 'pending' AND target_kind = 'human'",
        )
        .get(questionId) as RawPendingHumanQuestionRow | undefined)
  return row ? mapPendingHumanQuestionRow(row) : undefined
}

export function listPendingHumanQuestions(
  db: Db,
  initiator?: string,
): PendingHumanQuestionBriefRow[] {
  if (!tableExists(db, 'user_question')) return []
  const rows = initiator
    ? (db
        .prepare(
          "SELECT id, caller_kind, ticket_id, plan_id, initiator, created_at FROM user_question WHERE status = 'pending' AND target_kind = 'human' AND initiator = ? ORDER BY created_at DESC, id DESC",
        )
        .all(initiator) as unknown as RawPendingHumanQuestionRow[])
    : (db
        .prepare(
          "SELECT id, caller_kind, ticket_id, plan_id, initiator, created_at FROM user_question WHERE status = 'pending' AND target_kind = 'human' ORDER BY created_at DESC, id DESC",
        )
        .all() as unknown as RawPendingHumanQuestionRow[])
  return rows.map(mapPendingHumanQuestionRow)
}

export function getQuestionById(db: Db, questionId: string): UserQuestionRecord | undefined {
  const row = db.prepare('SELECT * FROM user_question WHERE id = ?').get(questionId) as
    | RawUserQuestionRow
    | undefined
  return row ? mapQuestionRow(row) : undefined
}

export function listQuestionsByIds(
  db: Db,
  questionIds: readonly string[],
): Map<string, UserQuestionRecord> {
  const out = new Map<string, UserQuestionRecord>()
  forEachStringIdChunk(questionIds, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT * FROM user_question WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as RawUserQuestionRow[]
    for (const row of rows) {
      out.set(row.id, mapQuestionRow(row))
    }
  })
  return out
}

export function getPendingRouterQuestionById(
  db: Db,
  questionId: string,
): UserQuestionRecord | undefined {
  const row = db
    .prepare(
      "SELECT * FROM user_question WHERE id = ? AND status = 'pending' AND target_kind = 'router'",
    )
    .get(questionId) as RawUserQuestionRow | undefined
  return row ? mapQuestionRow(row) : undefined
}

export function listQuestionRecords(
  db: Db,
  opts?: {
    status?: QuestionStatus
    ticketId?: string
    planId?: number
    initiator?: string
    limit?: number
  },
): UserQuestionRecord[] {
  const where: string[] = []
  const params: (string | number)[] = []
  if (opts?.status) {
    where.push('status = ?')
    params.push(opts.status)
  }
  if (opts?.ticketId) {
    where.push('ticket_id = ?')
    params.push(opts.ticketId)
  }
  if (typeof opts?.planId === 'number') {
    where.push('plan_id = ?')
    params.push(opts.planId)
  }
  if (opts?.initiator) {
    where.push('initiator = ?')
    params.push(opts.initiator)
  }
  const limit = Math.max(1, Math.min(200, Math.floor(opts?.limit ?? 50)))
  const sql = `SELECT * FROM user_question ${where.length ? `WHERE ${where.join(' AND ')}` : ''} ORDER BY created_at DESC, rowid DESC LIMIT ?`
  const rows = db.prepare(sql).all(...params, limit) as unknown as RawUserQuestionRow[]
  return rows.map(mapQuestionRow)
}

export function hasPendingQuestionForTicketRow(db: Db, ticketId: string): boolean {
  return !!db
    .prepare("SELECT 1 FROM user_question WHERE ticket_id = ? AND status = 'pending' LIMIT 1")
    .get(ticketId)
}

export function getLatestPendingQuestionForTicket(
  db: Db,
  ticketId: string,
): { id: string; title?: string; questions: QuestionItemPayload[] } | undefined {
  const row = db
    .prepare(
      "SELECT id, title, questions_json FROM user_question WHERE ticket_id = ? AND status = 'pending' ORDER BY created_at DESC, rowid DESC LIMIT 1",
    )
    .get(ticketId) as { id: string; title: string | null; questions_json: string } | undefined
  if (!row) return undefined
  return {
    id: row.id,
    ...(row.title ? { title: row.title } : {}),
    questions: parseQuestionItems(row.questions_json),
  }
}

export function listLatestPendingQuestionsByTicket(
  db: Db,
): Map<string, { id: string; title?: string; questions: QuestionItemPayload[] }> {
  const rows = db
    .prepare(
      "SELECT id, ticket_id, title, questions_json FROM user_question WHERE ticket_id IS NOT NULL AND status = 'pending' ORDER BY created_at DESC, rowid DESC",
    )
    .all() as unknown as {
    id: string
    ticket_id: string
    title: string | null
    questions_json: string
  }[]
  const out = new Map<string, { id: string; title?: string; questions: QuestionItemPayload[] }>()
  for (const r of rows) {
    if (!out.has(r.ticket_id)) {
      out.set(r.ticket_id, {
        id: r.id,
        ...(r.title ? { title: r.title } : {}),
        questions: parseQuestionItems(r.questions_json),
      })
    }
  }
  return out
}

export function listPendingQuestionsForTicket(
  db: Db,
  ticketId: string,
): { id: string; channelTo: string }[] {
  const rows = db
    .prepare("SELECT id, channel_to FROM user_question WHERE ticket_id = ? AND status = 'pending'")
    .all(ticketId) as unknown as { id: string; channel_to: string }[]
  return rows.map((r) => ({ id: r.id, channelTo: r.channel_to }))
}

export function listPendingRouterQuestionsForPlan(
  db: Db,
  planId: number,
): { id: string; channelTo: string }[] {
  const rows = db
    .prepare(
      "SELECT id, channel_to FROM user_question WHERE plan_id = ? AND target_kind = 'router' AND status = 'pending'",
    )
    .all(planId) as unknown as { id: string; channel_to: string }[]
  return rows.map((r) => ({ id: r.id, channelTo: r.channel_to }))
}

export function listPendingHumanQuestionsForPlan(
  db: Db,
  planId: number,
): { id: string; channelTo: string }[] {
  const rows = db
    .prepare(
      "SELECT id, channel_to FROM user_question WHERE plan_id = ? AND target_kind = 'human' AND status = 'pending'",
    )
    .all(planId) as unknown as { id: string; channel_to: string }[]
  return rows.map((r) => ({ id: r.id, channelTo: r.channel_to }))
}

export function listDeclinedRouterQuestionsForPlan(
  db: Db,
  planId: number,
): QuestionItemPayload[][] {
  const rows = db
    .prepare(
      "SELECT questions_json FROM user_question WHERE plan_id = ? AND target_kind = 'router' AND status = 'declined'",
    )
    .all(planId) as unknown as { questions_json: string }[]
  return rows.map((r) => parseQuestionItems(r.questions_json))
}

export function insertUserQuestion(
  db: Db,
  input: {
    id: string
    callerKind: QuestionCallerKind
    role?: string
    ticketId?: string
    planId?: number
    triggerId?: string
    threadId?: string
    channelTo: string
    initiator: string
    title?: string
    context?: string
    relatedTicketIds?: string[]
    questions: QuestionItemPayload[]
    createdAt: number
    targetKind: QuestionTargetKind
    whyBlocked?: string
  },
): void {
  db.prepare(
    `INSERT INTO user_question
       (id, caller_kind, role, ticket_id, plan_id, trigger_id, thread_id, channel_to, initiator, title, context_markdown, related_ticket_ids_json, questions_json, status, created_at, target_kind, why_blocked)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?)`,
  ).run(
    input.id,
    input.callerKind,
    input.role ?? null,
    input.ticketId ?? null,
    typeof input.planId === 'number' ? input.planId : null,
    input.triggerId ?? null,
    input.threadId ?? null,
    input.channelTo,
    input.initiator,
    input.title ?? null,
    input.context ?? null,
    input.relatedTicketIds?.length ? JSON.stringify(input.relatedTicketIds) : null,
    JSON.stringify(input.questions),
    input.createdAt,
    input.targetKind,
    input.whyBlocked ?? null,
  )
}

export function markQuestionAnswered(
  db: Db,
  input: {
    id: string
    answers: QuestionAnswerItem[]
    answeredBy: string
    answeredAt: number
    requirePending?: boolean
  },
): void {
  const where = input.requirePending ? "id = ? AND status = 'pending'" : 'id = ?'
  db.prepare(
    `UPDATE user_question SET status = 'answered', answers_json = ?, answered_by = ?, answered_at = ? WHERE ${where}`,
  ).run(JSON.stringify(input.answers), input.answeredBy, input.answeredAt, input.id)
}

export function markQuestionDeclined(
  db: Db,
  input: { id: string; reason: string; answeredBy: string; answeredAt: number },
): void {
  db.prepare(
    "UPDATE user_question SET status = 'declined', decline_reason = ?, answered_by = ?, answered_at = ? WHERE id = ? AND status = 'pending'",
  ).run(input.reason, input.answeredBy, input.answeredAt, input.id)
}

export function markQuestionDismissed(
  db: Db,
  input: { id: string; answeredAt: number; answeredBy?: string; requirePending?: boolean },
): void {
  const where = input.requirePending ? "id = ? AND status = 'pending'" : 'id = ?'
  if (input.answeredBy !== undefined) {
    db.prepare(
      `UPDATE user_question SET status = 'dismissed', answered_by = ?, answered_at = ? WHERE ${where}`,
    ).run(input.answeredBy, input.answeredAt, input.id)
  } else {
    db.prepare(`UPDATE user_question SET status = 'dismissed', answered_at = ? WHERE ${where}`).run(
      input.answeredAt,
      input.id,
    )
  }
}

export function hasPendingHumanQuestionForPlan(db: Db, planId: number): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM user_question WHERE plan_id = ? AND target_kind = 'human' AND status = 'pending' LIMIT 1",
    )
    .get(planId)
}

export function hasPendingQuestionForTrigger(db: Db, triggerId: string): boolean {
  return !!db
    .prepare("SELECT 1 FROM user_question WHERE trigger_id = ? AND status = 'pending' LIMIT 1")
    .get(triggerId)
}

export function getQuestionInitiator(db: Db, questionId: string): string | undefined {
  const row = db.prepare('SELECT initiator FROM user_question WHERE id = ?').get(questionId) as
    | { initiator: string | null }
    | undefined
  return row?.initiator ?? undefined
}

export function listQuestionInitiatorsByIds(
  db: Db,
  questionIds: readonly string[],
): Map<string, string> {
  const out = new Map<string, string>()
  forEachStringIdChunk(questionIds, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT id, initiator FROM user_question WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: string; initiator: string | null }[]
    for (const r of rows) {
      if (r.initiator !== null) out.set(r.id, r.initiator)
    }
  })
  return out
}

export function countAnsweredHumanQuestions(db: Db): number {
  if (!tableExists(db, 'user_question')) return 0
  const row = db
    .prepare(
      "SELECT COUNT(*) AS n FROM user_question WHERE target_kind = 'human' AND status = 'answered'",
    )
    .get() as { n: number } | undefined
  return row?.n ?? 0
}
