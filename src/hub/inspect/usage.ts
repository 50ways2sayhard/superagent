// Usage and cost report, and metrics derived from `journal` (§17.5).
import { estimateTokens } from '../../protocol/context.ts'
import { listUserFacingMainConversationTextsSince } from '../repos/conversations.ts'
import { listSentOutboxBodies } from '../repos/effects.ts'
import {
  countJournalByKinds,
  getFirstPassReviewStats,
  listAssignmentEndedRowsSince,
} from '../repos/journal.ts'
import { getState, listStateByPrefix } from '../repos/kv.ts'
import { countAnsweredHumanQuestions } from '../repos/questions.ts'
import {
  countHumanFollowupInputs,
  getTicketCounts,
  getTicketShortName,
  listTicketShortNamesByIds,
} from '../repos/tickets.ts'
import { countTriggersByDisposition } from '../repos/triggers.ts'
import type { Db } from '../store/db.ts'
import type { InspectCtx } from './index.ts'

export interface TicketUsage {
  ticketId: string
  title?: string
  runs: number
  durationMs: number
  inputTokens: number
  outputTokens: number
  costUsd: number
}

export interface UsageView {
  runs: number
  durationMs: number
  inputTokens: number
  outputTokens: number
  costUsd: number
  tickets: TicketUsage[]
}

export interface AttentionMetricsView {
  humanInterventions: number
  humanFollowups: number
  answeredQuestions: number
  interventionsPerTicket: number | null
  deliveredMessages: number
  humanReadChars: number
  humanReadTokensEst: number
  firstPassReviewRate: number | null
  firstPassReviews: { approved: number; total: number }
}

export interface MetricsView {
  dispositions: Record<string, number>
  tickets: { total: number; open: number; ended: number; archived: number }
  assignments: { runs: number; errors: number; retries: number; gaveUp: number; durationMs: number }
  outbox: { sent: number; failed: number; gaveUp: number }
  usage: { inputTokens: number; outputTokens: number; costUsd: number }
  attention: AttentionMetricsView
}

interface AggregatedTicketUsage {
  ticketId: string
  runs: number
  durationMs: number
  inputTokens: number
  outputTokens: number
  costUsd: number
}

interface UsageBucket {
  input: number
  output: number
  cost: number
}

interface TicketUsageAccumulator {
  runs: number
  durationMs: number
  direct: UsageBucket
  bySession: Map<string, UsageBucket>
}

interface CachedTicketUsage {
  order: number
  rawCostUsd: number
  usage: AggregatedTicketUsage
}

interface TicketUsageSnapshot {
  runs: number
  durationMs: number
  inputTokens: number
  outputTokens: number
  costUsd: number
  tickets: AggregatedTicketUsage[]
}

const EMPTY_TICKET_USAGE_SNAPSHOT: TicketUsageSnapshot = {
  runs: 0,
  durationMs: 0,
  inputTokens: 0,
  outputTokens: 0,
  costUsd: 0,
  tickets: [],
}

function computeCachedTicketUsage(
  ticketId: string,
  t: TicketUsageAccumulator,
  order: number,
): CachedTicketUsage {
  let inp = t.direct.input
  let out = t.direct.output
  let rawCostUsd = t.direct.cost
  for (const s of t.bySession.values()) {
    inp += s.input
    out += s.output
    rawCostUsd += s.cost
  }
  return {
    order,
    rawCostUsd,
    usage: {
      ticketId,
      runs: t.runs,
      durationMs: t.durationMs,
      inputTokens: inp,
      outputTokens: out,
      costUsd: Math.round(rawCostUsd * 1e6) / 1e6,
    },
  }
}

function buildTicketUsageSnapshot(entries: Iterable<CachedTicketUsage>): TicketUsageSnapshot {
  const tickets: AggregatedTicketUsage[] = []
  let runs = 0
  let durationMs = 0
  let inputTokens = 0
  let outputTokens = 0
  let costUsd = 0

  for (const entry of entries) {
    const t = entry.usage
    tickets.push(t)
    runs += t.runs
    durationMs += t.durationMs
    inputTokens += t.inputTokens
    outputTokens += t.outputTokens
    costUsd += entry.rawCostUsd
  }

  return {
    runs,
    durationMs,
    inputTokens,
    outputTokens,
    costUsd: Math.round(costUsd * 1e6) / 1e6,
    tickets,
  }
}

function foldTicketUsageRow(
  byTicket: Map<string, TicketUsageAccumulator>,
  ticketId: string,
  data: string,
  session: string | null,
): void {
  let t = byTicket.get(ticketId)
  if (!t) {
    t = { runs: 0, durationMs: 0, direct: { input: 0, output: 0, cost: 0 }, bySession: new Map() }
    byTicket.set(ticketId, t)
  }
  const d = JSON.parse(data) as {
    durationMs?: number
    usage?: {
      inputTokens?: number
      outputTokens?: number
      costUsd?: number
      cumulative?: boolean
    }
  }
  t.runs++
  t.durationMs += d.durationMs ?? 0
  if (!d.usage) return
  const u: UsageBucket = {
    input: d.usage.inputTokens ?? 0,
    output: d.usage.outputTokens ?? 0,
    cost: d.usage.costUsd ?? 0,
  }
  if (d.usage.cumulative && session) t.bySession.set(session, u)
  else {
    t.direct.input += u.input
    t.direct.output += u.output
    t.direct.cost += u.cost
  }
}

function refreshTicketUsageCache(db: Db): TicketUsageCache {
  let state = ticketUsageCache.get(db)
  if (!state) {
    state = {
      lastSeq: 0,
      nextOrder: 0,
      byTicket: new Map(),
      aggregatedByTicket: new Map(),
      snapshot: null,
    }
    ticketUsageCache.set(db, state)
  }
  const rows = listAssignmentEndedRowsSince(db, state.lastSeq)
  let touched: Set<string> | null = null
  for (const r of rows) {
    if (r.seq > state.lastSeq) state.lastSeq = r.seq
    if (!r.ticketId) continue
    const session = r.assignmentId ? r.sessionRef : null
    foldTicketUsageRow(state.byTicket, r.ticketId, r.data, session)
    touched ??= new Set()
    touched.add(r.ticketId)
  }
  if (touched !== null) {
    for (const ticketId of touched) {
      const acc = state.byTicket.get(ticketId)
      if (!acc) continue
      const existing = state.aggregatedByTicket.get(ticketId)
      const order = existing ? existing.order : state.nextOrder++
      state.aggregatedByTicket.set(ticketId, computeCachedTicketUsage(ticketId, acc, order))
    }
    state.snapshot = null
  }
  return state
}

function aggregateTicketUsage(
  c: InspectCtx,
  filterTicketIds?: string | readonly string[],
): TicketUsageSnapshot {
  if (Array.isArray(filterTicketIds) && filterTicketIds.length === 0) {
    return EMPTY_TICKET_USAGE_SNAPSHOT
  }
  const state = refreshTicketUsageCache(c.db)
  if (filterTicketIds === undefined) {
    state.snapshot ??= buildTicketUsageSnapshot(state.aggregatedByTicket.values())
    return state.snapshot
  }
  if (typeof filterTicketIds === 'string') {
    const entry = state.aggregatedByTicket.get(filterTicketIds)
    if (!entry) return EMPTY_TICKET_USAGE_SNAPSHOT
    const t = entry.usage
    return {
      runs: t.runs,
      durationMs: t.durationMs,
      inputTokens: t.inputTokens,
      outputTokens: t.outputTokens,
      costUsd: t.costUsd,
      tickets: [t],
    }
  }
  const seen = new Set<string>()
  const matched: CachedTicketUsage[] = []
  for (const ticketId of filterTicketIds) {
    if (seen.has(ticketId)) continue
    seen.add(ticketId)
    const entry = state.aggregatedByTicket.get(ticketId)
    if (entry) matched.push(entry)
  }
  if (matched.length === 0) {
    return EMPTY_TICKET_USAGE_SNAPSHOT
  }
  if (matched.length > 1) {
    matched.sort((a, b) => a.order - b.order)
  }
  return buildTicketUsageSnapshot(matched)
}

// Per-ticket and total usage (§17.3, §17.5). When an agent reports `cumulative: true` (Claude Code,
// Codex), a resumed session reports its running session total, so we take the latest figure for each
// session and add any non-cumulative runs.
export function usage(c: InspectCtx, filterTicketId?: string): UsageView {
  const agg = aggregateTicketUsage(c, filterTicketId)
  if (agg.tickets.length === 0) {
    return { ...agg, tickets: [] }
  }

  if (filterTicketId !== undefined) {
    const tickets: TicketUsage[] = agg.tickets.map((t) => {
      const titled = getState(c.db, `ticket_title:${t.ticketId}`)
      const shortName = !titled ? getTicketShortName(c.db, t.ticketId) : undefined
      const title =
        titled ??
        (shortName && shortName.toLowerCase() !== t.ticketId.toLowerCase() ? shortName : undefined)
      return { ...t, ...(title ? { title } : {}) }
    })
    return { ...agg, tickets }
  }

  const titleMap = new Map<string, string>()
  for (const row of listStateByPrefix(c.db, 'ticket_title:')) {
    titleMap.set(row.key.slice('ticket_title:'.length), row.value)
  }
  const missingTitleIds = agg.tickets
    .filter((t) => !titleMap.get(t.ticketId))
    .map((t) => t.ticketId)
  const shortNameMap =
    missingTitleIds.length > 0
      ? listTicketShortNamesByIds(c.db, missingTitleIds)
      : new Map<string, string>()

  const tickets: TicketUsage[] = agg.tickets.map((t) => {
    const titled = titleMap.get(t.ticketId)
    const shortName = !titled ? shortNameMap.get(t.ticketId) : undefined
    const title =
      titled ??
      (shortName && shortName.toLowerCase() !== t.ticketId.toLowerCase() ? shortName : undefined)
    return { ...t, ...(title ? { title } : {}) }
  })

  return { ...agg, tickets }
}

export function usageSummaryByTicket(
  c: InspectCtx,
  filterTicketIds?: string | readonly string[],
): Map<string, { totalTokens: number; costUsd?: number }> {
  const out = new Map<string, { totalTokens: number; costUsd?: number }>()
  for (const t of aggregateTicketUsage(c, filterTicketIds).tickets) {
    const totalTokens = t.inputTokens + t.outputTokens
    if (totalTokens > 0 || t.costUsd > 0) {
      out.set(t.ticketId, {
        totalTokens,
        ...(t.costUsd > 0 ? { costUsd: t.costUsd } : {}),
      })
    }
  }
  return out
}

interface ConversationReadMetricsCache {
  lastId: number
  deliveredMessages: number
  humanReadChars: number
  humanReadTokensEst: number
}

interface EndedRunMetricsCache {
  lastSeq: number
  runs: number
  durationMs: number
  errors: number
  direct: UsageBucket
  bySession: Map<string, Map<string, UsageBucket>>
}

interface TicketUsageCache {
  lastSeq: number
  nextOrder: number
  byTicket: Map<string, TicketUsageAccumulator>
  aggregatedByTicket: Map<string, CachedTicketUsage>
  snapshot: TicketUsageSnapshot | null
}

const METRICS_JOURNAL_KINDS = [
  'retry.scheduled',
  'retry.gave_up',
  'outbox.sent',
  'outbox.failed',
  'outbox.gave_up',
] as const

const conversationReadMetricsCache = new WeakMap<Db, ConversationReadMetricsCache>()
const endedRunMetricsCache = new WeakMap<Db, EndedRunMetricsCache>()
const ticketUsageCache = new WeakMap<Db, TicketUsageCache>()

function getConversationReadMetrics(db: Db): {
  deliveredMessages: number
  humanReadChars: number
  humanReadTokensEst: number
} {
  let state = conversationReadMetricsCache.get(db)
  if (!state) {
    state = { lastId: 0, deliveredMessages: 0, humanReadChars: 0, humanReadTokensEst: 0 }
    conversationReadMetricsCache.set(db, state)
  }
  const { lastId, texts } = listUserFacingMainConversationTextsSince(db, state.lastId)
  state.lastId = lastId
  for (const text of texts) {
    state.deliveredMessages++
    state.humanReadChars += text.length
    state.humanReadTokensEst += estimateTokens(text)
  }
  if (state.deliveredMessages > 0) {
    return {
      deliveredMessages: state.deliveredMessages,
      humanReadChars: state.humanReadChars,
      humanReadTokensEst: state.humanReadTokensEst,
    }
  }
  const outboxBodies = listSentOutboxBodies(db)
  let humanReadChars = 0
  let humanReadTokensEst = 0
  for (const body of outboxBodies) {
    humanReadChars += body.length
    humanReadTokensEst += estimateTokens(body)
  }
  return {
    deliveredMessages: outboxBodies.length,
    humanReadChars,
    humanReadTokensEst,
  }
}

function getEndedRunMetrics(db: Db): {
  runs: number
  durationMs: number
  errors: number
  inputTokens: number
  outputTokens: number
  costUsd: number
} {
  let state = endedRunMetricsCache.get(db)
  if (!state) {
    state = {
      lastSeq: 0,
      runs: 0,
      durationMs: 0,
      errors: 0,
      direct: { input: 0, output: 0, cost: 0 },
      bySession: new Map(),
    }
    endedRunMetricsCache.set(db, state)
  }
  const rows = listAssignmentEndedRowsSince(db, state.lastSeq)
  for (const r of rows) {
    if (r.seq > state.lastSeq) state.lastSeq = r.seq
    const d = JSON.parse(r.data) as {
      outcome?: string
      durationMs?: number
      usage?: {
        inputTokens?: number
        outputTokens?: number
        costUsd?: number
        cumulative?: boolean
      }
    }
    if (d.outcome === 'error') state.errors++
    if (!r.ticketId) continue
    state.runs++
    state.durationMs += d.durationMs ?? 0
    if (!d.usage) continue
    const u: UsageBucket = {
      input: d.usage.inputTokens ?? 0,
      output: d.usage.outputTokens ?? 0,
      cost: d.usage.costUsd ?? 0,
    }
    const session = r.assignmentId ? r.sessionRef : null
    if (d.usage.cumulative && session) {
      let ticketSessions = state.bySession.get(r.ticketId)
      if (!ticketSessions) {
        ticketSessions = new Map()
        state.bySession.set(r.ticketId, ticketSessions)
      }
      ticketSessions.set(session, u)
    } else {
      state.direct.input += u.input
      state.direct.output += u.output
      state.direct.cost += u.cost
    }
  }
  let inputTokens = state.direct.input
  let outputTokens = state.direct.output
  let costUsd = state.direct.cost
  for (const ticketSessions of state.bySession.values()) {
    for (const s of ticketSessions.values()) {
      inputTokens += s.input
      outputTokens += s.output
      costUsd += s.cost
    }
  }
  return {
    runs: state.runs,
    durationMs: state.durationMs,
    errors: state.errors,
    inputTokens,
    outputTokens,
    costUsd: Math.round(costUsd * 1e6) / 1e6,
  }
}

export function metrics(c: InspectCtx): MetricsView {
  const dispositions = countTriggersByDisposition(c.db)
  const counts = getTicketCounts(c.db)
  const journalCounts = countJournalByKinds(c.db, METRICS_JOURNAL_KINDS)
  const ended = getEndedRunMetrics(c.db)
  const humanFollowups = countHumanFollowupInputs(c.db)
  const answeredQuestions = countAnsweredHumanQuestions(c.db)
  const humanInterventions = humanFollowups + answeredQuestions
  const interventionsPerTicket =
    counts.total > 0 ? Number((humanInterventions / counts.total).toFixed(3)) : null
  const { deliveredMessages, humanReadChars, humanReadTokensEst } = getConversationReadMetrics(c.db)
  const firstPassReviews = getFirstPassReviewStats(c.db)
  const firstPassReviewRate =
    firstPassReviews.total > 0
      ? Number((firstPassReviews.approved / firstPassReviews.total).toFixed(4))
      : null

  return {
    dispositions,
    tickets: {
      total: counts.total,
      open: counts.total - counts.ended - counts.archived,
      ended: counts.ended,
      archived: counts.archived,
    },
    assignments: {
      runs: ended.runs,
      errors: ended.errors,
      retries: journalCounts['retry.scheduled'] ?? 0,
      gaveUp: journalCounts['retry.gave_up'] ?? 0,
      durationMs: ended.durationMs,
    },
    outbox: {
      sent: journalCounts['outbox.sent'] ?? 0,
      failed: journalCounts['outbox.failed'] ?? 0,
      gaveUp: journalCounts['outbox.gave_up'] ?? 0,
    },
    usage: {
      inputTokens: ended.inputTokens,
      outputTokens: ended.outputTokens,
      costUsd: ended.costUsd,
    },
    attention: {
      humanInterventions,
      humanFollowups,
      answeredQuestions,
      interventionsPerTicket,
      deliveredMessages,
      humanReadChars,
      humanReadTokensEst,
      firstPassReviewRate,
      firstPassReviews,
    },
  }
}
