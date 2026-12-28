// Read-only full-text recall over `conversation_fts` (`conversation_search`) and windowed
// neighbor + chunked reader (`conversation_read`), preserving strict actor & scope isolation
// and keeping untrusted text strictly inside controlled tool return values.
import { buildFtsMatchQuery, sliceSafeUtf16, truncateHeadTail } from '../../protocol/text.ts'
import type { Db } from '../store/db.ts'
import type { Ctx } from '../engine/context.ts'
import type { ConversationEntry } from '../store/conversation.ts'
import {
  conversationRowInScope,
  listConversationWindowAroundId,
  searchConversationFts,
  type ConversationWindowRow,
} from '../repos/conversations.ts'
import { getPlanById, getPlanOwner, listPlanInitiatorsByIds } from '../repos/plans.ts'
import { getQuestionInitiator, listQuestionInitiatorsByIds } from '../repos/questions.ts'
import { getTicketInitiator, listTicketInitiatorsByIds } from '../repos/tickets.ts'
import {
  getTriggerActorLogin,
  getTriggerRecord,
  listTriggerActorLoginsByIds,
} from '../repos/triggers.ts'

export interface ConversationSearchHit {
  id: number
  at: number
  speaker: 'person' | 'role' | 'router'
  author: string
  role?: string
  ticketId?: string
  planId?: number
  to?: string
  snippet: string
  chars: number
  truncated: boolean
  imageCount?: number
}

export type ConversationSearchResult =
  | {
      ok: true
      query: string
      scope: string
      relaxed: boolean
      totalReturned: number
      offset: number
      hasMore: boolean
      items: ConversationSearchHit[]
      hint?: string
    }
  | { ok: false; error: string }

export interface ConversationReadNeighbor {
  id: number
  at: number
  speaker: 'person' | 'role' | 'router'
  author: string
  role?: string
  ticketId?: string
  snippet: string
  chars: number
  truncated: boolean
}

export type ConversationReadResult =
  | {
      ok: true
      scope: string
      target: {
        id: number
        at: number
        speaker: 'person' | 'role' | 'router'
        author: string
        role?: string
        ticketId?: string
        planId?: number
        to?: string
        text: string
        offset: number
        chars: number
        hasMore: boolean
        nextOffset?: number
        imageCount?: number
      }
      before?: ConversationReadNeighbor[]
      after?: ConversationReadNeighbor[]
    }
  | { ok: false; error: string }

export interface ConversationSearchArgs {
  query: string
  scope?: string
  since?: string | number
  until?: string | number
  speaker?: 'person' | 'role' | 'router'
  limit?: number
  offset?: number
  relaxed?: boolean
}

export interface ConversationReadArgs {
  id: number
  around?: number
  offset?: number
  maxChars?: number
}

const DEFAULT_SEARCH_LIMIT = 10
const MAX_SEARCH_LIMIT = 30
const DEFAULT_READ_CHARS = 4_000
const MIN_READ_CHARS = 200
const MAX_READ_CHARS = 8_000
const MAX_AROUND = 5
const SNIPPET_MAX_CHARS = 240

const PLAN_SCOPE_RE = /^plan:(\d+)$/

function conversationSearchTextOf(entry: ConversationEntry): string {
  const taskCardsSummary =
    Array.isArray(entry.taskCards) && entry.taskCards.length
      ? entry.taskCards.map((tc) => `${tc.title}: ${tc.summary}`).join('; ')
      : ''
  if (entry.questionCard) {
    const parts: string[] = []
    if (entry.questionCard.title?.trim()) parts.push(entry.questionCard.title.trim())
    if (entry.questionCard.context?.trim()) parts.push(entry.questionCard.context.trim())
    for (const q of entry.questionCard.questions ?? []) {
      if (q.prompt?.trim()) parts.push(q.prompt.trim())
    }
    return parts.join('\n')
  }
  return entry.taskCard?.summary || entry.planNotice?.summary || entry.text || taskCardsSummary
}

interface ConversationOwnerLookup {
  ticketInitiator(ticketId: string): string | undefined
  triggerActor(triggerId: string): string | undefined
  planInitiator(planId: number): string | undefined
  questionInitiator(questionId: string): string | undefined
}

function isConversationEntryVisible(
  entry: ConversationEntry,
  actorLogin: string,
  scope: string,
  owners: ConversationOwnerLookup,
): boolean {
  return (
    (scope.startsWith('plan:') && entry.to === scope) ||
    (entry.speaker === 'person' && entry.author === actorLogin) ||
    (!!entry.ticketId && owners.ticketInitiator(entry.ticketId) === actorLogin) ||
    (Array.isArray(entry.taskCards) &&
      entry.taskCards.some((tc) => owners.ticketInitiator(tc.ticketId) === actorLogin)) ||
    (entry.speaker === 'router' &&
      !!entry.triggerId &&
      owners.triggerActor(entry.triggerId) === actorLogin) ||
    (!!entry.planNotice?.planId && owners.planInitiator(entry.planNotice.planId) === actorLogin) ||
    (!!entry.questionCard?.questionId &&
      owners.questionInitiator(entry.questionCard.questionId) === actorLogin)
  )
}

export function conversationVisibleToActor(
  db: Db,
  entry: ConversationEntry,
  actorLogin: string,
  scope: string,
): boolean {
  return isConversationEntryVisible(entry, actorLogin, scope, {
    ticketInitiator: (ticketId) => getTicketInitiator(db, ticketId),
    triggerActor: (triggerId) => getTriggerActorLogin(db, triggerId),
    planInitiator: (planId) => getPlanOwner(db, planId)?.initiator,
    questionInitiator: (questionId) => getQuestionInitiator(db, questionId),
  })
}

function createBatchConversationVisibilityFilter(
  db: Db,
  entries: readonly ConversationEntry[],
  actorLogin: string,
  scope: string,
): (entry: ConversationEntry) => boolean {
  const ticketIds: string[] = []
  const triggerIds: string[] = []
  const planIds: number[] = []
  const questionIds: string[] = []

  for (const entry of entries) {
    if (
      (scope.startsWith('plan:') && entry.to === scope) ||
      (entry.speaker === 'person' && entry.author === actorLogin)
    ) {
      continue
    }
    if (entry.ticketId) ticketIds.push(entry.ticketId)
    if (Array.isArray(entry.taskCards)) {
      for (const tc of entry.taskCards) {
        if (tc.ticketId) ticketIds.push(tc.ticketId)
      }
    }
    if (entry.speaker === 'router' && entry.triggerId) {
      triggerIds.push(entry.triggerId)
    }
    if (entry.planNotice?.planId) {
      planIds.push(entry.planNotice.planId)
    }
    if (entry.questionCard?.questionId) {
      questionIds.push(entry.questionCard.questionId)
    }
  }

  const ticketInitiators = listTicketInitiatorsByIds(db, ticketIds)
  const triggerActors = listTriggerActorLoginsByIds(db, triggerIds)
  const planInitiators = listPlanInitiatorsByIds(db, planIds)
  const questionInitiators = listQuestionInitiatorsByIds(db, questionIds)

  const owners: ConversationOwnerLookup = {
    ticketInitiator: (ticketId) => ticketInitiators.get(ticketId),
    triggerActor: (triggerId) => triggerActors.get(triggerId),
    planInitiator: (planId) => planInitiators.get(planId),
    questionInitiator: (questionId) => questionInitiators.get(questionId),
  }

  return (entry) => isConversationEntryVisible(entry, actorLogin, scope, owners)
}

function parseTimeFilter(val: string | number | undefined): number | undefined | { error: string } {
  if (val === undefined || val === null || val === '') return undefined
  if (typeof val === 'number') {
    return Number.isFinite(val) ? val : { error: `invalid timestamp: ${String(val)}` }
  }
  const trimmed = val.trim()
  if (!trimmed) return undefined
  const asNum = Number(trimmed)
  if (Number.isFinite(asNum) && /^\d+$/.test(trimmed)) return asNum
  const parsed = Date.parse(trimmed)
  if (!Number.isFinite(parsed)) return { error: `invalid date/time filter: ${trimmed}` }
  return parsed
}

function extractQueryTermsForSnippet(rawQuery: string): string[] {
  const terms: string[] = []
  for (const m of rawQuery.matchAll(/"([^"]+)"|(\S+)/g)) {
    const raw = (m[1] ?? m[2] ?? '').trim()
    if (!raw || raw === '|' || raw === 'OR') continue
    terms.push(raw.toLowerCase())
  }
  return terms
}

function buildMatchSnippet(
  full: string,
  rawQuery: string,
  maxChars = SNIPPET_MAX_CHARS,
): { text: string; truncated: boolean } {
  const clean = full.replace(/\s+/g, ' ').trim()
  if (!clean) return { text: '', truncated: false }
  if (clean.length <= maxChars) return { text: clean, truncated: false }
  const lower = clean.toLowerCase()
  const terms = extractQueryTermsForSnippet(rawQuery)
  let firstIdx = -1
  for (const term of terms) {
    const idx = lower.indexOf(term)
    if (idx >= 0 && (firstIdx < 0 || idx < firstIdx)) firstIdx = idx
  }
  if (firstIdx >= 0) {
    const half = Math.floor(maxChars / 2)
    let start = Math.max(0, firstIdx - half)
    const maxStart = Math.max(0, clean.length - maxChars)
    if (start > maxStart) start = maxStart
    const sliced = sliceSafeUtf16(clean, start, Math.max(1, maxChars - (start > 0 ? 2 : 0) - 2))
    const prefix = sliced.start > 0 ? '… ' : ''
    const suffix = sliced.hasMore ? ' …' : ''
    return { text: `${prefix}${sliced.text}${suffix}`, truncated: true }
  }
  const ht = truncateHeadTail(clean, { maxChars, headRatio: 0.6, singleLine: true })
  return { text: ht.text, truncated: ht.truncated }
}

function parseEntrySafe(rawBody: string): ConversationEntry | null {
  try {
    return JSON.parse(rawBody) as ConversationEntry
  } catch {
    return null
  }
}

function toNeighbor(
  row: ConversationWindowRow,
  entry: ConversationEntry,
): ConversationReadNeighbor {
  const full = conversationSearchTextOf(entry)
  const clean = full.replace(/\s+/g, ' ').trim()
  const ht = truncateHeadTail(clean, {
    maxChars: SNIPPET_MAX_CHARS,
    headRatio: 0.6,
    singleLine: true,
  })
  return {
    id: row.id,
    at: row.at,
    speaker: entry.speaker,
    author: entry.author,
    ...(entry.role ? { role: entry.role } : {}),
    ...(entry.ticketId ? { ticketId: entry.ticketId } : {}),
    snippet: ht.text,
    chars: full.length,
    truncated: ht.truncated,
  }
}

function executeScopedSearch(
  db: Db,
  opts: {
    query: string
    scope: string
    since?: string | number
    until?: string | number
    speaker?: 'person' | 'role' | 'router'
    limit?: number
    offset?: number
    relaxed?: boolean
    createFilterVisible?: (
      entries: readonly ConversationEntry[],
    ) => (entry: ConversationEntry) => boolean
  },
): ConversationSearchResult {
  const rawQuery = String(opts.query ?? '').trim()
  if (!rawQuery) return { ok: false, error: 'query is required' }
  const relaxed = Boolean(opts.relaxed)
  const match = buildFtsMatchQuery(rawQuery, { relaxed })
  if (!match) return { ok: false, error: 'query contains no searchable terms' }

  const fromParsed = parseTimeFilter(opts.since)
  if (typeof fromParsed === 'object') return { ok: false, error: fromParsed.error }
  const toParsed = parseTimeFilter(opts.until)
  if (typeof toParsed === 'object') return { ok: false, error: toParsed.error }

  const limit =
    typeof opts.limit === 'number' && Number.isFinite(opts.limit)
      ? Math.max(1, Math.min(MAX_SEARCH_LIMIT, Math.floor(opts.limit)))
      : DEFAULT_SEARCH_LIMIT
  const offset =
    typeof opts.offset === 'number' && Number.isFinite(opts.offset)
      ? Math.max(0, Math.floor(opts.offset))
      : 0

  const fetchLimit = opts.createFilterVisible
    ? Math.min(200, (offset + limit + 1) * 4 + 20)
    : limit + 1
  const rawRows = searchConversationFts(db, {
    match,
    scope: opts.scope,
    fromAt: fromParsed,
    toAt: toParsed,
    speaker: opts.speaker,
    limit: fetchLimit,
    offset: opts.createFilterVisible ? 0 : offset,
  })

  const parsedRows: { row: (typeof rawRows)[number]; entry: ConversationEntry }[] = []
  for (const row of rawRows) {
    const entry = parseEntrySafe(row.body)
    if (entry) parsedRows.push({ row, entry })
  }
  const filterVisible = opts.createFilterVisible
    ? opts.createFilterVisible(parsedRows.map((p) => p.entry))
    : undefined

  const visibleHits: ConversationSearchHit[] = []
  for (const { row, entry } of parsedRows) {
    if (filterVisible && !filterVisible(entry)) continue
    const full = conversationSearchTextOf(entry)
    const snippet = buildMatchSnippet(full, rawQuery, SNIPPET_MAX_CHARS)
    visibleHits.push({
      id: row.id,
      at: row.at,
      speaker: entry.speaker,
      author: entry.author,
      ...(entry.role ? { role: entry.role } : {}),
      ...(entry.ticketId ? { ticketId: entry.ticketId } : {}),
      ...(entry.planId !== undefined ? { planId: entry.planId } : {}),
      ...(entry.to ? { to: entry.to } : {}),
      snippet: snippet.text || (row.imageCount ? `[${row.imageCount} image(s)]` : ''),
      chars: full.length,
      truncated: snippet.truncated,
      ...(row.imageCount ? { imageCount: row.imageCount } : {}),
    })
  }

  const sliced = opts.createFilterVisible
    ? visibleHits.slice(offset, offset + limit)
    : visibleHits.slice(0, limit)
  const hasMore = opts.createFilterVisible
    ? visibleHits.length > offset + limit
    : rawRows.length > limit
  const termCount = extractQueryTermsForSnippet(rawQuery).length
  const hint =
    sliced.length === 0 && !relaxed && termCount >= 2
      ? 'No exact AND matches; retry with relaxed: true for OR matching.'
      : undefined

  return {
    ok: true,
    query: rawQuery,
    scope: opts.scope,
    relaxed,
    totalReturned: sliced.length,
    offset,
    hasMore,
    items: sliced,
    ...(hint ? { hint } : {}),
  }
}

export function searchMainConversation(
  c: Pick<Ctx, 'db'>,
  args: { triggerId: string } & ConversationSearchArgs,
): ConversationSearchResult {
  const trig = getTriggerRecord(c.db, args.triggerId)?.trigger
  if (!trig) return { ok: false, error: `unknown trigger ${args.triggerId}` }
  const defaultScope =
    typeof trig.meta?.to === 'string' && trig.meta.to.trim() ? trig.meta.to.trim() : 'main'
  const requestedScope = args.scope?.trim() || defaultScope

  const planMatch = PLAN_SCOPE_RE.exec(requestedScope)
  if (planMatch) {
    const planId = Number(planMatch[1])
    const owner = getPlanOwner(c.db, planId)
    if (!owner || owner.initiator !== trig.actor.login) {
      return {
        ok: false,
        error: `plan scope ${requestedScope} is not visible to ${trig.actor.login}`,
      }
    }
  }

  return executeScopedSearch(c.db, {
    query: args.query,
    scope: requestedScope,
    since: args.since,
    until: args.until,
    speaker: args.speaker,
    limit: args.limit,
    offset: args.offset,
    relaxed: args.relaxed,
    createFilterVisible: (entries) =>
      createBatchConversationVisibilityFilter(c.db, entries, trig.actor.login, requestedScope),
  })
}

export function readMainConversation(
  c: Pick<Ctx, 'db'>,
  args: { triggerId: string } & ConversationReadArgs,
): ConversationReadResult {
  const trig = getTriggerRecord(c.db, args.triggerId)?.trigger
  if (!trig) return { ok: false, error: `unknown trigger ${args.triggerId}` }
  const scope =
    typeof trig.meta?.to === 'string' && trig.meta.to.trim() ? trig.meta.to.trim() : 'main'
  const around =
    typeof args.around === 'number' && Number.isFinite(args.around)
      ? Math.max(0, Math.min(MAX_AROUND, Math.floor(args.around)))
      : 0
  const maxChars =
    typeof args.maxChars === 'number' && Number.isFinite(args.maxChars)
      ? Math.max(MIN_READ_CHARS, Math.min(MAX_READ_CHARS, Math.floor(args.maxChars)))
      : DEFAULT_READ_CHARS
  const offset =
    typeof args.offset === 'number' && Number.isFinite(args.offset)
      ? Math.max(0, Math.floor(args.offset))
      : 0

  const win = listConversationWindowAroundId(c.db, {
    centerId: args.id,
    beforeCount: around,
    afterCount: around,
    scope: 'all',
  })
  if (!win.center) return { ok: false, error: `no such message ${args.id}` }
  const centerEntry = parseEntrySafe(win.center.body)
  if (!centerEntry) return { ok: false, error: `malformed message ${args.id}` }
  const effectiveScope = centerEntry.to?.trim() || scope
  const planMatch = PLAN_SCOPE_RE.exec(effectiveScope)
  if (planMatch) {
    const owner = getPlanOwner(c.db, Number(planMatch[1]))
    if (!owner || owner.initiator !== trig.actor.login) {
      return { ok: false, error: `message ${args.id} is not visible to ${trig.actor.login}` }
    }
  }
  if (!conversationVisibleToActor(c.db, centerEntry, trig.actor.login, effectiveScope)) {
    return { ok: false, error: `message ${args.id} is not visible to ${trig.actor.login}` }
  }
  const full = conversationSearchTextOf(centerEntry)
  const chunk = sliceSafeUtf16(full, offset, maxChars)

  const before: ConversationReadNeighbor[] = []
  const after: ConversationReadNeighbor[] = []
  if (around > 0) {
    const scopedWin = listConversationWindowAroundId(c.db, {
      centerId: args.id,
      beforeCount: around,
      afterCount: around,
      scope: effectiveScope,
    })
    const parsedBefore: { row: ConversationWindowRow; entry: ConversationEntry }[] = []
    for (const row of scopedWin.before) {
      const entry = parseEntrySafe(row.body)
      if (entry) parsedBefore.push({ row, entry })
    }
    const parsedAfter: { row: ConversationWindowRow; entry: ConversationEntry }[] = []
    for (const row of scopedWin.after) {
      const entry = parseEntrySafe(row.body)
      if (entry) parsedAfter.push({ row, entry })
    }
    const isVisible = createBatchConversationVisibilityFilter(
      c.db,
      [...parsedBefore.map((p) => p.entry), ...parsedAfter.map((p) => p.entry)],
      trig.actor.login,
      effectiveScope,
    )
    for (const { row, entry } of parsedBefore) {
      if (isVisible(entry)) before.push(toNeighbor(row, entry))
    }
    for (const { row, entry } of parsedAfter) {
      if (isVisible(entry)) after.push(toNeighbor(row, entry))
    }
  }

  return {
    ok: true,
    scope: effectiveScope,
    target: {
      id: win.center.id,
      at: win.center.at,
      speaker: centerEntry.speaker,
      author: centerEntry.author,
      ...(centerEntry.role ? { role: centerEntry.role } : {}),
      ...(centerEntry.ticketId ? { ticketId: centerEntry.ticketId } : {}),
      ...(centerEntry.planId !== undefined ? { planId: centerEntry.planId } : {}),
      ...(centerEntry.to ? { to: centerEntry.to } : {}),
      text: chunk.text,
      offset: chunk.start,
      chars: full.length,
      hasMore: chunk.hasMore,
      ...(chunk.hasMore ? { nextOffset: chunk.end } : {}),
      ...(win.center.imageCount ? { imageCount: win.center.imageCount } : {}),
    },
    ...(before.length ? { before } : {}),
    ...(after.length ? { after } : {}),
  }
}

export function searchPlanConversation(
  c: Pick<Ctx, 'db'>,
  planId: number,
  args: Omit<ConversationSearchArgs, 'scope'>,
): ConversationSearchResult {
  if (!getPlanById(c.db, planId)) return { ok: false, error: `no such plan ${planId}` }
  const scope = `plan:${planId}`
  return executeScopedSearch(c.db, {
    query: args.query,
    scope,
    since: args.since,
    until: args.until,
    speaker: args.speaker,
    limit: args.limit,
    offset: args.offset,
    relaxed: args.relaxed,
  })
}

export function readPlanConversation(
  c: Pick<Ctx, 'db'>,
  planId: number,
  args: ConversationReadArgs,
): ConversationReadResult {
  if (!getPlanById(c.db, planId)) return { ok: false, error: `no such plan ${planId}` }
  const scope = `plan:${planId}`
  if (!conversationRowInScope(c.db, args.id, scope)) {
    return { ok: false, error: `message ${args.id} is not in ${scope}` }
  }
  const around =
    typeof args.around === 'number' && Number.isFinite(args.around)
      ? Math.max(0, Math.min(MAX_AROUND, Math.floor(args.around)))
      : 0
  const maxChars =
    typeof args.maxChars === 'number' && Number.isFinite(args.maxChars)
      ? Math.max(MIN_READ_CHARS, Math.min(MAX_READ_CHARS, Math.floor(args.maxChars)))
      : DEFAULT_READ_CHARS
  const offset =
    typeof args.offset === 'number' && Number.isFinite(args.offset)
      ? Math.max(0, Math.floor(args.offset))
      : 0

  const win = listConversationWindowAroundId(c.db, {
    centerId: args.id,
    beforeCount: around,
    afterCount: around,
    scope,
  })
  if (!win.center) return { ok: false, error: `no such message ${args.id}` }
  const centerEntry = parseEntrySafe(win.center.body)
  if (!centerEntry) return { ok: false, error: `malformed message ${args.id}` }
  const full = conversationSearchTextOf(centerEntry)
  const chunk = sliceSafeUtf16(full, offset, maxChars)

  const before: ConversationReadNeighbor[] = []
  const after: ConversationReadNeighbor[] = []
  for (const r of win.before) {
    const e = parseEntrySafe(r.body)
    if (e) before.push(toNeighbor(r, e))
  }
  for (const r of win.after) {
    const e = parseEntrySafe(r.body)
    if (e) after.push(toNeighbor(r, e))
  }

  return {
    ok: true,
    scope,
    target: {
      id: win.center.id,
      at: win.center.at,
      speaker: centerEntry.speaker,
      author: centerEntry.author,
      ...(centerEntry.role ? { role: centerEntry.role } : {}),
      ...(centerEntry.ticketId ? { ticketId: centerEntry.ticketId } : {}),
      ...(centerEntry.planId !== undefined ? { planId: centerEntry.planId } : {}),
      ...(centerEntry.to ? { to: centerEntry.to } : {}),
      text: chunk.text,
      offset: chunk.start,
      chars: full.length,
      hasMore: chunk.hasMore,
      ...(chunk.hasMore ? { nextOffset: chunk.end } : {}),
      ...(win.center.imageCount ? { imageCount: win.center.imageCount } : {}),
    },
    ...(before.length ? { before } : {}),
    ...(after.length ? { after } : {}),
  }
}
