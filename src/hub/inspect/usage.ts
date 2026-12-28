// Usage and cost report, and metrics derived from `journal` (§17.5).
import { estimateTokens } from '../../protocol/context.ts'
import { listAssignmentSessionMap } from '../repos/assignments.ts'
import { listUserFacingMainConversationTexts } from '../repos/conversations.ts'
import { listSentOutboxBodies } from '../repos/effects.ts'
import {
  countAssignmentEndedErrors,
  countJournalByKind,
  getFirstPassReviewStats,
  listAssignmentEndedJournalRows,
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

function aggregateTicketUsage(
  c: InspectCtx,
  filterTicketIds?: string | readonly string[],
): {
  runs: number
  durationMs: number
  inputTokens: number
  outputTokens: number
  costUsd: number
  tickets: AggregatedTicketUsage[]
} {
  if (Array.isArray(filterTicketIds) && filterTicketIds.length === 0) {
    return { runs: 0, durationMs: 0, inputTokens: 0, outputTokens: 0, costUsd: 0, tickets: [] }
  }
  const rows = listAssignmentEndedJournalRows(c.db, filterTicketIds)
  if (rows.length === 0) {
    return {
      runs: 0,
      durationMs: 0,
      inputTokens: 0,
      outputTokens: 0,
      costUsd: 0,
      tickets: [],
    }
  }
  const sessions = listAssignmentSessionMap(c.db, filterTicketIds)

  const byTicket = new Map<
    string,
    {
      runs: number
      durationMs: number
      direct: { input: number; output: number; cost: number }
      bySession: Map<string, { input: number; output: number; cost: number }>
    }
  >()

  for (const r of rows) {
    if (!r.ticketId) continue
    let t = byTicket.get(r.ticketId)
    if (!t) {
      t = { runs: 0, durationMs: 0, direct: { input: 0, output: 0, cost: 0 }, bySession: new Map() }
      byTicket.set(r.ticketId, t)
    }
    const d = JSON.parse(r.data) as {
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
    if (!d.usage) continue
    const u = {
      input: d.usage.inputTokens ?? 0,
      output: d.usage.outputTokens ?? 0,
      cost: d.usage.costUsd ?? 0,
    }
    const session = r.assignmentId ? sessions.get(r.assignmentId) : null
    if (d.usage.cumulative && session) t.bySession.set(session, u)
    else {
      t.direct.input += u.input
      t.direct.output += u.output
      t.direct.cost += u.cost
    }
  }

  const tickets: AggregatedTicketUsage[] = []
  let runs = 0
  let durationMs = 0
  let inputTokens = 0
  let outputTokens = 0
  let costUsd = 0

  for (const [ticketId, t] of byTicket) {
    let inp = t.direct.input
    let out = t.direct.output
    let cost = t.direct.cost
    for (const s of t.bySession.values()) {
      inp += s.input
      out += s.output
      cost += s.cost
    }
    const roundedCost = Math.round(cost * 1e6) / 1e6
    tickets.push({
      ticketId,
      runs: t.runs,
      durationMs: t.durationMs,
      inputTokens: inp,
      outputTokens: out,
      costUsd: roundedCost,
    })
    runs += t.runs
    durationMs += t.durationMs
    inputTokens += inp
    outputTokens += out
    costUsd += cost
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

export function metrics(c: InspectCtx): MetricsView {
  const dispositions = countTriggersByDisposition(c.db)
  const counts = getTicketCounts(c.db)

  const countKind = (kind: string) => countJournalByKind(c.db, kind)
  const errors = countAssignmentEndedErrors(c.db)

  const u = usage(c)
  const humanFollowups = countHumanFollowupInputs(c.db)
  const answeredQuestions = countAnsweredHumanQuestions(c.db)
  const humanInterventions = humanFollowups + answeredQuestions
  const interventionsPerTicket =
    counts.total > 0 ? Number((humanInterventions / counts.total).toFixed(3)) : null
  const convTexts = listUserFacingMainConversationTexts(c.db)
  const readTexts = convTexts.length > 0 ? convTexts : listSentOutboxBodies(c.db)
  const deliveredMessages = readTexts.length
  const humanReadChars = readTexts.reduce((sum, s) => sum + s.length, 0)
  const humanReadTokensEst = readTexts.reduce((sum, s) => sum + estimateTokens(s), 0)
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
      runs: u.runs,
      errors,
      retries: countKind('retry.scheduled'),
      gaveUp: countKind('retry.gave_up'),
      durationMs: u.durationMs,
    },
    outbox: {
      sent: countKind('outbox.sent'),
      failed: countKind('outbox.failed'),
      gaveUp: countKind('outbox.gave_up'),
    },
    usage: { inputTokens: u.inputTokens, outputTokens: u.outputTokens, costUsd: u.costUsd },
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
