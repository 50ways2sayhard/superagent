// Standalone structured user-question domain logic (`user_question` table):
// Supports Router, Role, and PlanSession callers with 1..5 questions per card,
// single/multi-select options, per-question free text, and in-place card settlement
// without appending redundant quoted `person` bubbles to `conversation`.
import { randomUUID } from 'node:crypto'
import type { Trigger } from '../../domain/trigger.ts'
import { activeAssignment, deliverFollowUp } from '../engine/assignments.ts'
import {
  enqueueEffect,
  liveTicket,
  loadTrigger,
  notePhase,
  ticketPlacement,
  type Ctx,
} from '../engine/context.ts'
import { journal } from '../store/journal.ts'
import {
  buildPlanQuestionMemoryKey,
  inferQuestionMemoryKey,
  MEMORY_ABSTRACT_MAX,
  MEMORY_CONTENT_MAX,
  normalizeMemoryKey,
  saveMemoryInTx,
  type MemoryRecord,
} from '../services/memory.ts'
import { appendPlanDecisionInTx, enqueuePlanCard } from '../store/plan-state.ts'
import { hasPendingQuestionForTicket, pendingQuestionForTicket } from '../store/ticket-phase.ts'
import { deleteStates } from '../repos/kv.ts'
import { getPlanById, getPlanOwner, getPlanSlug } from '../repos/plans.ts'
import {
  getPendingRouterQuestionById,
  getQuestionById,
  insertUserQuestion,
  listDeclinedRouterQuestionsForPlan,
  listPendingHumanQuestionsForPlan,
  listPendingQuestionsForTicket,
  listPendingRouterQuestionsForPlan,
  listQuestionRecords,
  markQuestionAnswered,
  markQuestionDeclined,
  markQuestionDismissed,
  type QuestionAnswerItem,
  type QuestionCallerKind,
  type QuestionItemPayload,
  type QuestionOptionPayload,
  type QuestionStatus,
  type QuestionTargetKind,
  type UserQuestionRecord,
} from '../repos/questions.ts'
import { insertTicketInput } from '../repos/tickets.ts'
import { insertTriggerRow } from '../repos/triggers.ts'
import { activeSnoozeUntil, clearSnoozeInTx } from '../services/snooze.ts'
import { tx, type Db } from '../store/db.ts'

export type {
  QuestionAnswerItem,
  QuestionCallerKind,
  QuestionItemPayload,
  QuestionOptionPayload,
  QuestionStatus,
  QuestionTargetKind,
}

import {
  MAX_OPTIONS_PER_QUESTION,
  MAX_QUESTIONS_PER_CARD,
  MAX_QUESTION_CONTEXT_CHARS,
  MAX_QUESTION_RELATED_TICKETS,
} from '../../protocol/questions.ts'

export {
  MAX_OPTIONS_PER_QUESTION,
  MAX_QUESTIONS_PER_CARD,
  MAX_QUESTION_CONTEXT_CHARS,
  MAX_QUESTION_RELATED_TICKETS,
}

export interface QuestionCardPayload {
  questionId: string
  callerKind: QuestionCallerKind
  targetKind: QuestionTargetKind
  role?: string
  ticketId?: string
  planId?: number
  planSlug?: string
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
  snoozedUntil?: number
}

export interface AskUserQuestionInput {
  title?: string
  context?: string
  relatedTicketIds?: string[]
  whyBlocked?: string
  questions: Array<{
    id?: string
    prompt: string
    multiSelect?: boolean
    options?: Array<{ key: string; label?: string; description?: string }>
    freeTextPlaceholder?: string
  }>
}

export interface QuestionRememberInput {
  scopeKind: 'global' | 'project' | 'role' | 'plan'
  scopeId?: string
  key?: string
  abstract?: string
}

const REDUNDANT_OPTION_PREFIX_RE =
  /^(?:[（(](?:[A-Ha-h]|[1-8])[）)]\s*|(?:[A-Ha-h]|[1-8])\s*[·•]\s*|(?:[A-Ha-h]|[1-8])[)）]\s*|[A-Ha-h]\s*[.．、:：]\s*|[1-8]\s*[.．、:：](?!\d)\s*|[①-⑧]\s*[.．、:：·\-–—]?\s*)/

export function stripRedundantOptionPrefix(raw: string): string {
  const trimmed = raw.trim()
  if (!trimmed) return ''
  const stripped = trimmed.replace(REDUNDANT_OPTION_PREFIX_RE, '').trim()
  return stripped || trimmed
}

export function normalizeQuestionContext(raw: string | undefined): string | undefined {
  if (typeof raw !== 'string') return undefined
  const trimmed = raw.trim()
  if (!trimmed) return undefined
  return trimmed.slice(0, MAX_QUESTION_CONTEXT_CHARS)
}

export function normalizeRelatedTicketIds(
  raw: string[] | undefined,
  excludeTicketId?: string,
): string[] | undefined {
  if (!Array.isArray(raw) || raw.length === 0) return undefined
  const exclude = excludeTicketId?.trim() || undefined
  const seen = new Set<string>()
  const out: string[] = []
  for (const item of raw) {
    if (out.length >= MAX_QUESTION_RELATED_TICKETS) break
    if (typeof item !== 'string') continue
    const trimmed = item.trim().slice(0, 32)
    if (!trimmed || (exclude && trimmed === exclude) || seen.has(trimmed)) continue
    seen.add(trimmed)
    out.push(trimmed)
  }
  return out.length > 0 ? out : undefined
}

export function normalizeQuestionItems(
  raw: AskUserQuestionInput['questions'] | undefined,
): { ok: true; items: QuestionItemPayload[] } | { ok: false; error: string } {
  if (!Array.isArray(raw) || raw.length === 0) {
    return { ok: false, error: 'at least 1 question is required' }
  }
  if (raw.length > MAX_QUESTIONS_PER_CARD) {
    return {
      ok: false,
      error: `at most ${MAX_QUESTIONS_PER_CARD} questions per ask_user_question call`,
    }
  }
  const usedIds = new Set<string>()
  const items: QuestionItemPayload[] = []
  for (let i = 0; i < raw.length; i++) {
    const q = raw[i]
    const prompt = typeof q?.prompt === 'string' ? q.prompt.trim() : ''
    if (!prompt) {
      return { ok: false, error: `question #${i + 1} prompt cannot be empty` }
    }
    const baseId = typeof q.id === 'string' && q.id.trim() ? q.id.trim().slice(0, 32) : `q${i + 1}`
    let id = baseId
    let suffix = 2
    while (usedIds.has(id)) {
      id = `${baseId.slice(0, 28)}_${suffix++}`
    }
    usedIds.add(id)

    const options: QuestionOptionPayload[] = []
    const seenKeys = new Set<string>()
    for (const o of q.options ?? []) {
      if (options.length >= MAX_OPTIONS_PER_QUESTION) break
      const key = typeof o?.key === 'string' ? o.key.trim().slice(0, 16) : ''
      if (!key || seenKeys.has(key)) continue
      seenKeys.add(key)
      const rawLabel = typeof o.label === 'string' ? o.label.trim() : ''
      const label = rawLabel ? stripRedundantOptionPrefix(rawLabel).slice(0, 80) : ''
      const description =
        typeof o.description === 'string' ? o.description.trim().slice(0, 160) : ''
      options.push({
        key,
        ...(label ? { label } : {}),
        ...(description ? { description } : {}),
      })
    }

    const freeTextPlaceholder =
      typeof q.freeTextPlaceholder === 'string' && q.freeTextPlaceholder.trim()
        ? q.freeTextPlaceholder.trim().slice(0, 80)
        : undefined
    items.push({
      id,
      prompt: prompt.slice(0, 1000),
      ...(q.multiSelect === true ? { multiSelect: true } : {}),
      ...(options.length ? { options } : {}),
      ...(freeTextPlaceholder ? { freeTextPlaceholder } : {}),
    })
  }
  return { ok: true, items }
}

export function formatQuestionSummaryText(
  card: Pick<QuestionCardPayload, 'title' | 'questions' | 'status' | 'answers'>,
): string {
  const parts: string[] = []
  if (card.title?.trim()) parts.push(card.title.trim())
  if (card.questions.length === 1) {
    parts.push(card.questions[0]!.prompt)
  } else if (card.questions.length > 1) {
    parts.push(card.questions.map((q, idx) => `${idx + 1}. ${q.prompt}`).join(' | '))
  }
  if (card.status === 'answered' && card.answers?.length) {
    const ansSummary = formatQuestionAnswersText(card, card.answers)
    if (ansSummary) parts.push(`已答复：${ansSummary}`)
  }
  return parts.join(' — ') || '等待用户回答'
}

/** The picked options (key：label) and free text per question, joined for a one-line summary. */
export function formatQuestionAnswersText(
  card: Pick<QuestionCardPayload, 'questions'>,
  answers: QuestionAnswerItem[],
): string {
  return answers
    .map((a) => {
      const q = card.questions.find((x) => x.id === a.questionId)
      const picks = (a.selectedKeys ?? []).map((k) => {
        const opt = q?.options?.find((o) => o.key === k)
        return opt?.label ? `${opt.key}：${opt.label}` : k
      })
      const chunks = [...picks, ...(a.text?.trim() ? [a.text.trim()] : [])]
      return chunks.join('；')
    })
    .filter(Boolean)
    .join(' | ')
}

export function formatQuestionPlainText(
  card: Pick<QuestionCardPayload, 'questionId' | 'title' | 'context' | 'questions'>,
): string {
  const lines: string[] = []
  if (card.title?.trim()) lines.push(`**${card.title.trim()}**`)
  if (card.context?.trim()) {
    if (lines.length > 0) lines.push('')
    lines.push(card.context.trim())
    lines.push('')
  }
  card.questions.forEach((q, idx) => {
    const prefix = card.questions.length > 1 ? `${idx + 1}. ` : ''
    const hint = q.multiSelect ? ' (multi-select)' : ''
    lines.push(`${prefix}${q.prompt}${hint}`)
    for (const o of q.options ?? []) {
      const label = o.label ? `: ${o.label}` : ''
      const desc = o.description ? ` — ${o.description}` : ''
      lines.push(`  - ${o.key}${label}${desc}`)
    }
  })
  const qid = card.questionId?.trim()
  if (qid) {
    if (lines.length > 0) lines.push('')
    lines.push(`Question ID: ${qid}`)
    lines.push(`Answer via CLI: superagent question answer ${qid}`)
  }
  return lines.join('\n')
}

export function formatQuestionAnswerForAgent(
  card: Pick<QuestionCardPayload, 'questionId' | 'title' | 'questions'>,
  answers: QuestionAnswerItem[],
): string {
  const byId = new Map(answers.map((a) => [a.questionId, a]))
  const header = card.title?.trim()
    ? `User answered question ${card.questionId} (${card.title.trim()}):`
    : `User answered question ${card.questionId}:`
  const lines: string[] = [header]
  card.questions.forEach((q, idx) => {
    const ans = byId.get(q.id)
    const picks = (ans?.selectedKeys ?? []).map((k) => {
      const opt = q.options?.find((o) => o.key === k)
      return opt?.label ? `${opt.key} (${opt.label})` : k
    })
    const pieces: string[] = []
    if (picks.length) pieces.push(`Selected: ${picks.join(', ')}`)
    if (ans?.text?.trim()) pieces.push(`Note: ${ans.text.trim()}`)
    const answerText = pieces.length ? pieces.join('; ') : '(no answer)'
    const prefix = card.questions.length > 1 ? `${idx + 1}. ` : ''
    lines.push(`${prefix}${q.prompt}\n   Answer: ${answerText}`)
  })
  return lines.join('\n')
}

function rowToQuestionCard(db: Db, row: UserQuestionRecord, now = Date.now()): QuestionCardPayload {
  const planSlug = typeof row.planId === 'number' ? getPlanSlug(db, row.planId) : undefined
  const snoozedUntil =
    row.status === 'pending' ? activeSnoozeUntil(db, now, 'question', row.id) : undefined
  return {
    questionId: row.id,
    callerKind: row.callerKind,
    targetKind: row.targetKind,
    ...(row.role ? { role: row.role } : {}),
    ...(row.ticketId ? { ticketId: row.ticketId } : {}),
    ...(typeof row.planId === 'number' ? { planId: row.planId } : {}),
    ...(planSlug ? { planSlug } : {}),
    ...(row.title ? { title: row.title } : {}),
    ...(row.context ? { context: row.context } : {}),
    ...(row.relatedTicketIds?.length ? { relatedTicketIds: row.relatedTicketIds } : {}),
    questions: row.questions,
    status: row.status,
    ...(row.answers ? { answers: row.answers } : {}),
    ...(row.declineReason ? { declineReason: row.declineReason } : {}),
    ...(row.answeredBy ? { answeredBy: row.answeredBy } : {}),
    ...(typeof row.answeredAt === 'number' ? { answeredAt: row.answeredAt } : {}),
    createdAt: row.createdAt,
    ...(typeof snoozedUntil === 'number' ? { snoozedUntil } : {}),
  }
}

export function readQuestionCard(
  db: Db,
  questionId: string,
  now = Date.now(),
): QuestionCardPayload | undefined {
  const row = getQuestionById(db, questionId)
  return row ? rowToQuestionCard(db, row, now) : undefined
}

export function listQuestions(
  db: Db,
  opts?: {
    status?: QuestionStatus
    ticketId?: string
    planId?: number
    initiator?: string
    limit?: number
    now?: number
  },
): QuestionCardPayload[] {
  const rows = listQuestionRecords(db, opts)
  const now = opts?.now ?? Date.now()
  return rows.map((r) => rowToQuestionCard(db, r, now))
}

export { hasPendingQuestionForTicket, pendingQuestionForTicket }

export function dismissPendingQuestionsForTicket(
  c: Pick<Ctx, 'db' | 'now' | 'log' | 'notifyChange'>,
  ticketId: string,
  reason: string,
): number {
  const rows = listPendingQuestionsForTicket(c.db, ticketId)
  if (!rows.length) return 0
  const now = c.now()
  for (const r of rows) {
    markQuestionDismissed(c.db, { id: r.id, answeredAt: now, requirePending: true })
    clearSnoozeInTx(c, 'question', r.id, { reason: 'question_settled' })
    journal(c, 'question.dismissed', { ticketId }, { questionId: r.id, reason })
    c.notifyChange?.({ kind: 'question', questionId: r.id, ticketId, to: r.channelTo })
  }
  return rows.length
}

export function dismissPendingHumanQuestionsForPlanInTx(
  c: Pick<Ctx, 'db' | 'now' | 'log' | 'notifyChange'>,
  planId: number,
  reason: string,
): number {
  const rows = listPendingHumanQuestionsForPlan(c.db, planId)
  if (!rows.length) return 0
  const now = c.now()
  for (const r of rows) {
    markQuestionDismissed(c.db, { id: r.id, answeredAt: now, requirePending: true })
    clearSnoozeInTx(c, 'question', r.id, { reason: 'question_settled' })
    journal(c, 'question.dismissed', {}, { questionId: r.id, callerKind: 'plan', planId, reason })
    c.notifyChange?.({ kind: 'question', questionId: r.id, planId, to: r.channelTo })
  }
  c.notifyChange?.({ kind: 'plan', planId })
  return rows.length
}

export function createUserQuestionInTx(
  c: Pick<Ctx, 'db' | 'now'> & Partial<Pick<Ctx, 'log' | 'notifyChange'>>,
  args: {
    callerKind: QuestionCallerKind
    role?: string
    ticketId?: string
    planId?: number
    planSlug?: string
    triggerId?: string
    threadId?: string
    channelTo?: string
    initiator: string
    title?: string
    context?: string
    relatedTicketIds?: string[]
    whyBlocked?: string
    questions: QuestionItemPayload[]
    targetKind?: QuestionTargetKind
  },
): QuestionCardPayload {
  const id = `Q-${randomUUID().slice(0, 8)}`
  const createdAt = c.now()
  const title = args.title?.trim() ? args.title.trim().slice(0, 80) : undefined
  const context = normalizeQuestionContext(args.context)
  const relatedTicketIds = normalizeRelatedTicketIds(args.relatedTicketIds, args.ticketId)
  const whyBlocked = args.whyBlocked?.replace(/\s+/g, ' ').trim().slice(0, 240) || undefined
  const channelTo = args.channelTo?.trim() || 'main'
  const targetKind: QuestionTargetKind = args.targetKind === 'router' ? 'router' : 'human'
  insertUserQuestion(c.db, {
    id,
    callerKind: args.callerKind,
    role: args.role,
    ticketId: args.ticketId,
    planId: args.planId,
    triggerId: args.triggerId,
    threadId: args.threadId,
    channelTo,
    initiator: args.initiator,
    title,
    context,
    relatedTicketIds,
    whyBlocked,
    questions: args.questions,
    createdAt,
    targetKind,
  })
  if (args.ticketId) {
    clearSnoozeInTx(c, 'ticket', args.ticketId, { reason: 'new_question' })
  }
  if (typeof args.planId === 'number') {
    clearSnoozeInTx(c, 'plan', String(args.planId), { reason: 'new_question' })
  }
  return {
    questionId: id,
    callerKind: args.callerKind,
    targetKind,
    ...(args.role ? { role: args.role } : {}),
    ...(args.ticketId ? { ticketId: args.ticketId } : {}),
    ...(typeof args.planId === 'number' ? { planId: args.planId } : {}),
    ...(args.planSlug ? { planSlug: args.planSlug } : {}),
    ...(title ? { title } : {}),
    ...(context ? { context } : {}),
    ...(relatedTicketIds ? { relatedTicketIds } : {}),
    questions: args.questions,
    status: 'pending',
    createdAt,
  }
}

export type AnswerQuestionResult =
  | { ok: true; question: QuestionCardPayload; rememberedMemory?: MemoryRecord }
  | { ok: false; status: number; error: string; question?: QuestionCardPayload }

type NormalizedAnswers =
  | { ok: true; answers: QuestionAnswerItem[] }
  | { ok: false; status: number; error: string }

/** Validates raw answers against the card's questions: known ids, known option keys, single-select. */
function normalizeAnswers(
  card: Pick<QuestionCardPayload, 'questions'>,
  raw: QuestionAnswerItem[],
): NormalizedAnswers {
  if (!Array.isArray(raw) || raw.length === 0) {
    return { ok: false, status: 400, error: 'answers must be a non-empty array' }
  }
  const questionsById = new Map(card.questions.map((q) => [q.id, q]))
  const normalizedById = new Map<string, QuestionAnswerItem>()
  for (const rawAns of raw) {
    const qid = typeof rawAns?.questionId === 'string' ? rawAns.questionId.trim() : ''
    const q = questionsById.get(qid)
    if (!q) {
      return { ok: false, status: 400, error: `unknown questionId "${qid}"` }
    }
    const validKeys = new Set((q.options ?? []).map((o) => o.key))
    const selectedKeys: string[] = []
    const seen = new Set<string>()
    for (const rawKey of rawAns.selectedKeys ?? []) {
      const key = typeof rawKey === 'string' ? rawKey.trim() : ''
      if (!key || seen.has(key)) continue
      if (!validKeys.has(key)) {
        return {
          ok: false,
          status: 400,
          error: `unknown option key "${key}" for question "${qid}"`,
        }
      }
      seen.add(key)
      selectedKeys.push(key)
    }
    if (!q.multiSelect && selectedKeys.length > 1) {
      return { ok: false, status: 400, error: `question "${qid}" only allows a single selection` }
    }
    const text = typeof rawAns.text === 'string' ? rawAns.text.trim() : ''
    if (selectedKeys.length === 0 && !text) continue
    normalizedById.set(qid, {
      questionId: qid,
      ...(selectedKeys.length ? { selectedKeys } : {}),
      ...(text ? { text } : {}),
    })
  }
  const answers: QuestionAnswerItem[] = []
  for (const q of card.questions) {
    const a = normalizedById.get(q.id)
    if (a) answers.push(a)
  }
  if (answers.length === 0) {
    return {
      ok: false,
      status: 400,
      error: 'at least one question must have a selected option or text answer',
    }
  }
  return { ok: true, answers }
}

/** A question a PlanSession addressed to the Router, while it is still open. */
export function pendingRouterQuestion(db: Db, questionId: string): QuestionCardPayload | undefined {
  const row = getPendingRouterQuestionById(db, questionId)
  return row ? rowToQuestionCard(db, row) : undefined
}

function questionFingerprint(items: QuestionItemPayload[]): string {
  return items
    .map(
      (q) =>
        `${q.prompt.replace(/\s+/g, ' ').trim().toLowerCase()}#${(q.options ?? []).map((o) => o.key).join(',')}`,
    )
    .join('\n')
}

/** True when the Router already declined this same question for this Plan: asking again would loop. */
export function hasDeclinedAgentQuestion(
  db: Db,
  planId: number,
  items: QuestionItemPayload[],
): boolean {
  const rows = listDeclinedRouterQuestionsForPlan(db, planId)
  const wanted = questionFingerprint(items)
  return rows.some((qItems) => questionFingerprint(qItems) === wanted)
}

/**
 * Settles a Router-addressed question once (answered or declined): journals it, wakes the
 * asking PlanSession with a `question_answered` card, and records the decision in the Plan
 * document. Runs inside the caller's transaction.
 */
function settleAgentQuestionInTx(
  c: Ctx,
  row: UserQuestionRecord,
  card: QuestionCardPayload,
  settled: {
    status: 'answered' | 'declined'
    answers?: QuestionAnswerItem[]
    reason?: string
    by: string
    now: number
  },
): QuestionCardPayload {
  const updated: QuestionCardPayload = {
    ...card,
    status: settled.status,
    ...(settled.answers ? { answers: settled.answers } : {}),
    ...(settled.reason ? { declineReason: settled.reason } : {}),
    answeredBy: settled.by,
    answeredAt: settled.now,
  }
  clearSnoozeInTx(c, 'question', row.id, { by: settled.by, reason: 'question_settled' })
  journal(
    c,
    settled.status === 'answered' ? 'question.answered' : 'question.declined',
    {
      ...(row.ticketId ? { ticketId: row.ticketId } : {}),
      ...(row.triggerId ? { triggerId: row.triggerId } : {}),
    },
    {
      questionId: row.id,
      callerKind: row.callerKind,
      by: settled.by,
      ...(typeof row.planId === 'number' ? { planId: row.planId } : {}),
      ...(settled.answers ? { answeredCount: settled.answers.length } : {}),
    },
  )
  if (row.callerKind === 'plan' && typeof row.planId === 'number') {
    enqueuePlanCard(c, {
      kind: 'question_answered',
      planId: row.planId,
      questionId: row.id,
      actor: settled.by,
      at: settled.now,
    })
    appendPlanDecisionInTx(c, row.planId, {
      question: card.title || card.questions[0]?.prompt || row.id,
      answer: settled.answers
        ? formatQuestionAnswersText(card, settled.answers)
        : `拒答：${settled.reason}`,
      source: 'Router',
    })
    c.notifyChange?.({
      kind: 'question',
      questionId: row.id,
      planId: row.planId,
      to: row.channelTo,
    })
    c.notifyChange?.({ kind: 'plan', planId: row.planId })
  }
  return updated
}

function openRouterQuestion(
  c: Ctx,
  questionId: string,
): { row: UserQuestionRecord; card: QuestionCardPayload } | { error: AnswerQuestionResult } {
  const row = getQuestionById(c.db, questionId)
  if (!row) return { error: { ok: false, status: 404, error: `no such question ${questionId}` } }
  if (row.targetKind !== 'router') {
    return {
      error: {
        ok: false,
        status: 403,
        error: `question ${questionId} is not addressed to the Router`,
      },
    }
  }
  if (row.status !== 'pending') {
    return {
      error: { ok: false, status: 409, error: `question ${questionId} is already ${row.status}` },
    }
  }
  return { row, card: rowToQuestionCard(c.db, row) }
}

/** The Router answers a PlanSession's question. Runs inside the caller's transaction. */
export function answerAgentQuestionInTx(
  c: Ctx,
  args: { questionId: string; answers: QuestionAnswerItem[]; by: string },
): AnswerQuestionResult {
  const open = openRouterQuestion(c, args.questionId)
  if ('error' in open) return open.error
  const normalized = normalizeAnswers(open.card, args.answers)
  if (!normalized.ok) return normalized
  const now = c.now()
  markQuestionAnswered(c.db, {
    id: open.row.id,
    answers: normalized.answers,
    answeredBy: args.by,
    answeredAt: now,
    requirePending: true,
  })
  return {
    ok: true,
    question: settleAgentQuestionInTx(c, open.row, open.card, {
      status: 'answered',
      answers: normalized.answers,
      by: args.by,
      now,
    }),
  }
}

/** The Router declines a PlanSession's question with a reason the PlanSession can act on. */
export function declineAgentQuestionInTx(
  c: Ctx,
  args: { questionId: string; reason: string; by: string },
): AnswerQuestionResult {
  const open = openRouterQuestion(c, args.questionId)
  if ('error' in open) return open.error
  const reason = args.reason.replace(/\s+/g, ' ').trim().slice(0, 500)
  if (!reason) return { ok: false, status: 400, error: 'reason is required' }
  const now = c.now()
  markQuestionDeclined(c.db, {
    id: open.row.id,
    reason,
    answeredBy: args.by,
    answeredAt: now,
  })
  return {
    ok: true,
    question: settleAgentQuestionInTx(c, open.row, open.card, {
      status: 'declined',
      reason,
      by: args.by,
      now,
    }),
  }
}

/** Closes a Plan's open Router questions when the Plan no longer needs an answer. */
export function dismissPendingAgentQuestionsForPlanInTx(
  c: Ctx,
  planId: number,
  reason: string,
): number {
  const rows = listPendingRouterQuestionsForPlan(c.db, planId)
  if (!rows.length) return 0
  const now = c.now()
  for (const r of rows) {
    markQuestionDismissed(c.db, { id: r.id, answeredAt: now, requirePending: true })
    clearSnoozeInTx(c, 'question', r.id, { reason: 'question_settled' })
    journal(c, 'question.dismissed', {}, { questionId: r.id, callerKind: 'plan', planId, reason })
    c.notifyChange?.({ kind: 'question', questionId: r.id, planId, to: r.channelTo })
  }
  c.notifyChange?.({ kind: 'plan', planId })
  return rows.length
}

function clipSingleLine(raw: string, max: number): string {
  const clean = raw.replace(/\s+/g, ' ').trim()
  return clean.length > max ? `${clean.slice(0, Math.max(1, max - 1))}…` : clean
}

function formatSingleQuestionAnswerReadable(
  q: QuestionItemPayload | undefined,
  ans: QuestionAnswerItem,
): string {
  const picks = (ans.selectedKeys ?? []).map((k) => {
    const opt = q?.options?.find((o) => o.key === k)
    return opt?.label ? opt.label : k
  })
  const chunks = [...picks, ...(ans.text?.trim() ? [ans.text.trim()] : [])]
  return chunks.join('；') || '(answered)'
}

function formatSingleQuestionDetail(
  q: QuestionItemPayload | undefined,
  ans: QuestionAnswerItem,
): string {
  const prompt = q?.prompt?.trim() ?? ans.questionId
  const answer = formatSingleQuestionAnswerReadable(q, ans)
  const raw = `Q: ${prompt}\nA: ${answer}`
  return raw.length > MEMORY_CONTENT_MAX ? `${raw.slice(0, MEMORY_CONTENT_MAX - 1)}…` : raw
}

export function answerUserQuestion(
  c: Ctx,
  args: {
    questionId: string
    answers: QuestionAnswerItem[]
    by: { login: string; admin: boolean }
    remember?: QuestionRememberInput
  },
): AnswerQuestionResult {
  let exportPlanId: number | undefined
  const out = tx(c.db, (): AnswerQuestionResult => {
    const row = getQuestionById(c.db, args.questionId)
    if (!row) return { ok: false, status: 404, error: `no such question ${args.questionId}` }
    if (!args.by.admin && row.initiator !== args.by.login) {
      return { ok: false, status: 403, error: 'forbidden' }
    }
    const card = rowToQuestionCard(c.db, row)
    if (row.targetKind === 'router') {
      return {
        ok: false,
        status: 403,
        error: `question ${args.questionId} is addressed to the Router, not the person`,
      }
    }
    if (row.status !== 'pending') {
      return {
        ok: false,
        status: 409,
        error: `question ${args.questionId} is already ${row.status}`,
        question: card,
      }
    }
    const normalized = normalizeAnswers(card, args.answers)
    if (!normalized.ok) return normalized
    const normalizedAnswers = normalized.answers

    // Validate optional `remember` target BEFORE mutating question state so errors are atomic.
    let rememberSpec:
      | {
          scopeKind: 'global' | 'project' | 'role' | 'plan'
          scopeId: string
          key: string
          abstract: string
          content: string
        }
      | undefined
    if (args.remember) {
      const scopeKind = String(args.remember.scopeKind ?? '').trim() as
        | 'global'
        | 'project'
        | 'role'
        | 'plan'
      if (!['global', 'project', 'role', 'plan'].includes(scopeKind)) {
        return {
          ok: false,
          status: 400,
          error: 'remember.scopeKind must be one of: global, project, role, plan',
        }
      }
      if (!args.by.admin && scopeKind !== 'plan') {
        return {
          ok: false,
          status: 403,
          error: 'only an admin can remember to global, project, or role scope',
        }
      }
      let scopeId = ''
      if (scopeKind === 'global') {
        scopeId = ''
      } else if (scopeKind === 'plan') {
        scopeId =
          args.remember.scopeId?.trim() ||
          (typeof row.planId === 'number' ? String(row.planId) : '')
      } else if (scopeKind === 'role') {
        scopeId = args.remember.scopeId?.trim() || row.role || ''
      } else if (scopeKind === 'project') {
        scopeId =
          args.remember.scopeId?.trim() ||
          (typeof row.planId === 'number'
            ? (getPlanById(c.db, row.planId)?.projectName ?? '')
            : '') ||
          (row.ticketId ? (ticketPlacement(c, row.ticketId)?.project ?? '') : '')
      }
      if (scopeKind !== 'global' && !scopeId) {
        return {
          ok: false,
          status: 400,
          error: `cannot remember to "${scopeKind}" scope: target scopeId could not be resolved`,
        }
      }
      if (scopeKind === 'plan') {
        const planMatch = /^(?:plan:)?([1-9]\d*)$/.exec(scopeId)
        const targetPlanId = planMatch ? Number(planMatch[1]) : Number.NaN
        if (!planMatch || !Number.isSafeInteger(targetPlanId) || targetPlanId <= 0) {
          return {
            ok: false,
            status: 400,
            error: `plan scopeId must be a positive integer planId (got "${scopeId}")`,
          }
        }
        scopeId = String(targetPlanId)
        if (!args.by.admin) {
          const owner = getPlanOwner(c.db, targetPlanId)
          if (!owner || owner.initiator !== args.by.login) {
            return { ok: false, status: 403, error: 'forbidden' }
          }
        }
      }
      const readableSummary = normalizedAnswers
        .map((a) =>
          formatSingleQuestionAnswerReadable(
            card.questions.find((q) => q.id === a.questionId),
            a,
          ),
        )
        .join(' | ')
      let resolvedKey = ''
      if (args.remember.key !== undefined && args.remember.key.trim()) {
        const keyCheck = normalizeMemoryKey(args.remember.key)
        if (!keyCheck.ok) return { ok: false, status: 400, error: keyCheck.error }
        resolvedKey = keyCheck.key
      } else {
        resolvedKey = inferQuestionMemoryKey({
          questionId: row.id,
          title: card.title,
          prompts: card.questions.map((q) => q.prompt),
          firstQuestionId: normalizedAnswers[0]?.questionId,
          answerText: readableSummary,
        })
      }
      const rawAbstract = args.remember.abstract?.trim() || readableSummary
      const abstract = clipSingleLine(rawAbstract, MEMORY_ABSTRACT_MAX)
      const detail = formatQuestionAnswerForAgent(card, normalizedAnswers)
      const content =
        detail.length > MEMORY_CONTENT_MAX ? `${detail.slice(0, MEMORY_CONTENT_MAX - 1)}…` : detail
      rememberSpec = { scopeKind, scopeId, key: resolvedKey, abstract, content }
    }

    let rememberedMemory: MemoryRecord | undefined
    if (rememberSpec) {
      const saved = saveMemoryInTx(c, {
        horizon: rememberSpec.scopeKind === 'plan' ? 'short' : 'long',
        scopeKind: rememberSpec.scopeKind,
        scopeId: rememberSpec.scopeId,
        trust: 'confirmed',
        key: rememberSpec.key,
        abstract: rememberSpec.abstract,
        content: rememberSpec.content,
        sourceKind: 'question',
        sourceRef: row.id,
        createdBy: args.by.login,
      })
      if (!saved.ok) return saved
      rememberedMemory = saved.memory
    }

    const now = c.now()
    markQuestionAnswered(c.db, {
      id: row.id,
      answers: normalizedAnswers,
      answeredBy: args.by.login,
      answeredAt: now,
    })
    clearSnoozeInTx(c, 'question', row.id, { by: args.by.login, reason: 'question_settled' })

    const updatedCard: QuestionCardPayload = {
      ...card,
      status: 'answered',
      answers: normalizedAnswers,
      answeredBy: args.by.login,
      answeredAt: now,
    }

    journal(
      c,
      'question.answered',
      {
        ...(row.ticketId ? { ticketId: row.ticketId } : {}),
        ...(row.triggerId ? { triggerId: row.triggerId } : {}),
      },
      {
        questionId: row.id,
        callerKind: row.callerKind,
        by: args.by.login,
        answeredCount: normalizedAnswers.length,
        ...(typeof row.planId === 'number' ? { planId: row.planId } : {}),
      },
    )

    if (row.callerKind === 'role' && row.ticketId) {
      const ticketId = row.ticketId
      const formatted = formatQuestionAnswerForAgent(card, normalizedAnswers)
      insertTicketInput(c.db, ticketId, null, {
        source: 'superagent-question',
        author: args.by.login,
        url: `superagent://question/${row.id}`,
        title: card.title || 'User answer',
        text: formatted,
      })
      deleteStates(c.db, [`ticket_stopped:${ticketId}`, `role_session_failed:${ticketId}`])
      if (liveTicket(c, ticketId) && !activeAssignment(c, ticketId)) {
        deliverFollowUp(c, ticketId)
      }
      notePhase(c, ticketId)
      c.notifyChange?.({ kind: 'question', questionId: row.id, ticketId, to: row.channelTo })
      c.notifyChange?.({ kind: 'ticket', ticketId })
    } else if (row.callerKind === 'plan' && typeof row.planId === 'number') {
      exportPlanId = row.planId
      appendPlanDecisionInTx(c, row.planId, {
        question: card.title || card.questions[0]?.prompt || row.id,
        answer: formatQuestionAnswersText(card, normalizedAnswers),
        source: '人工',
      })
      // Automatically persist Plan Q&A rulings into `plan:<id>` short-term confirmed memory
      // using language-agnostic `plan.q_*` keys so one-off answers never hijack global standard keys
      // (unless already written to the exact same plan scope+key by `remember`).
      const usedKeys = new Set<string>()
      for (let i = 0; i < normalizedAnswers.length; i++) {
        if (rememberSpec?.scopeKind === 'plan' && normalizedAnswers.length === 1) {
          continue
        }
        const ans = normalizedAnswers[i]!
        const q = card.questions.find((item) => item.id === ans.questionId)
        const ansReadable = formatSingleQuestionAnswerReadable(q, ans)
        let key = buildPlanQuestionMemoryKey({
          questionId: row.id,
          answerQuestionId: ans.questionId,
          index: i,
        })
        if (usedKeys.has(key)) {
          key = buildPlanQuestionMemoryKey({
            questionId: row.id,
            answerQuestionId: `${ans.questionId}_${i + 1}`,
            index: i,
          })
        }
        usedKeys.add(key)
        if (
          rememberSpec?.scopeKind === 'plan' &&
          rememberSpec.scopeId === String(row.planId) &&
          rememberSpec.key === key
        ) {
          continue
        }
        saveMemoryInTx(c, {
          horizon: 'short',
          scopeKind: 'plan',
          scopeId: String(row.planId),
          trust: 'confirmed',
          key,
          abstract: clipSingleLine(ansReadable, MEMORY_ABSTRACT_MAX),
          content: formatSingleQuestionDetail(q, ans),
          sourceKind: 'question',
          sourceRef: row.id,
          createdBy: args.by.login,
        })
      }
      enqueuePlanCard(c, {
        kind: 'question_answered',
        planId: row.planId,
        questionId: row.id,
        actor: args.by.login,
        at: now,
      })
      c.notifyChange?.({
        kind: 'question',
        questionId: row.id,
        planId: row.planId,
        to: row.channelTo,
      })
      c.notifyChange?.({ kind: 'plan', planId: row.planId })
    } else if (row.callerKind === 'router') {
      let orig: Trigger | undefined
      if (row.triggerId) {
        try {
          orig = loadTrigger(c, row.triggerId)
        } catch {
          orig = undefined
        }
      }
      const triggerId = `question_answer:${row.id}`
      const trigger: Trigger = {
        id: triggerId,
        source: orig?.source ?? 'gui',
        kind: 'message',
        threadId: orig?.threadId ?? row.threadId ?? 'gui:main',
        threadUrl: orig?.threadUrl ?? `superagent://question/${row.id}`,
        guidance: orig?.guidance ?? '',
        ...(orig?.inPlace ? { inPlace: true } : {}),
        ...(orig?.scope ? { scope: orig.scope } : {}),
        actor: { login: args.by.login, human: true },
        addressed: 'direct',
        text: formatQuestionAnswerForAgent(card, normalizedAnswers),
        channel: orig?.channel ?? { source: 'gui', thread: 'gui:main' },
        meta: {
          ...(orig?.meta ?? {}),
          answeredQuestionId: row.id,
          ...(row.triggerId ? { answeredFromTriggerId: row.triggerId } : {}),
        },
      }
      insertTriggerRow(c.db, {
        id: trigger.id,
        threadId: trigger.threadId,
        trigger,
        disposition: 'queued',
        reason: null,
        receivedAt: now,
      })
      enqueueEffect(c, 'eval', { triggerId: trigger.id })
      c.notifyChange?.({ kind: 'question', questionId: row.id, to: row.channelTo })
    }

    return { ok: true, question: updatedCard, ...(rememberedMemory ? { rememberedMemory } : {}) }
  })
  if (out.ok && exportPlanId !== undefined) {
    c.hooks?.exportSyncedPlanDoc?.(c, exportPlanId)
  }
  return out
}

export function dismissUserQuestion(
  c: Ctx,
  args: { questionId: string; by: { login: string; admin: boolean } },
): AnswerQuestionResult {
  return tx(c.db, () => {
    const row = getQuestionById(c.db, args.questionId)
    if (!row) return { ok: false, status: 404, error: `no such question ${args.questionId}` }
    if (!args.by.admin && row.initiator !== args.by.login) {
      return { ok: false, status: 403, error: 'forbidden' }
    }
    if (row.targetKind === 'router') {
      return {
        ok: false,
        status: 403,
        error: `question ${args.questionId} is addressed to the Router, not the person`,
      }
    }
    const card = rowToQuestionCard(c.db, row)
    if (row.status !== 'pending') {
      return {
        ok: false,
        status: 409,
        error: `question ${args.questionId} is already ${row.status}`,
        question: card,
      }
    }
    const now = c.now()
    markQuestionDismissed(c.db, { id: row.id, answeredAt: now, answeredBy: args.by.login })
    clearSnoozeInTx(c, 'question', row.id, { by: args.by.login, reason: 'question_settled' })
    journal(
      c,
      'question.dismissed',
      { ...(row.ticketId ? { ticketId: row.ticketId } : {}) },
      { questionId: row.id, callerKind: row.callerKind, by: args.by.login },
    )
    if (row.ticketId) {
      notePhase(c, row.ticketId)
      c.notifyChange?.({ kind: 'ticket', ticketId: row.ticketId })
    }
    c.notifyChange?.({
      kind: 'question',
      questionId: row.id,
      ...(row.ticketId ? { ticketId: row.ticketId } : {}),
      ...(typeof row.planId === 'number' ? { planId: row.planId } : {}),
      to: row.channelTo,
    })
    return {
      ok: true,
      question: {
        ...card,
        status: 'dismissed',
        answeredBy: args.by.login,
        answeredAt: now,
      },
    }
  })
}
