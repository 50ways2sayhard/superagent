// Deterministic L0 Hub State Brief (<= 3 KB UTF-8, code-built metadata ONLY —
// zero untrusted message bodies, report bodies, or user notes) and cursor-paged
// per-ticket delta reader (`readTicketDelta`) for warm-start / post-compaction
// context injection and on-demand inspection.
import { createHash } from 'node:crypto'
import type { Report } from '../../protocol/assignment.ts'
import type { Ctx } from '../engine/context.ts'
import type {
  PreparedBriefSnapshot,
  PreparedStateDelta,
  StateBaselineEntry,
} from '../session/types.ts'
import { paused } from '../services/pause.ts'
import { planStatusFromCode } from '../shared/plan-status.ts'
import { tx } from '../store/db.ts'
import {
  clearDeliveryBaseline,
  deleteDeliveryBaselineEntries,
  getMaxDeliveryBaselineUpdatedAt,
  hasDeliveryBaseline,
  listDeliveryBaseline,
  replaceDeliveryBaseline,
  upsertDeliveryBaselineEntries,
} from '../repos/delivery-baseline.ts'
import {
  listLatestNonProgressReportsForTicket,
  listNonProgressReportsAfterId,
  listNonProgressReportsForTicket,
  listNonProgressReportsInTimeWindow,
  maxAssignmentAtByTicket,
  type ReportSummaryRow,
} from '../repos/assignments.ts'
import { countPendingProposals } from '../repos/control-proposals.ts'
import { countDeadEffects, countDeadOutbox } from '../repos/effects.ts'
import {
  getJournalTimestampBySeq,
  listTicketJournalSince,
  maxJournalAtByTicket,
  maxReferencedReportIdBeforeSeq,
} from '../repos/journal.ts'
import {
  getActivePlanBriefRow,
  listActivePlanBriefRows,
  type ActivePlanBriefRow,
} from '../repos/plans.ts'
import { getState, listStateByPrefix } from '../repos/kv.ts'
import {
  getPendingHumanQuestionBriefRow,
  listPendingHumanQuestions,
  type PendingHumanQuestionBriefRow,
} from '../repos/questions.ts'
import {
  countPlanTicketProgress,
  countPlanTicketProgressForPlan,
  countUnarchivedEndedTickets,
  getTicketMeta,
  listLiveTicketSummaries,
  listRecentEndedTicketSummaries,
  type TicketSummaryRow,
} from '../repos/tickets.ts'
import { phaseOf, phasesOf } from './views.ts'

export const BRIEF_MAX_BYTES = 3072
export const MAIN_SESSION_BASELINE_KEY = 'main'
export const STATE_DELTA_MAX_ITEMS = 12
export const STATE_DELTA_MAX_BYTES = 1536

const BRIEF_CAP_LADDER = [8, 6, 4, 2, 1, 0] as const
const DELTA_REPORT_SUMMARY_CHARS = 160

interface BriefStateEntry {
  entryKey: string
  fingerprint: string
  priority: number
  summary: string
  lastAt: number
}

interface CollectedBriefData {
  personLines: string[]
  activeLines: string[]
  recentLines: string[]
  recentTotalCount: number
  roleNames: string[]
  projectNames: string[]
  pausedState: boolean
  pendingProposals: number
  deadEffects: number
  deadOutbox: number
  entries: BriefStateEntry[]
}

interface BriefQueryOpts {
  activeSnoozes?: ReadonlyMap<string, number>
  initiator?: string
}

type BriefCtx = Pick<Ctx, 'db' | 'now' | 'roles' | 'projects'>

function sanitizeMetaToken(raw: string | null | undefined, maxChars: number): string {
  if (typeof raw !== 'string') return ''
  // Keep strictly single-line printable characters so external punctuation/newlines never inject formatting.
  const clean = raw
    .replace(/[\r\n\t]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
  if (!clean) return ''
  if (clean.length <= maxChars) return clean
  return `${clean.slice(0, Math.max(1, maxChars - 1)).trimEnd()}…`
}

function formatAgeShort(deltaMs: number): string {
  const sec = Math.max(0, Math.floor(deltaMs / 1000))
  if (sec < 60) return `${sec}s`
  const min = Math.floor(sec / 60)
  if (min < 60) return `${min}m`
  const hr = Math.floor(min / 60)
  if (hr < 48) return `${hr}h`
  return `${Math.floor(hr / 24)}d`
}

function truncateUtf8Bytes(input: string, maxBytes: number): string {
  if (Buffer.byteLength(input, 'utf8') <= maxBytes) return input
  let low = 0
  let high = input.length
  while (low < high) {
    const mid = Math.ceil((low + high) / 2)
    let slice = input.slice(0, mid)
    // Avoid splitting a UTF-16 surrogate pair at the slice boundary.
    const lastCode = slice.charCodeAt(slice.length - 1)
    if (lastCode >= 0xd800 && lastCode <= 0xdbff) {
      slice = slice.slice(0, -1)
    }
    if (Buffer.byteLength(slice, 'utf8') <= maxBytes) {
      low = slice.length
    } else {
      high = mid - 1
    }
  }
  return input.slice(0, low)
}

function formatSectionList(
  label: string,
  items: string[],
  cap: number,
  totalCount = items.length,
): string[] {
  const total = Math.max(totalCount, items.length)
  if (total === 0) return []
  if (cap <= 0) {
    return [`${label} (${total}): (+${total} more)`]
  }
  const shown = items.slice(0, cap)
  const lines = [`${label} (${total}):`, ...shown]
  if (total > shown.length) {
    lines.push(`  (+${total - shown.length} more)`)
  }
  return lines
}

function parseStalledReason(raw: string | undefined): string | undefined {
  if (raw === undefined) return undefined
  try {
    const parsed = JSON.parse(raw) as { reason?: unknown }
    return typeof parsed.reason === 'string' && parsed.reason ? parsed.reason : 'stalled'
  } catch {
    return 'stalled'
  }
}

function classifyTicketBriefRow(
  r: TicketSummaryRow,
  phase: string,
  stalledReason: string | undefined,
  lastAt: number,
  now: number,
  activeSnoozes?: ReadonlyMap<string, number>,
): { bucket: 'person' | 'active' | 'recent'; line: string; entry: BriefStateEntry } | undefined {
  const placement = r.placement
  const age = formatAgeShort(now - lastAt)
  const projToken = placement?.project ? sanitizeMetaToken(placement.project, 24) : ''
  const roleToken = placement?.role ? sanitizeMetaToken(placement.role, 20) : ''
  const projTag = projToken ? ` @${projToken}` : ''
  const roleTag = roleToken ? ` ->${roleToken}` : ''
  const slug = sanitizeMetaToken(r.shortName, 36)
  const stalledToken = stalledReason ? sanitizeMetaToken(stalledReason, 24) : ''
  const stalledTag = stalledReason ? ` [stalled:${stalledToken}]` : ''
  const stalledFp = stalledReason ? `|stalled=${stalledToken}` : ''

  if (phase.startsWith('person/')) {
    if (activeSnoozes?.has(`ticket:${r.id}`)) return undefined
    return {
      bucket: 'person',
      line: `- ${r.id} [${phase}]${stalledTag}${projTag}${roleTag} (${slug}) ${age}`,
      entry: {
        entryKey: `ticket:${r.id}`,
        fingerprint: `phase=${phase}|proj=${projToken}|role=${roleToken}|slug=${slug}${stalledFp}`,
        priority: 0,
        summary: `${r.id} [${phase}]${stalledTag}${projTag}${roleTag} (${slug})`,
        lastAt,
      },
    }
  }
  if (
    phase === 'working' ||
    phase === 'working/queued' ||
    (Boolean(stalledReason) && phase === 'idle')
  ) {
    // Collapse working/queued and working into one active bucket so launching a freshly accepted ticket does not trigger a noisy Turn-2 echo.
    const fpPhase = phase === 'working/queued' ? 'working' : phase
    return {
      bucket: 'active',
      line: `- ${r.id} [${phase}]${stalledTag}${projTag}${roleTag} (${slug}) ${age}`,
      entry: {
        entryKey: `ticket:${r.id}`,
        fingerprint: `phase=${fpPhase}|proj=${projToken}|role=${roleToken}|slug=${slug}${stalledFp}`,
        priority: 1,
        summary: `${r.id} [${phase}]${stalledTag}${projTag}${roleTag} (${slug})`,
        lastAt,
      },
    }
  }
  if (phase === 'ended') {
    return {
      bucket: 'recent',
      line: `- ${r.id} [ended]${projTag}${roleTag} (${slug}) ${age}`,
      entry: {
        entryKey: `ticket:${r.id}`,
        fingerprint: `phase=ended|proj=${projToken}|role=${roleToken}|slug=${slug}`,
        priority: 2,
        summary: `${r.id} [ended]${projTag}${roleTag} (${slug})`,
        lastAt,
      },
    }
  }
  return undefined
}

function classifyPlanBriefRow(
  p: ActivePlanBriefRow,
  counts: { total: number; done: number } | undefined,
  now: number,
  activeSnoozes?: ReadonlyMap<string, number>,
): { bucket: 'person' | 'active'; line: string; entry: BriefStateEntry } | undefined {
  const status = planStatusFromCode(p.statusCode)
  const projToken = p.projectName ? sanitizeMetaToken(p.projectName, 24) : ''
  const projTag = projToken ? ` @${projToken}` : ''
  const slug = sanitizeMetaToken(p.slug, 32)
  const age = formatAgeShort(now - p.updatedAt)

  if (
    status === 'pending_review' ||
    status === 'needs_attention' ||
    status === 'pending_acceptance'
  ) {
    if (activeSnoozes?.has(`plan:${p.id}`)) return undefined
    return {
      bucket: 'person',
      line: `- plan#${p.id} @plan:${slug} [${status}]${projTag} ${age}`,
      entry: {
        entryKey: `plan:${p.id}`,
        fingerprint: `status=${status}|slug=${slug}|proj=${projToken}|prog=`,
        priority: 0,
        summary: `plan#${p.id} @plan:${slug} [${status}]${projTag}`,
        lastAt: p.updatedAt,
      },
    }
  }
  if (status === 'executing' || status === 'drafting') {
    const progTag = counts && counts.total > 0 ? ` ${counts.done}/${counts.total}` : ''
    return {
      bucket: 'active',
      line: `- plan#${p.id} @plan:${slug} [${status}]${projTag}${progTag} ${age}`,
      entry: {
        entryKey: `plan:${p.id}`,
        fingerprint: `status=${status}|slug=${slug}|proj=${projToken}|prog=${progTag.trim()}`,
        priority: 1,
        summary: `plan#${p.id} @plan:${slug} [${status}]${projTag}${progTag}`,
        lastAt: p.updatedAt,
      },
    }
  }
  return undefined
}

function classifyQuestionBriefRow(
  q: PendingHumanQuestionBriefRow,
  now: number,
  activeSnoozes?: ReadonlyMap<string, number>,
): { line: string; entry: BriefStateEntry } | undefined {
  if (activeSnoozes?.has(`question:${q.id}`)) return undefined
  const scope = q.ticketId ? q.ticketId : typeof q.planId === 'number' ? `plan#${q.planId}` : 'main'
  return {
    line: `- Q#${q.id} (${q.callerKind}:${scope}) ${formatAgeShort(now - q.createdAt)}`,
    entry: {
      entryKey: `question:${q.id}`,
      fingerprint: `caller=${q.callerKind}|scope=${scope}`,
      priority: 0,
      summary: `Q#${q.id} (${q.callerKind}:${scope})`,
      lastAt: q.createdAt,
    },
  }
}

function collectSysBriefSnapshot(c: BriefCtx, now: number) {
  const pausedState = Boolean(paused(c.db))
  const pendingProposals = countPendingProposals(c.db)
  const deadEffects = countDeadEffects(c.db)
  const deadOutbox = countDeadOutbox(c.db)
  const roleNames = c.roles.map((r) => sanitizeMetaToken(r.name, 24)).filter(Boolean)
  const projectNames = c.projects.map((p) => sanitizeMetaToken(p.name, 24)).filter(Boolean)
  const entry: BriefStateEntry = {
    entryKey: 'sys',
    fingerprint: `paused=${pausedState ? 'yes' : 'no'}|proposals=${pendingProposals}|dead_effects=${deadEffects}|dead_outbox=${deadOutbox}|roles=${roleNames.join(',')}|projects=${projectNames.join(',')}`,
    priority: 0,
    summary: `SYS paused=${pausedState ? 'yes' : 'no'} proposals=${pendingProposals} dead_effects=${deadEffects} dead_outbox=${deadOutbox}`,
    lastAt: now,
  }
  return {
    pausedState,
    pendingProposals,
    deadEffects,
    deadOutbox,
    roleNames,
    projectNames,
    entry,
  }
}

function resolveTargetedBriefEntry(
  c: BriefCtx,
  key: string,
  opts?: BriefQueryOpts,
): BriefStateEntry | undefined {
  if (key === 'sys') {
    return collectSysBriefSnapshot(c, c.now()).entry
  }
  if (key.startsWith('ticket:')) {
    const ticketId = key.slice('ticket:'.length)
    if (!ticketId) return undefined
    const row = getTicketMeta(c.db, ticketId)
    if (!row || row.archived !== null) return undefined
    if (opts?.initiator && row.placement?.initiator !== opts.initiator) return undefined
    const phase = phaseOf({ db: c.db, now: c.now }, row.id, row.ended, row.archived)
    const stalledReason =
      phase === 'ended' ? undefined : parseStalledReason(getState(c.db, `ticket_stalled:${row.id}`))
    return classifyTicketBriefRow(
      row,
      phase,
      stalledReason,
      row.createdAt,
      c.now(),
      opts?.activeSnoozes,
    )?.entry
  }
  if (key.startsWith('plan:')) {
    const rawId = key.slice('plan:'.length)
    if (!/^[1-9]\d*$/.test(rawId)) return undefined
    const planId = Number(rawId)
    if (!Number.isSafeInteger(planId)) return undefined
    const row = getActivePlanBriefRow(c.db, planId, opts?.initiator)
    if (!row) return undefined
    const status = planStatusFromCode(row.statusCode)
    const counts =
      status === 'executing' || status === 'drafting'
        ? countPlanTicketProgressForPlan(c.db, row.id)
        : undefined
    return classifyPlanBriefRow(row, counts, c.now(), opts?.activeSnoozes)?.entry
  }
  if (key.startsWith('question:')) {
    const questionId = key.slice('question:'.length)
    if (!questionId) return undefined
    if (opts?.activeSnoozes?.has(key)) return undefined
    const row = getPendingHumanQuestionBriefRow(c.db, questionId, opts?.initiator)
    if (!row) return undefined
    return classifyQuestionBriefRow(row, c.now(), opts?.activeSnoozes)?.entry
  }
  return undefined
}

function collectBriefData(c: BriefCtx, opts?: BriefQueryOpts): CollectedBriefData {
  const now = c.now()
  const sys = collectSysBriefSnapshot(c, now)

  const liveRows = listLiveTicketSummaries(c.db, opts?.initiator)
  const recentEndedRows = listRecentEndedTicketSummaries(c.db, BRIEF_CAP_LADDER[0], opts?.initiator)
  const recentTotalCount = countUnarchivedEndedTickets(c.db, opts?.initiator)
  const ticketRows = [...liveRows, ...recentEndedRows]
  const ticketIds = ticketRows.map((r) => r.id)
  const journalMaxAt = maxJournalAtByTicket(c.db, ticketIds)
  const assignMaxAt = maxAssignmentAtByTicket(c.db, ticketIds)
  const stalledReasons = new Map<string, string>()
  for (const row of listStateByPrefix(c.db, 'ticket_stalled:')) {
    const tid = row.key.slice('ticket_stalled:'.length)
    if (!tid) continue
    const reason = parseStalledReason(row.value)
    if (reason) stalledReasons.set(tid, reason)
  }

  type ClassifiedTicket = {
    id: string
    line: string
    lastAt: number
  }
  const personTickets: ClassifiedTicket[] = []
  const activeTickets: ClassifiedTicket[] = []
  const recentTickets: ClassifiedTicket[] = []
  const entries: BriefStateEntry[] = []

  const phases = phasesOf(
    { db: c.db, now: c.now },
    ticketRows.map((r) => ({
      id: r.id,
      ended: r.ended,
      archived: r.archived,
      placement: r.placement ?? null,
      longLived: r.longLived,
    })),
  )

  for (const r of ticketRows) {
    const phase = phases.get(r.id)!
    const jAt = journalMaxAt.get(r.id) ?? 0
    const aAt = assignMaxAt.get(r.id) ?? 0
    const lastAt = Math.max(r.createdAt, jAt, aAt)
    const classified = classifyTicketBriefRow(
      r,
      phase,
      stalledReasons.get(r.id),
      lastAt,
      now,
      opts?.activeSnoozes,
    )
    if (!classified) continue
    if (classified.bucket === 'person') {
      personTickets.push({ id: r.id, line: classified.line, lastAt })
    } else if (classified.bucket === 'active') {
      activeTickets.push({ id: r.id, line: classified.line, lastAt })
    } else {
      recentTickets.push({ id: r.id, line: classified.line, lastAt })
    }
    entries.push(classified.entry)
  }

  personTickets.sort((a, b) => b.lastAt - a.lastAt || b.id.localeCompare(a.id))
  activeTickets.sort((a, b) => b.lastAt - a.lastAt || b.id.localeCompare(a.id))
  recentTickets.sort((a, b) => b.lastAt - a.lastAt || b.id.localeCompare(a.id))

  const personLines: string[] = personTickets.map((t) => t.line)
  const activeLines: string[] = activeTickets.map((t) => t.line)
  const recentLines: string[] = recentTickets.map((t) => t.line)

  const planRows = listActivePlanBriefRows(c.db, opts?.initiator)
  if (planRows.length > 0) {
    const planTicketProgress = countPlanTicketProgress(c.db)
    for (const p of planRows) {
      const classified = classifyPlanBriefRow(
        p,
        planTicketProgress.get(p.id),
        now,
        opts?.activeSnoozes,
      )
      if (!classified) continue
      if (classified.bucket === 'person') {
        personLines.push(classified.line)
      } else {
        activeLines.push(classified.line)
      }
      entries.push(classified.entry)
    }
  }

  const qRows = listPendingHumanQuestions(c.db, opts?.initiator)
  for (const q of qRows) {
    const classified = classifyQuestionBriefRow(q, now, opts?.activeSnoozes)
    if (!classified) continue
    personLines.push(classified.line)
    entries.push(classified.entry)
  }

  entries.push(sys.entry)

  return {
    personLines,
    activeLines,
    recentLines,
    recentTotalCount: Math.max(recentTotalCount, recentLines.length),
    roleNames: sys.roleNames,
    projectNames: sys.projectNames,
    pausedState: sys.pausedState,
    pendingProposals: sys.pendingProposals,
    deadEffects: sys.deadEffects,
    deadOutbox: sys.deadOutbox,
    entries,
  }
}

function renderL0Brief(data: CollectedBriefData): string {
  const {
    personLines,
    activeLines,
    recentLines,
    recentTotalCount,
    roleNames,
    projectNames,
    pausedState,
    pendingProposals,
    deadEffects,
    deadOutbox,
  } = data

  const formatMetaHeader = (nameCap: number): string[] => {
    const rolesShown = roleNames.slice(0, nameCap)
    const projsShown = projectNames.slice(0, nameCap)
    const rolesText =
      roleNames.length === 0
        ? 'none'
        : `${rolesShown.join(',')}${roleNames.length > nameCap ? `(+${roleNames.length - nameCap})` : ''}`
    const projsText =
      projectNames.length === 0
        ? 'none'
        : `${projsShown.join(',')}${projectNames.length > nameCap ? `(+${projectNames.length - nameCap})` : ''}`
    return [
      `SYS paused=${pausedState ? 'yes' : 'no'} proposals=${pendingProposals} dead_effects=${deadEffects} dead_outbox=${deadOutbox}`,
      `CFG roles=[${rolesText}] projects=[${projsText}]`,
    ]
  }

  const footer = 'Use sa_brief / sa_delta / sa_tickets / sa_plans for full detail.'

  for (const cap of BRIEF_CAP_LADDER) {
    const lines = [
      ...formatMetaHeader(cap === 0 ? 4 : 12),
      ...formatSectionList('PERSON', personLines, cap),
      ...formatSectionList('ACTIVE', activeLines, cap),
      ...formatSectionList('RECENT', recentLines, cap, recentTotalCount),
      footer,
    ]
    const out = lines.join('\n')
    if (Buffer.byteLength(out, 'utf8') <= BRIEF_MAX_BYTES) {
      return out
    }
  }

  // Worst-case cap=0 overflow (e.g. extraordinarily long header values): shrink header names then UTF-8 clamp.
  const recentCount = Math.max(recentTotalCount, recentLines.length)
  const compactHeader = [
    ...formatMetaHeader(2),
    ...(personLines.length ? [`PERSON (${personLines.length})`] : []),
    ...(activeLines.length ? [`ACTIVE (${activeLines.length})`] : []),
    ...(recentCount ? [`RECENT (${recentCount})`] : []),
    footer,
  ].join('\n')

  return truncateUtf8Bytes(compactHeader, BRIEF_MAX_BYTES)
}

export function buildL0Brief(
  c: Pick<Ctx, 'db' | 'now' | 'roles' | 'projects'>,
  opts?: { activeSnoozes?: ReadonlyMap<string, number>; initiator?: string },
): string {
  return renderL0Brief(collectBriefData(c, opts))
}

export function prepareBriefSnapshot(
  c: Pick<Ctx, 'db' | 'now' | 'roles' | 'projects'>,
  sessionKey: string = MAIN_SESSION_BASELINE_KEY,
  opts?: { activeSnoozes?: ReadonlyMap<string, number>; initiator?: string },
): PreparedBriefSnapshot {
  const data = collectBriefData(c, opts)
  const preparedAt = Math.max(c.now(), getMaxDeliveryBaselineUpdatedAt(c.db, sessionKey))
  return {
    brief: renderL0Brief(data),
    entries: data.entries.map(({ entryKey, fingerprint }) => ({ entryKey, fingerprint })),
    preparedAt,
  }
}

export function commitBriefBaseline(
  c: Pick<Ctx, 'db' | 'now'>,
  sessionKey: string,
  snapshot: PreparedBriefSnapshot,
): void {
  tx(c.db, () => {
    const at = Math.max(c.now(), getMaxDeliveryBaselineUpdatedAt(c.db, sessionKey) + 1)
    replaceDeliveryBaseline(c.db, sessionKey, snapshot.entries, at)
  })
}

export function prepareStateDelta(
  c: Pick<Ctx, 'db' | 'now' | 'roles' | 'projects'>,
  sessionKey: string = MAIN_SESSION_BASELINE_KEY,
  opts?: {
    activeSnoozes?: ReadonlyMap<string, number>
    initiator?: string
    maxItems?: number
    maxBytes?: number
  },
): PreparedStateDelta | null {
  const baseline = listDeliveryBaseline(c.db, sessionKey)
  const preparedAt = Math.max(c.now(), getMaxDeliveryBaselineUpdatedAt(c.db, sessionKey))
  if (baseline.size === 0) {
    return {
      sessionKey,
      preparedAt,
      hash: '',
      text: '',
      deliveredUpserts: [],
      deliveredDeletes: [],
      pendingCount: 0,
      needsFullBrief: true,
    }
  }

  const data = collectBriefData(c, opts)
  const currentMap = new Map<string, BriefStateEntry>()
  for (const e of data.entries) currentMap.set(e.entryKey, e)

  interface DiffItem {
    op: '+' | '~' | '-'
    entryKey: string
    fingerprint?: string
    priority: number
    lastAt: number
    summary: string
  }
  const diffs: DiffItem[] = []
  for (const e of data.entries) {
    const prev = baseline.get(e.entryKey)
    if (!prev) {
      diffs.push({
        op: '+',
        entryKey: e.entryKey,
        fingerprint: e.fingerprint,
        priority: e.priority,
        lastAt: e.lastAt,
        summary: e.summary,
      })
    } else if (prev.fingerprint !== e.fingerprint) {
      diffs.push({
        op: '~',
        entryKey: e.entryKey,
        fingerprint: e.fingerprint,
        priority: e.priority,
        lastAt: e.lastAt,
        summary: e.summary,
      })
    }
  }
  for (const prevKey of baseline.keys()) {
    if (!currentMap.has(prevKey)) {
      diffs.push({
        op: '-',
        entryKey: prevKey,
        priority: 3,
        lastAt: 0,
        summary: `${prevKey} (resolved/removed)`,
      })
    }
  }

  if (diffs.length === 0) return null

  diffs.sort(
    (a, b) =>
      a.priority - b.priority || b.lastAt - a.lastAt || a.entryKey.localeCompare(b.entryKey),
  )

  const maxItems = Math.max(1, opts?.maxItems ?? STATE_DELTA_MAX_ITEMS)
  const maxBytes = Math.max(64, opts?.maxBytes ?? STATE_DELTA_MAX_BYTES)
  const header = '[Hub State Delta]'
  const pendingFooter = (n: number) =>
    `PENDING (+${n} more changes not yet synced; call sa_brief for full snapshot)`

  const included: DiffItem[] = []
  const includedLines: string[] = []
  for (let i = 0; i < diffs.length; i++) {
    if (included.length >= maxItems) break
    const d = diffs[i]!
    const line = `${d.op} ${d.summary}`
    const remainingAfter = diffs.length - (included.length + 1)
    const candidateLines = [
      header,
      ...includedLines,
      line,
      ...(remainingAfter > 0 ? [pendingFooter(remainingAfter)] : []),
    ]
    const candidateText = candidateLines.join('\n')
    if (Buffer.byteLength(candidateText, 'utf8') <= maxBytes) {
      included.push(d)
      includedLines.push(line)
      continue
    }
    if (included.length === 0) {
      const overhead = [
        header,
        ...(remainingAfter > 0 ? [pendingFooter(remainingAfter)] : []),
      ].join('\n')
      const avail = Math.max(0, maxBytes - Buffer.byteLength(overhead, 'utf8') - 1)
      included.push(d)
      includedLines.push(truncateUtf8Bytes(line, avail))
    }
    break
  }

  const pendingCount = diffs.length - included.length
  const rawText = [
    header,
    ...includedLines,
    ...(pendingCount > 0 ? [pendingFooter(pendingCount)] : []),
  ].join('\n')
  const text = truncateUtf8Bytes(rawText, maxBytes)
  const deliveredUpserts: StateBaselineEntry[] = []
  const deliveredDeletes: string[] = []
  for (const d of included) {
    if (d.op === '-') {
      deliveredDeletes.push(d.entryKey)
    } else if (d.fingerprint !== undefined) {
      deliveredUpserts.push({ entryKey: d.entryKey, fingerprint: d.fingerprint })
    }
  }
  const hash = createHash('sha1').update(text).digest('hex').slice(0, 12)
  return {
    sessionKey,
    preparedAt,
    hash,
    text,
    deliveredUpserts,
    deliveredDeletes,
    pendingCount,
    needsFullBrief: false,
  }
}

export function advanceDeliveryBaseline(
  c: Pick<Ctx, 'db' | 'now'>,
  delta: PreparedStateDelta,
): void {
  if (delta.deliveredUpserts.length === 0 && delta.deliveredDeletes.length === 0) return
  tx(c.db, () => {
    const at = Math.max(c.now(), getMaxDeliveryBaselineUpdatedAt(c.db, delta.sessionKey) + 1)
    upsertDeliveryBaselineEntries(
      c.db,
      delta.sessionKey,
      delta.deliveredUpserts,
      at,
      delta.preparedAt,
    )
    deleteDeliveryBaselineEntries(c.db, delta.sessionKey, delta.deliveredDeletes, delta.preparedAt)
  })
}

export function absorbDeliveryBaseline(
  c: Pick<Ctx, 'db' | 'now' | 'roles' | 'projects'>,
  sessionKey: string,
  entryKeys: readonly string[],
  opts?: { activeSnoozes?: ReadonlyMap<string, number>; initiator?: string },
): void {
  if (entryKeys.length === 0) return
  if (!hasDeliveryBaseline(c.db, sessionKey)) return
  const uniqueKeys = [...new Set(entryKeys.filter(Boolean))]
  if (uniqueKeys.length === 0) return
  const upserts: StateBaselineEntry[] = []
  const deletes: string[] = []
  for (const key of uniqueKeys) {
    const entry = resolveTargetedBriefEntry(c, key, opts)
    if (entry) {
      upserts.push({ entryKey: entry.entryKey, fingerprint: entry.fingerprint })
    } else {
      deletes.push(key)
    }
  }
  tx(c.db, () => {
    const at = Math.max(c.now(), getMaxDeliveryBaselineUpdatedAt(c.db, sessionKey) + 1)
    upsertDeliveryBaselineEntries(c.db, sessionKey, upserts, at)
    deleteDeliveryBaselineEntries(c.db, sessionKey, deletes)
  })
}

export function resetDeliveryBaseline(
  c: Pick<Ctx, 'db'>,
  sessionKey: string = MAIN_SESSION_BASELINE_KEY,
): void {
  tx(c.db, () => {
    clearDeliveryBaseline(c.db, sessionKey)
  })
}

export interface TicketDeltaEvent {
  seq: number
  at: number
  kind: string
  assignmentId?: string
  ref?: string
  data: Record<string, unknown>
}

export interface TicketDeltaReportSummary {
  reportId: number
  assignmentId: string
  status: string
  at: number
  summary: string
  chars: number
  truncated: boolean
}

export type TicketDeltaResult =
  | {
      ok: true
      ticketId: string
      phase: string
      ended: boolean
      archived: boolean
      sinceSeq: number
      nextCursor: number
      hasMore: boolean
      events: TicketDeltaEvent[]
      reports: TicketDeltaReportSummary[]
    }
  | { ok: false; error: string }

function parseReportSummary(raw: string): string {
  try {
    const parsed = JSON.parse(raw) as Report
    const body = parsed.deliverable?.body?.trim()
    const summary = parsed.summary?.trim()
    return body || summary || ''
  } catch {
    return ''
  }
}

export function readTicketDelta(
  c: Pick<Ctx, 'db' | 'now'>,
  args: { ticketId: string; sinceSeq?: number; limit?: number },
): TicketDeltaResult {
  const tRow = getTicketMeta(c.db, args.ticketId)
  if (!tRow) {
    return { ok: false, error: `ticket_not_found: ${args.ticketId}` }
  }

  const sinceSeq =
    typeof args.sinceSeq === 'number' && Number.isFinite(args.sinceSeq)
      ? Math.max(0, Math.floor(args.sinceSeq))
      : 0
  const limit =
    typeof args.limit === 'number' && Number.isFinite(args.limit)
      ? Math.min(50, Math.max(1, Math.floor(args.limit)))
      : 20

  const journalRows = listTicketJournalSince(c.db, args.ticketId, sinceSeq, limit + 1)

  const hasMore = journalRows.length > limit
  const sliced = journalRows.slice(0, limit)
  const nextCursor = sliced.length > 0 ? sliced[sliced.length - 1]!.seq : sinceSeq

  const referencedReportIds = new Set<number>()
  const events: TicketDeltaEvent[] = sliced.map((r) => {
    if (typeof r.data.reportId === 'number' && Number.isInteger(r.data.reportId)) {
      referencedReportIds.add(r.data.reportId)
    }
    return {
      seq: r.seq,
      at: r.at,
      kind: r.kind,
      ...(r.assignmentId ? { assignmentId: r.assignmentId } : {}),
      ...(r.ref ? { ref: r.ref } : {}),
      data: r.data,
    }
  })

  let reportRows: ReportSummaryRow[] = []
  if (referencedReportIds.size > 0) {
    const allTicketReports = listNonProgressReportsForTicket(c.db, args.ticketId)
    if (!hasMore) {
      const prevMaxId =
        sinceSeq > 0 ? (maxReferencedReportIdBeforeSeq(c.db, args.ticketId, sinceSeq) ?? 0) : 0
      reportRows = allTicketReports.filter((r) => referencedReportIds.has(r.id) || r.id > prevMaxId)
    } else {
      reportRows = allTicketReports.filter((r) => referencedReportIds.has(r.id))
    }
  } else if (sinceSeq === 0) {
    reportRows = listLatestNonProgressReportsForTicket(c.db, args.ticketId, 5)
  } else {
    const prevMaxId = maxReferencedReportIdBeforeSeq(c.db, args.ticketId, sinceSeq)
    if (prevMaxId !== undefined) {
      reportRows = listNonProgressReportsAfterId(c.db, args.ticketId, prevMaxId, limit)
    } else {
      const sinceAt = getJournalTimestampBySeq(c.db, sinceSeq) ?? 0
      const upperAt =
        hasMore && sliced.length > 0 ? sliced[sliced.length - 1]!.at : Number.MAX_SAFE_INTEGER
      reportRows = listNonProgressReportsInTimeWindow(c.db, args.ticketId, sinceAt, upperAt, limit)
    }
  }

  const reports: TicketDeltaReportSummary[] = reportRows.map((r) => {
    const raw = parseReportSummary(r.data)
    return {
      reportId: r.id,
      assignmentId: r.assignmentId,
      status: r.status,
      at: r.at,
      summary: raw.slice(0, DELTA_REPORT_SUMMARY_CHARS),
      chars: raw.length,
      truncated: raw.length > DELTA_REPORT_SUMMARY_CHARS,
    }
  })

  return {
    ok: true,
    ticketId: tRow.id,
    phase: phaseOf({ db: c.db, now: c.now }, tRow.id, tRow.ended, tRow.archived),
    ended: tRow.ended !== null,
    archived: tRow.archived !== null,
    sinceSeq,
    nextCursor,
    hasMore,
    events,
    reports,
  }
}
