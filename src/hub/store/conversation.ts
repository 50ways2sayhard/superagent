// GUI Source (§8, G7) + Main Session Conversation log: turns GUI `instruct` / `reply`
// actions into normal explicit Triggers and stores the unified main-session bubble stream
// (`person` / `role` / `router`) under `gui:main` in `cli_message`.
import type {
  ControlActionReceipt,
  ControlProposalCardPayload,
  ControlProposalStatus,
} from '../control/proposals.ts'
import type { UiActionLink } from '../control/ui-actions.ts'
import type { ImageAttachment } from '../shared/images.ts'
import type { HubChangeEvent } from '../engine/context.ts'
import { planStatusFromCode } from '../shared/plan-status.ts'
import { findProjectByRef } from '../../config/projects.ts'
import type { QuestionCardPayload } from '../orchestration/questions.ts'
import {
  listProposalActorsByIds,
  listProposalStatusSnapshotsByIds,
} from '../repos/control-proposals.ts'
import {
  attachConversationTicketId,
  conversationRowInScope,
  conversationToFilter,
  findLatestPersonConversationForTrigger,
  getConversationRowById,
  getConversationRowsByIds,
  hasPersonConversationOutsideScope,
  insertConversationEntry,
  queryConversationOwnerScanBatch,
  queryConversationPageRows,
  type ConversationOwnerScanRow,
  type ConversationPageRow,
} from '../repos/conversations.ts'
import { getState, getStatesByKeys } from '../repos/kv.ts'
import {
  findPlanIdByPlanningTicket,
  getPlanSlug,
  getPlanStepSummary,
  listPlanCardHydrationSnapshotsByIds,
  listPlanInitiatorsByIds,
  listPlanSlugsByIds,
  listPlanStepSummariesByIds,
} from '../repos/plans.ts'
import { listQuestionInitiatorsByIds, listQuestionsByIds } from '../repos/questions.ts'
import { listActiveSnoozeMap } from '../repos/snooze.ts'
import { actorTextPairKey, type ActorTextPair } from '../repos/sql.ts'
import {
  getTicketCardSnapshot,
  getTicketMandateRaw,
  getTicketPlanId,
  listLatestTicketIdsByInputAuthorTextPairs,
  listPlanExecutionTicketCountsByPlans,
  listTicketCardSnapshotsByIds,
  listTicketIdsByInputTriggers,
  listTicketInitiatorsByIds,
  listTicketInputTriggerIds,
} from '../repos/tickets.ts'
import {
  listLatestTicketIdsByDecisionActorTextPairs,
  listLatestTicketIdsByTriggerDecisions,
  listTriggerActorLoginsByIds,
} from '../repos/triggers.ts'
import type { ProjectConfig } from '../../config/defaults.ts'
import type { Db } from './db.ts'

export { conversationToFilter }

export function planConversationScope(planId: number): string {
  return `plan:${planId}`
}

export interface PlanCardPayload {
  planId: number
  slug: string
  title: string
  summary: string
  status: string
  version: number
  stepCount: number
  roles: string[]
  projectId?: string
  project?: string
  reapprovalReason?: string
  deleted?: boolean
  /** What the card said when it was written; `status`/`version`/`stepCount` above are re-hydrated live. */
  emitted?: { status: string; version: number; stepCount: number }
}

export interface PlanChangeReceiptPayload {
  planId: number
  slug: string
  version: number
  changeSummary: string
  updatedFields: string[]
  stepsChanged?: string[]
  reapprovalRequired?: boolean
}

export interface TaskCardPayload {
  ticketId: string
  title: string
  role?: string
  phase: string
  event: 'dispatched' | 'ready' | 'waiting' | 'blocked' | 'failed' | 'handback'
  planId?: number
  planSlug?: string
  stepKey?: string
  project?: string
  summary: string
  links?: string[]
  needsPerson?: boolean
  hasFullReport?: boolean
}

export interface PlanNoticePayload {
  planId: number
  slug: string
  title: string
  status: string
  noticeKind: 'pending_acceptance' | 'attention' | 'milestone' | 'info' | 'reapproval_required'
  summary: string
  completedTaskCount: number
  totalTaskCount: number
  projectId?: string
  project?: string
  ticketId?: string
  needsPerson?: boolean
  reapprovalReason?: string
  deleted?: boolean
  /** What the notice said when it was written; `status` and the counts above are re-hydrated live. */
  emitted?: { status: string; completedTaskCount: number; totalTaskCount: number }
}

export type ConversationOrigin = 'direct' | 'child_report' | 'forwarded' | 'system'

export interface ConversationOriginMeta {
  /** Who originally produced this message before it entered this channel. */
  sourceKind?: 'role' | 'worker' | 'plan' | 'router' | 'system'
  ticketId?: string
  stepKey?: string
  stepTitle?: string
  planId?: number
  planSlug?: string
  role?: string
  reportId?: number
  noticeId?: string
  /** The person message this reply answers, resolved by the Hub from the ticket's inputs. */
  answersTo?: ConversationReplyRef
  /** Single-line plain summary (<= 120 chars) for collapsed 1-line receipts. */
  summary?: string
}

/** A quoted reference to another conversation entry, as it travels to clients. */
export interface ConversationReplyRef {
  id: number
  author: string
  preview: string
}

export interface ConversationEntry {
  speaker: 'person' | 'role' | 'router'
  author: string
  text: string
  /** Explicit provenance tier distinguishing direct channel owner speech from child reports, forwarded cards, and system strips. */
  origin?: ConversationOrigin
  /** Structured source metadata accompanying non-direct origins. */
  originMeta?: ConversationOriginMeta
  triggerId?: string
  /** Originating trigger's source name (`gui` / `cli` / `github` / …). */
  source?: string
  role?: string
  ticketId?: string
  planId?: number
  replyToId?: number
  replyTo?: ConversationReplyRef
  to?: string
  status?: string
  verdict?: string
  /** Optional interactive plan card metadata rendered in the main session stream. */
  planCard?: PlanCardPayload
  /** Optional compact change receipt emitted into plan:<id> when a plan is updated during execution. */
  planChangeReceipt?: PlanChangeReceiptPayload
  /** Optional compact task entry & summary card rendered in the main session stream. */
  taskCard?: TaskCardPayload
  /** Optional list of compact task cards when Router aggregates multiple completions in one digest. */
  taskCards?: TaskCardPayload[]
  /** Optional compact plan milestone summary notice rendered in the main session stream. */
  planNotice?: PlanNoticePayload
  /** Optional interactive control-plane proposal card rendered in the main session stream. */
  proposalCard?: ControlProposalCardPayload
  /** Additional proposal cards when a single turn produces multiple proposals. */
  proposalCards?: ControlProposalCardPayload[]
  /** Optional interactive structured user-question card rendered in main or plan stream. */
  questionCard?: QuestionCardPayload
  /** Compact receipts for L1/applied conversational control actions. */
  actionReceipts?: ControlActionReceipt[]
  /** Optional clickable workspace UI action chips persisted alongside the message. */
  uiLinks?: UiActionLink[]
  /** Pasted images, base64 in the entry so any client can render them from conversation items. */
  images?: ImageAttachment[]
}

export interface ConversationItem extends ConversationEntry {
  id: number
  at: number
  /** Populated when images payload is excluded at the query layer (e.g. transcript export). */
  imageCount?: number
}

const SHORT_INLINE_MAX_CHARS = 200
const SHORT_INLINE_MAX_LINES = 4
const SUMMARY_MAX_CHARS = 280
const MAX_CARD_LINKS = 3

const GENERIC_SUMMARY_LABEL_RE =
  /^(?:一句话结论|核心结论|最终结论|结论|摘要|总结|概述|要点|TL;?DR|Summary|Conclusion)[:：]?$/i

/**
 * Produces a clean single-line plain summary (for collapsed 1-line child-report receipts),
 * stripping markdown headings, tables, code fences, list markers, and generic labels.
 */
export function oneLineReceiptSummary(raw: string, maxChars = 110): string {
  const normalized = String(raw ?? '')
    .replace(/\r\n?/g, '\n')
    .trim()
  if (!normalized) return ''
  const fragments: string[] = []
  let inFence = false
  for (const rawLine of normalized.split('\n')) {
    const line = rawLine.trim()
    if (line.startsWith('```')) {
      inFence = !inFence
      continue
    }
    if (inFence || !line) continue
    if (/^[-=_*]{3,}$/.test(line)) continue
    if (/^\|.*\|$/.test(line) || /^\|?[\s:-]+(?:\|[\s:-]+)+\|?$/.test(line)) continue
    const cleaned = line
      .replace(/^#{1,6}\s+/, '')
      .replace(/^>\s*/, '')
      .replace(/^(?:[-*+]\s+|\d+[.)]\s+)/, '')
      .replace(/\*\*(.+?)\*\*/g, '$1')
      .replace(/`([^`]+)`/g, '$1')
      .replace(/\s+/g, ' ')
      .trim()
    if (!cleaned) continue
    if (GENERIC_SUMMARY_LABEL_RE.test(cleaned)) continue
    fragments.push(cleaned)
    if (fragments.length >= 2) break
  }
  const joined = (fragments.length ? fragments.join(' · ') : normalized.replace(/\s+/g, ' ')).trim()
  if (joined.length <= maxChars) return joined
  return `${joined.slice(0, Math.max(1, maxChars - 1)).trimEnd()}…`
}

export function summarizeForMainCard(
  rawText: string,
  opts?: { title?: string; links?: string[] },
): { summary: string; hasFullReport: boolean; links: string[] } {
  const normalized = String(rawText ?? '')
    .replace(/\r\n?/g, '\n')
    .trim()
  const links = [
    ...new Set((opts?.links ?? []).map((l) => String(l ?? '').trim()).filter((l) => l.length > 0)),
  ].slice(0, MAX_CARD_LINKS)
  const title = opts?.title?.trim() ?? ''

  if (!normalized) {
    return { summary: title, hasFullReport: false, links }
  }

  const nonEmptyLines = normalized
    .split('\n')
    .map((l) => l.trim())
    .filter((l) => l.length > 0)
  const hasFencedCode = normalized.includes('```')
  const hasMarkdownHeading = nonEmptyLines.some((l) => /^#{1,6}\s+/.test(l))
  const isShortInline =
    !hasFencedCode &&
    !hasMarkdownHeading &&
    normalized.length <= SHORT_INLINE_MAX_CHARS &&
    nonEmptyLines.length <= SHORT_INLINE_MAX_LINES

  if (isShortInline) {
    return { summary: normalized, hasFullReport: false, links }
  }

  // Strip fenced code blocks and Markdown table rows/separators before extracting prose highlights.
  const withoutCode = normalized.replace(/```[\s\S]*?```/g, ' ').replace(/```[\s\S]*$/g, ' ')
  const isTableSeparator = (line: string): boolean =>
    /^\s*\|?[\s:-]+(?:\|[\s:-]+)+\|?\s*$/.test(line)
  const isTableRow = (line: string): boolean => /^\s*\|.*\|\s*$/.test(line)
  const isGenericHeadingLabel = (line: string): boolean =>
    /^(?:一句话结论|核心结论|最终结论|结论|摘要|总结|概述|要点|TL;?DR|Summary|Conclusion)[:：]?$/i.test(
      line,
    )
  const rawNonTableLines = withoutCode
    .split('\n')
    .map((line) => line.trim())
    .filter((line) => line.length > 0 && !isTableSeparator(line) && !isTableRow(line))

  const cleanLines = rawNonTableLines
    .map((line) =>
      line
        .replace(/^#{1,6}\s+/, '')
        .replace(/^>\s?/, '')
        .replace(/^[-*+]\s+/, '• ')
        .replace(/\s+/g, ' ')
        .trim(),
    )
    .filter((line) => line.length > 0 && !/^[-=_*]{3,}$/.test(line) && !isGenericHeadingLabel(line))

  const picked: string[] = []
  let totalLen = 0
  if (title && !cleanLines[0]?.includes(title)) {
    picked.push(title)
    totalLen += title.length
  }
  for (const line of cleanLines) {
    if (picked.length >= 3 || totalLen >= SUMMARY_MAX_CHARS) break
    if (picked.length > 0 && picked[picked.length - 1] === line) continue
    picked.push(line)
    totalLen += line.length + 1
  }

  let summary = picked.join('\n').trim()
  if (!summary) {
    summary = hasFencedCode ? '[包含代码片段，点击查看完整结果]' : normalized
  }
  if (summary.length > SUMMARY_MAX_CHARS) {
    summary = `${summary.slice(0, SUMMARY_MAX_CHARS - 1).trimEnd()}…`
  }
  const hasFullReport = summary !== normalized
  return { summary, hasFullReport, links }
}

export function buildTaskCard(
  db: Db,
  ticketId: string,
  opts: {
    event: TaskCardPayload['event']
    role?: string
    rawText: string
    deliverableTitle?: string
    links?: string[]
    needsPerson?: boolean
    phaseHint?: string
    projects?: ProjectConfig[]
    summaryOverride?: string
  },
): TaskCardPayload {
  const row = getTicketCardSnapshot(db, ticketId)
  const titled = getState(db, `ticket_title:${ticketId}`)
  let placement:
    | {
        role?: string
        projectId?: string
        project?: string
        scope?: string
        planId?: number
        planStepId?: number
      }
    | undefined
  if (row?.placement) {
    try {
      placement = JSON.parse(row.placement)
    } catch {
      placement = undefined
    }
  }
  const planId = typeof row?.planId === 'number' ? row.planId : placement?.planId
  const planStepId = typeof row?.planStepId === 'number' ? row.planStepId : placement?.planStepId
  const planSlug = typeof planId === 'number' ? getPlanSlug(db, planId) : undefined
  const stepRow = typeof planStepId === 'number' ? getPlanStepSummary(db, planStepId) : undefined
  const matchedProj = opts.projects?.length
    ? findProjectByRef(opts.projects, {
        id: placement?.projectId,
        name: placement?.project ?? placement?.scope,
      })
    : undefined
  const project = matchedProj?.name ?? placement?.project ?? placement?.scope
  const role = opts.role ?? placement?.role
  const title = titled?.trim() || stepRow?.title?.trim() || row?.shortName || ticketId
  const phase =
    opts.phaseHint ??
    row?.phase ??
    (row?.archived
      ? 'archived'
      : row?.ended
        ? 'ended'
        : opts.needsPerson
          ? 'person/review'
          : 'working')
  const needsPerson = opts.needsPerson ?? phase.startsWith('person/')
  const orig = summarizeForMainCard(opts.rawText, {
    title: opts.deliverableTitle,
    links: opts.links,
  })
  const override = opts.summaryOverride?.trim()
  const summary = override
    ? summarizeForMainCard(override, { links: opts.links }).summary
    : orig.summary
  const hasFullReport = override
    ? orig.hasFullReport || summary !== opts.rawText.trim()
    : orig.hasFullReport
  const links = orig.links
  return {
    ticketId,
    title,
    ...(role ? { role } : {}),
    phase,
    event: opts.event,
    ...(typeof planId === 'number' ? { planId } : {}),
    ...(planSlug ? { planSlug } : {}),
    ...(stepRow?.stepKey ? { stepKey: stepRow.stepKey } : {}),
    ...(project ? { project } : {}),
    summary,
    ...(links.length > 0 ? { links } : {}),
    ...(needsPerson ? { needsPerson: true } : {}),
    hasFullReport,
  }
}

export function appendConversation(
  db: Db,
  now: () => number,
  entry: ConversationEntry,
  notifyChange?: (ev: HubChangeEvent) => void,
): number | undefined {
  if (
    !entry.text.trim() &&
    !entry.images?.length &&
    !entry.planCard &&
    !entry.planChangeReceipt &&
    !entry.taskCard &&
    !entry.taskCards?.length &&
    !entry.planNotice &&
    !entry.proposalCard &&
    !entry.proposalCards?.length &&
    !entry.questionCard &&
    !entry.actionReceipts?.length
  ) {
    return undefined
  }
  const insertedId = insertConversationEntry(db, entry, now())
  if (notifyChange) {
    const to = entry.to?.trim() || 'main'
    let planId: number | undefined
    if (to.startsWith('plan:')) {
      const parsedId = Number(to.slice(5))
      if (Number.isInteger(parsedId) && parsedId > 0) planId = parsedId
    } else {
      planId =
        entry.planId ??
        entry.planNotice?.planId ??
        entry.planCard?.planId ??
        entry.planChangeReceipt?.planId ??
        entry.taskCard?.planId
    }
    notifyChange({
      kind: 'conversation',
      to,
      ...(entry.ticketId ? { ticketId: entry.ticketId } : {}),
      ...(typeof planId === 'number' ? { planId } : {}),
    })
  }
  return insertedId
}

// Images copied into a conversation entry keep the base64 data for rendering but never the
// hub-host file path (that one is only for workers, in trigger meta).
export function conversationImages(
  images: ImageAttachment[] | undefined,
): ImageAttachment[] | undefined {
  if (!images?.length) return undefined
  return images.map(({ data, mimeType, bytes }) => ({ data, mimeType, bytes }))
}

export function planIdForTicket(db: Db, ticketId: string): number | undefined {
  const tPlanId = getTicketPlanId(db, ticketId)
  if (typeof tPlanId === 'number' && tPlanId > 0) return tPlanId
  return findPlanIdByPlanningTicket(db, ticketId)
}

export function attachPersonTicketId(
  db: Db,
  triggerId: string,
  ticketId: string,
  notifyChange?: (ev: HubChangeEvent) => void,
) {
  attachConversationTicketId(db, triggerId, ticketId)
  if (!notifyChange) return
  const planId = planIdForTicket(db, ticketId)
  if (planId === undefined) return
  const targetScope = planConversationScope(planId)
  if (hasPersonConversationOutsideScope(db, triggerId, targetScope)) {
    notifyChange({
      kind: 'conversation',
      to: targetScope,
      planId,
      ticketId,
    })
  }
}

export interface ConversationPageOptions {
  after?: number
  before?: number
  limit?: number
  to?: string
  ownerLogin?: string
  projects?: ProjectConfig[]
  now?: number
  /** Exclude base64 `images` payloads in SQLite and return only `imageCount`. */
  excludeImages?: boolean
}

export interface ConversationPage {
  items: ConversationItem[]
  hasMore: boolean
  remainingOlder: number
}

const MAX_CONVERSATION_LIMIT = 500

function hydrateConversationRows(
  db: Db,
  rows: ConversationPageRow[],
  projects?: ProjectConfig[],
  now = Date.now(),
): ConversationItem[] {
  if (rows.length === 0) return []

  // Pass 1: parse each row once and collect all unique entity IDs for batched loading.
  const parsedRows: { id: number; at: number; parsed: ConversationEntry; imageCount?: number }[] =
    []
  const personTriggerIds = new Set<string>()
  const personActorTextPairs = new Map<string, ActorTextPair>()
  const ticketIds = new Set<string>()
  const titleTicketIds = new Set<string>()
  const planSnapshotIds = new Set<number>()
  const planNoticeIds = new Set<number>()
  const proposalIds = new Set<string>()
  const questionIds = new Set<string>()

  const forEachTaskCard = (entry: ConversationEntry, fn: (card: TaskCardPayload) => void) => {
    if (entry.taskCard?.ticketId) fn(entry.taskCard)
    if (Array.isArray(entry.taskCards)) {
      for (const card of entry.taskCards) {
        if (card?.ticketId) fn(card)
      }
    }
  }
  const isUnoriginedPlanRoleReport = (
    entry: ConversationEntry,
  ): entry is ConversationEntry & { ticketId: string } =>
    Boolean(
      !entry.origin && entry.to?.startsWith('plan:') && entry.speaker === 'role' && entry.ticketId,
    )

  for (const r of rows) {
    const parsed = JSON.parse(r.body) as ConversationEntry
    parsedRows.push({
      id: r.id,
      at: r.at,
      parsed,
      ...(typeof r.imageCount === 'number' && r.imageCount > 0 ? { imageCount: r.imageCount } : {}),
    })

    if (parsed.speaker === 'person' && !parsed.ticketId) {
      if (parsed.triggerId) {
        personTriggerIds.add(parsed.triggerId)
      } else if (typeof parsed.author === 'string' && typeof parsed.text === 'string') {
        const pairKey = actorTextPairKey(parsed.author, parsed.text)
        if (!personActorTextPairs.has(pairKey)) {
          personActorTextPairs.set(pairKey, { author: parsed.author, text: parsed.text })
        }
      }
    }
    if (
      parsed.planCard &&
      typeof parsed.planCard.planId === 'number' &&
      parsed.planCard.planId > 0
    ) {
      planSnapshotIds.add(parsed.planCard.planId)
    }
    forEachTaskCard(parsed, (card) => {
      ticketIds.add(card.ticketId)
      titleTicketIds.add(card.ticketId)
    })
    if (
      parsed.planNotice &&
      typeof parsed.planNotice.planId === 'number' &&
      parsed.planNotice.planId > 0
    ) {
      planSnapshotIds.add(parsed.planNotice.planId)
      planNoticeIds.add(parsed.planNotice.planId)
    }
    if (parsed.proposalCard?.proposalId) {
      proposalIds.add(parsed.proposalCard.proposalId)
    }
    if (Array.isArray(parsed.proposalCards) && parsed.proposalCards.length > 0) {
      for (const card of parsed.proposalCards) {
        if (card?.proposalId) proposalIds.add(card.proposalId)
      }
    }
    if (parsed.questionCard?.questionId) {
      questionIds.add(parsed.questionCard.questionId)
    }
    if (isUnoriginedPlanRoleReport(parsed)) {
      ticketIds.add(parsed.ticketId)
    }
  }

  // Batch load primary entities.
  const triggerDecisionTickets =
    personTriggerIds.size > 0
      ? listLatestTicketIdsByTriggerDecisions(db, [...personTriggerIds])
      : new Map<string, string>()
  const unresolvedTriggerIds: string[] = []
  for (const tid of personTriggerIds) {
    if (!triggerDecisionTickets.has(tid)) unresolvedTriggerIds.push(tid)
  }
  const triggerInputTickets =
    unresolvedTriggerIds.length > 0
      ? listTicketIdsByInputTriggers(db, unresolvedTriggerIds)
      : new Map<string, string>()

  const actorTextDecisionTickets =
    personActorTextPairs.size > 0
      ? listLatestTicketIdsByDecisionActorTextPairs(db, [...personActorTextPairs.values()])
      : new Map<string, string>()
  const unresolvedActorTextPairs: ActorTextPair[] = []
  for (const [key, pair] of personActorTextPairs) {
    if (!actorTextDecisionTickets.has(key)) unresolvedActorTextPairs.push(pair)
  }
  const actorTextInputTickets =
    unresolvedActorTextPairs.length > 0
      ? listLatestTicketIdsByInputAuthorTextPairs(db, unresolvedActorTextPairs)
      : new Map<string, string>()

  const ticketSnapshots =
    ticketIds.size > 0 ? listTicketCardSnapshotsByIds(db, [...ticketIds]) : new Map()
  const ticketTitleStates =
    titleTicketIds.size > 0
      ? getStatesByKeys(
          db,
          [...titleTicketIds].map((id) => `ticket_title:${id}`),
        )
      : new Map<string, string>()

  const planSnapshots =
    planSnapshotIds.size > 0
      ? listPlanCardHydrationSnapshotsByIds(db, [...planSnapshotIds])
      : new Map()
  const existingPlanNoticeIds: number[] = []
  for (const pid of planNoticeIds) {
    if (planSnapshots.has(pid)) existingPlanNoticeIds.push(pid)
  }
  const planExecutionCounts =
    existingPlanNoticeIds.length > 0
      ? listPlanExecutionTicketCountsByPlans(db, existingPlanNoticeIds)
      : new Map()

  // Collect secondary plan slugs and plan step IDs derived from loaded ticket snapshots.
  const missingPlanSlugIds = new Set<number>()
  const planStepIds = new Set<number>()
  const notePlanSlugId = (planId: number | null | undefined) => {
    if (typeof planId === 'number' && planId > 0 && !planSnapshots.has(planId)) {
      missingPlanSlugIds.add(planId)
    }
  }
  for (const { parsed } of parsedRows) {
    forEachTaskCard(parsed, (card) => {
      const liveTicket = ticketSnapshots.get(card.ticketId)
      if (liveTicket) notePlanSlugId(liveTicket.planId ?? card.planId)
    })
    if (isUnoriginedPlanRoleReport(parsed)) {
      const liveTicket = ticketSnapshots.get(parsed.ticketId)
      if (typeof liveTicket?.planStepId === 'number') {
        planStepIds.add(liveTicket.planStepId)
      }
      notePlanSlugId(liveTicket?.planId ?? parsed.planId)
    }
  }

  const planSlugs =
    missingPlanSlugIds.size > 0
      ? listPlanSlugsByIds(db, [...missingPlanSlugIds])
      : new Map<number, string>()
  const planStepSummaries =
    planStepIds.size > 0 ? listPlanStepSummariesByIds(db, [...planStepIds]) : new Map()
  const proposalSnapshots =
    proposalIds.size > 0 ? listProposalStatusSnapshotsByIds(db, [...proposalIds]) : new Map()
  const questionSnapshots =
    questionIds.size > 0 ? listQuestionsByIds(db, [...questionIds]) : new Map()
  const activeSnoozes =
    questionIds.size > 0 ? listActiveSnoozeMap(db, now) : new Map<string, number>()

  const resolvePlanSlug = (planId: number): string | undefined =>
    planSnapshots.get(planId)?.slug ?? planSlugs.get(planId)

  const hydrateTaskCard = (card: TaskCardPayload): TaskCardPayload => {
    if (!card?.ticketId) return card
    const liveTicket = ticketSnapshots.get(card.ticketId)
    if (!liveTicket) return card
    const liveTitle = ticketTitleStates.get(`ticket_title:${card.ticketId}`)
    let placement:
      | { role?: string; projectId?: string; project?: string; scope?: string }
      | undefined
    if (liveTicket.placement) {
      try {
        placement = JSON.parse(liveTicket.placement)
      } catch {
        placement = undefined
      }
    }
    const matchedProj = projects?.length
      ? findProjectByRef(projects, {
          id: placement?.projectId,
          name: placement?.project ?? placement?.scope,
        })
      : undefined
    const effectiveProject =
      matchedProj?.name ?? placement?.project ?? placement?.scope ?? card.project
    const effectivePhase =
      liveTicket.phase ??
      (liveTicket.archived ? 'archived' : liveTicket.ended ? 'ended' : card.phase)
    const effectivePlanId = liveTicket.planId ?? card.planId
    const livePlanSlug =
      typeof effectivePlanId === 'number'
        ? (resolvePlanSlug(effectivePlanId) ?? card.planSlug)
        : card.planSlug
    return {
      ...card,
      title: liveTitle?.trim() || card.title || liveTicket.shortName,
      ...((placement?.role ?? card.role) ? { role: placement?.role ?? card.role } : {}),
      phase: effectivePhase,
      ...(typeof effectivePlanId === 'number' ? { planId: effectivePlanId } : {}),
      ...(livePlanSlug ? { planSlug: livePlanSlug } : {}),
      ...(effectiveProject ? { project: effectiveProject } : {}),
      needsPerson: effectivePhase.startsWith('person/'),
    }
  }

  const hydrateProposalCard = (card: ControlProposalCardPayload): ControlProposalCardPayload => {
    if (!card?.proposalId) return card
    const live = proposalSnapshots.get(card.proposalId)
    if (!live) return card
    const effectiveStatus = (
      live.status === 'pending' && now >= live.expiresAt ? 'expired' : live.status
    ) as ControlProposalStatus
    return {
      ...card,
      status: effectiveStatus,
      expiresAt: live.expiresAt,
      ...(live.resolvedAt !== null ? { resolvedAt: live.resolvedAt } : {}),
      ...(live.resolvedBy ? { resolvedBy: live.resolvedBy } : {}),
    }
  }

  const hydrateQuestionCard = (card: QuestionCardPayload): QuestionCardPayload => {
    if (!card?.questionId) return card
    const live = questionSnapshots.get(card.questionId)
    if (!live) return card
    const { snoozedUntil: _staleSnooze, ...baseCard } = card
    const snoozedUntil =
      live.status === 'pending' ? activeSnoozes.get(`question:${card.questionId}`) : undefined
    return {
      ...baseCard,
      status: live.status,
      ...(live.context ? { context: live.context } : {}),
      ...(live.relatedTicketIds?.length ? { relatedTicketIds: live.relatedTicketIds } : {}),
      ...(live.answers ? { answers: live.answers } : {}),
      ...(live.answeredBy ? { answeredBy: live.answeredBy } : {}),
      ...(live.answeredAt !== undefined ? { answeredAt: live.answeredAt } : {}),
      ...(live.declineReason ? { declineReason: live.declineReason } : {}),
      ...(typeof snoozedUntil === 'number' ? { snoozedUntil } : {}),
    }
  }

  // Pass 2: assemble hydrated ConversationItems from in-memory batch maps.
  return parsedRows.map(({ id, at, parsed, imageCount }) => {
    if (parsed.speaker === 'person' && !parsed.ticketId) {
      let resolved: string | undefined
      if (parsed.triggerId) {
        resolved =
          triggerDecisionTickets.get(parsed.triggerId) ?? triggerInputTickets.get(parsed.triggerId)
      } else if (typeof parsed.author === 'string' && typeof parsed.text === 'string') {
        const pairKey = actorTextPairKey(parsed.author, parsed.text)
        resolved = actorTextDecisionTickets.get(pairKey) ?? actorTextInputTickets.get(pairKey)
      }
      if (resolved) parsed.ticketId = resolved
    }
    if (
      parsed.planCard &&
      typeof parsed.planCard.planId === 'number' &&
      parsed.planCard.planId > 0
    ) {
      const live = planSnapshots.get(parsed.planCard.planId)
      if (live) {
        const matchedProj = projects?.length
          ? findProjectByRef(projects, { id: live.projectId, name: live.projectName })
          : undefined
        const effectiveProjectId = matchedProj?.id ?? live.projectId ?? undefined
        const effectiveProjectName = matchedProj?.name ?? live.projectName ?? undefined
        const nextCard: PlanCardPayload = {
          planId: parsed.planCard.planId,
          slug: live.slug,
          title: live.title,
          summary: live.summary,
          status: planStatusFromCode(live.statusCode),
          version: live.version,
          stepCount: live.stepCount,
          roles: parsed.planCard.roles,
          emitted: {
            status: parsed.planCard.status,
            version: parsed.planCard.version,
            stepCount: parsed.planCard.stepCount,
          },
          ...(effectiveProjectId ? { projectId: effectiveProjectId } : {}),
          ...(effectiveProjectName ? { project: effectiveProjectName } : {}),
          ...(live.pendingReapprovalReason
            ? { reapprovalReason: live.pendingReapprovalReason }
            : {}),
        }
        parsed.planCard = nextCard
      } else {
        parsed.planCard = {
          ...parsed.planCard,
          deleted: true,
        }
      }
    }
    if (parsed.taskCard && parsed.taskCard.ticketId) {
      parsed.taskCard = hydrateTaskCard(parsed.taskCard)
    }
    if (Array.isArray(parsed.taskCards) && parsed.taskCards.length > 0) {
      parsed.taskCards = parsed.taskCards.map(hydrateTaskCard)
    }
    if (
      parsed.planNotice &&
      typeof parsed.planNotice.planId === 'number' &&
      parsed.planNotice.planId > 0
    ) {
      const live = planSnapshots.get(parsed.planNotice.planId)
      if (live) {
        const counts = planExecutionCounts.get(parsed.planNotice.planId) ?? {
          total: 0,
          completed: 0,
        }
        const matchedProj = projects?.length
          ? findProjectByRef(projects, { id: live.projectId, name: live.projectName })
          : undefined
        const effectiveProjectId = matchedProj?.id ?? live.projectId ?? undefined
        const effectiveProjectName = matchedProj?.name ?? live.projectName ?? undefined
        parsed.planNotice = {
          ...parsed.planNotice,
          slug: live.slug,
          title: live.title,
          status: planStatusFromCode(live.statusCode),
          completedTaskCount: Number(counts.completed ?? parsed.planNotice.completedTaskCount),
          totalTaskCount: Number(counts.total ?? parsed.planNotice.totalTaskCount),
          emitted: {
            status: parsed.planNotice.status,
            completedTaskCount: parsed.planNotice.completedTaskCount,
            totalTaskCount: parsed.planNotice.totalTaskCount,
          },
          ...(effectiveProjectId ? { projectId: effectiveProjectId } : {}),
          ...(effectiveProjectName ? { project: effectiveProjectName } : {}),
        }
      } else {
        parsed.planNotice = {
          ...parsed.planNotice,
          deleted: true,
        }
      }
    }
    if (parsed.proposalCard) {
      parsed.proposalCard = hydrateProposalCard(parsed.proposalCard)
    }
    if (Array.isArray(parsed.proposalCards) && parsed.proposalCards.length > 0) {
      parsed.proposalCards = parsed.proposalCards.map(hydrateProposalCard)
    }
    if (parsed.questionCard) {
      parsed.questionCard = hydrateQuestionCard(parsed.questionCard)
    }
    if (!parsed.origin) {
      if (parsed.speaker === 'person') {
        parsed.origin = 'direct'
      } else if (parsed.planChangeReceipt) {
        parsed.origin = 'system'
        parsed.originMeta = {
          sourceKind: 'system',
          planId: parsed.planChangeReceipt.planId,
          planSlug: parsed.planChangeReceipt.slug,
        }
      } else if (isUnoriginedPlanRoleReport(parsed)) {
        const liveTicket = ticketSnapshots.get(parsed.ticketId)
        const stepRow =
          typeof liveTicket?.planStepId === 'number'
            ? planStepSummaries.get(liveTicket.planStepId)
            : undefined
        const resolvedPlanId = liveTicket?.planId ?? parsed.planId
        const resolvedSlug =
          typeof resolvedPlanId === 'number' ? resolvePlanSlug(resolvedPlanId) : undefined
        parsed.origin = 'child_report'
        parsed.originMeta = {
          sourceKind: 'role',
          ticketId: parsed.ticketId,
          ...(typeof resolvedPlanId === 'number' ? { planId: resolvedPlanId } : {}),
          ...(resolvedSlug ? { planSlug: resolvedSlug } : {}),
          ...(stepRow?.stepKey ? { stepKey: stepRow.stepKey } : {}),
          ...(stepRow?.title ? { stepTitle: stepRow.title } : {}),
          ...(parsed.role ? { role: parsed.role } : {}),
          summary: oneLineReceiptSummary(parsed.text),
        }
      } else if (parsed.planNotice) {
        parsed.origin = 'forwarded'
        parsed.originMeta = {
          sourceKind: 'plan',
          planId: parsed.planNotice.planId,
          planSlug: parsed.planNotice.slug,
          ...(parsed.role ? { role: parsed.role } : {}),
          ...(parsed.ticketId ? { ticketId: parsed.ticketId } : {}),
        }
      } else if (parsed.planCard) {
        parsed.origin = 'forwarded'
        parsed.originMeta = {
          sourceKind: 'plan',
          planId: parsed.planCard.planId,
          planSlug: parsed.planCard.slug,
          ...(parsed.role ? { role: parsed.role } : {}),
          ...(parsed.ticketId ? { ticketId: parsed.ticketId } : {}),
        }
      } else if (parsed.questionCard) {
        const qc = parsed.questionCard
        if (qc.callerKind === 'router') {
          parsed.origin = 'direct'
        } else {
          parsed.origin = 'forwarded'
          parsed.originMeta = {
            sourceKind: qc.callerKind === 'plan' ? 'plan' : 'role',
            ...(qc.ticketId ? { ticketId: qc.ticketId } : {}),
            ...(typeof qc.planId === 'number' ? { planId: qc.planId } : {}),
            ...(qc.planSlug ? { planSlug: qc.planSlug } : {}),
            ...(qc.role ? { role: qc.role } : {}),
          }
        }
      } else if (
        parsed.taskCard ||
        (Array.isArray(parsed.taskCards) && parsed.taskCards.length > 0)
      ) {
        const multi = Array.isArray(parsed.taskCards) && parsed.taskCards.length > 1
        const primaryCard = parsed.taskCard ?? parsed.taskCards?.[0]
        const resolvedRole = parsed.role ?? primaryCard?.role
        const resolvedTicketId = parsed.ticketId ?? primaryCard?.ticketId
        parsed.origin = 'forwarded'
        parsed.originMeta = {
          sourceKind: multi ? 'router' : resolvedRole ? 'role' : 'worker',
          ...(resolvedTicketId ? { ticketId: resolvedTicketId } : {}),
          ...(typeof primaryCard?.planId === 'number' ? { planId: primaryCard.planId } : {}),
          ...(primaryCard?.planSlug ? { planSlug: primaryCard.planSlug } : {}),
          ...(primaryCard?.stepKey ? { stepKey: primaryCard.stepKey } : {}),
          ...(resolvedRole ? { role: resolvedRole } : {}),
        }
      } else if (
        parsed.speaker === 'router' &&
        (parsed.status === 'failed' || parsed.status === 'blocked' || parsed.status === 'dropped')
      ) {
        parsed.origin = 'system'
        parsed.originMeta = {
          sourceKind: 'system',
          ...(parsed.ticketId ? { ticketId: parsed.ticketId } : {}),
          ...(typeof parsed.planId === 'number' ? { planId: parsed.planId } : {}),
        }
      } else {
        parsed.origin = 'direct'
      }
    }
    if (parsed.origin === 'child_report' && !parsed.originMeta?.summary) {
      parsed.originMeta = {
        ...parsed.originMeta,
        summary: oneLineReceiptSummary(parsed.text),
      }
    }
    return {
      id,
      ...parsed,
      at,
      ...(typeof imageCount === 'number' && imageCount > 0 ? { imageCount } : {}),
    }
  })
}

function parsePlanTargetId(to: string | null | undefined): number | undefined {
  if (!to) return undefined
  const m = /^plan:(\d+)$/.exec(to.trim())
  if (!m) return undefined
  const id = Number(m[1])
  return Number.isInteger(id) && id > 0 ? id : undefined
}

function parseJsonField<T>(raw: string | null): T | undefined {
  if (!raw) return undefined
  try {
    return JSON.parse(raw) as T
  } catch {
    return undefined
  }
}

const OWNER_SCAN_DEFAULT_BATCH = 200
const OWNER_SCAN_COUNT_CAP = 10_000

interface ParsedOwnerScanCards {
  taskCards: Array<{ ticketId?: string; planId?: number }> | undefined
  proposalCards: Array<{ proposalId?: string }> | undefined
  taskCard: { ticketId?: string; planId?: number } | undefined
}

interface ConversationOwnerChecker {
  prefetchBatch: (batch: readonly ConversationOwnerScanRow[]) => void
  isOwned: (row: ConversationOwnerScanRow) => boolean
}

function createConversationOwnerChecker(db: Db, ownerLogin: string): ConversationOwnerChecker {
  const ticketOwnerCache = new Map<string, string | undefined>()
  const planOwnerCache = new Map<number, string | undefined>()
  const triggerOwnerCache = new Map<string, string | undefined>()
  const proposalOwnerCache = new Map<string, string | undefined>()
  const questionOwnerCache = new Map<string, string | undefined>()
  const parsedCardsCache = new WeakMap<ConversationOwnerScanRow, ParsedOwnerScanCards>()

  const getParsedCards = (row: ConversationOwnerScanRow): ParsedOwnerScanCards => {
    const cached = parsedCardsCache.get(row)
    if (cached) return cached
    const parsed: ParsedOwnerScanCards = {
      taskCards: parseJsonField<Array<{ ticketId?: string; planId?: number }>>(row.taskCardsJson),
      proposalCards: parseJsonField<Array<{ proposalId?: string }>>(row.proposalCardsJson),
      taskCard: parseJsonField<{ ticketId?: string; planId?: number }>(row.taskCardJson),
    }
    parsedCardsCache.set(row, parsed)
    return parsed
  }

  const prefetchBatch = (batch: readonly ConversationOwnerScanRow[]): void => {
    const ticketIds = new Set<string>()
    const planIds = new Set<number>()
    const triggerIds = new Set<string>()
    const proposalIds = new Set<string>()
    const questionIds = new Set<string>()

    const addTicket = (ticketId: string | null | undefined) => {
      const id = typeof ticketId === 'string' ? ticketId.trim() : ''
      if (id && !ticketOwnerCache.has(id)) ticketIds.add(id)
    }
    const addPlan = (planId: number | null | undefined) => {
      if (
        typeof planId === 'number' &&
        Number.isInteger(planId) &&
        planId > 0 &&
        !planOwnerCache.has(planId)
      ) {
        planIds.add(planId)
      }
    }
    const addTrigger = (triggerId: string | null | undefined) => {
      const id = typeof triggerId === 'string' ? triggerId.trim() : ''
      if (id && !triggerOwnerCache.has(id)) triggerIds.add(id)
    }
    const addProposal = (proposalId: string | null | undefined) => {
      const id = typeof proposalId === 'string' ? proposalId.trim() : ''
      if (id && !proposalOwnerCache.has(id)) proposalIds.add(id)
    }
    const addQuestion = (questionId: string | null | undefined) => {
      const id = typeof questionId === 'string' ? questionId.trim() : ''
      if (id && !questionOwnerCache.has(id)) questionIds.add(id)
    }
    const addTaskCard = (tc: { ticketId?: string; planId?: number } | undefined) => {
      if (!tc) return
      if (typeof tc.ticketId === 'string' && tc.ticketId.trim()) {
        addTicket(tc.ticketId)
      } else {
        addPlan(tc.planId)
      }
    }

    for (const row of batch) {
      if (row.speaker === 'person') continue

      const { taskCards, proposalCards, taskCard } = getParsedCards(row)
      const scopedPlanId = typeof row.planId === 'number' ? row.planId : parsePlanTargetId(row.to)
      const rawTo = row.to?.trim()
      const targetTicketId = rawTo && rawTo !== 'main' && !rawTo.startsWith('plan:') ? rawTo : null

      const hasTaskCards = Array.isArray(taskCards) && taskCards.length > 0
      const hasProposalCards = Array.isArray(proposalCards) && proposalCards.length > 0

      if (hasTaskCards || hasProposalCards) {
        if (hasTaskCards) {
          for (const tc of taskCards) addTaskCard(tc)
        }
        if (hasProposalCards) {
          for (const pc of proposalCards) addProposal(pc?.proposalId)
        }
        if (row.ticketId) addTicket(row.ticketId)
        if (scopedPlanId !== undefined) addPlan(scopedPlanId)
        if (row.planCardId !== null) addPlan(row.planCardId)
        if (row.planNoticeId !== null) addPlan(row.planNoticeId)
        if (row.planChangeId !== null) addPlan(row.planChangeId)
        if (taskCard) addTaskCard(taskCard)
        if (row.proposalCardId) addProposal(row.proposalCardId)
        if (row.questionCardId) addQuestion(row.questionCardId)
        if (row.triggerId) addTrigger(row.triggerId)
        if (targetTicketId) addTicket(targetTicketId)
        if (row.originTicketId) addTicket(row.originTicketId)
        if (row.originPlanId !== null) addPlan(row.originPlanId)
        continue
      }

      if (row.ticketId) {
        addTicket(row.ticketId)
      } else if (scopedPlanId !== undefined) {
        addPlan(scopedPlanId)
      } else if (row.planCardId !== null) {
        addPlan(row.planCardId)
      } else if (row.planNoticeId !== null) {
        addPlan(row.planNoticeId)
      } else if (row.planChangeId !== null) {
        addPlan(row.planChangeId)
      } else if (taskCard) {
        addTaskCard(taskCard)
      } else if (row.proposalCardId) {
        addProposal(row.proposalCardId)
      } else if (row.questionCardId) {
        addQuestion(row.questionCardId)
      } else if (row.triggerId) {
        addTrigger(row.triggerId)
      } else if (targetTicketId) {
        addTicket(targetTicketId)
      } else if (row.originTicketId) {
        addTicket(row.originTicketId)
      } else if (row.originPlanId !== null) {
        addPlan(row.originPlanId)
      }
    }

    if (ticketIds.size > 0) {
      const ids = [...ticketIds]
      const found = listTicketInitiatorsByIds(db, ids)
      for (const id of ids) {
        const init = found.get(id)?.trim()
        ticketOwnerCache.set(id, init || undefined)
      }
    }
    if (planIds.size > 0) {
      const ids = [...planIds]
      const found = listPlanInitiatorsByIds(db, ids)
      for (const id of ids) {
        const init = found.get(id)?.trim()
        planOwnerCache.set(id, init || undefined)
      }
    }
    if (triggerIds.size > 0) {
      const ids = [...triggerIds]
      const found = listTriggerActorLoginsByIds(db, ids)
      for (const id of ids) {
        const raw = found.get(id)
        const login = typeof raw === 'string' ? raw.trim() : ''
        triggerOwnerCache.set(id, login || undefined)
      }
    }
    if (proposalIds.size > 0) {
      const ids = [...proposalIds]
      const found = listProposalActorsByIds(db, ids)
      for (const id of ids) {
        const actor = found.get(id)?.trim()
        proposalOwnerCache.set(id, actor || undefined)
      }
    }
    if (questionIds.size > 0) {
      const ids = [...questionIds]
      const found = listQuestionInitiatorsByIds(db, ids)
      for (const id of ids) {
        const init = found.get(id)?.trim()
        questionOwnerCache.set(id, init || undefined)
      }
    }
  }

  const ticketOwned = (ticketId: string | null | undefined): boolean => {
    const id = ticketId?.trim()
    if (!id) return false
    if (!ticketOwnerCache.has(id)) {
      const init = listTicketInitiatorsByIds(db, [id]).get(id)?.trim()
      ticketOwnerCache.set(id, init || undefined)
    }
    const initiator = ticketOwnerCache.get(id)
    return Boolean(initiator && initiator === ownerLogin)
  }

  const planOwned = (planId: number | null | undefined): boolean => {
    if (typeof planId !== 'number' || !Number.isInteger(planId) || planId <= 0) return false
    if (!planOwnerCache.has(planId)) {
      const init = listPlanInitiatorsByIds(db, [planId]).get(planId)?.trim()
      planOwnerCache.set(planId, init || undefined)
    }
    const initiator = planOwnerCache.get(planId)
    return Boolean(initiator && initiator === ownerLogin)
  }

  const triggerOwned = (triggerId: string | null | undefined): boolean => {
    const id = triggerId?.trim()
    if (!id) return false
    if (!triggerOwnerCache.has(id)) {
      const raw = listTriggerActorLoginsByIds(db, [id]).get(id)
      const login = typeof raw === 'string' ? raw.trim() : ''
      triggerOwnerCache.set(id, login || undefined)
    }
    const login = triggerOwnerCache.get(id)
    return Boolean(login && login === ownerLogin)
  }

  const proposalOwned = (proposalId: string | null | undefined): boolean => {
    const id = proposalId?.trim()
    if (!id) return false
    if (!proposalOwnerCache.has(id)) {
      const actor = listProposalActorsByIds(db, [id]).get(id)?.trim()
      proposalOwnerCache.set(id, actor || undefined)
    }
    const actor = proposalOwnerCache.get(id)
    return Boolean(actor && actor === ownerLogin)
  }

  const questionOwned = (questionId: string | null | undefined): boolean => {
    const id = questionId?.trim()
    if (!id) return false
    if (!questionOwnerCache.has(id)) {
      const init = listQuestionInitiatorsByIds(db, [id]).get(id)?.trim()
      questionOwnerCache.set(id, init || undefined)
    }
    const initiator = questionOwnerCache.get(id)
    return Boolean(initiator && initiator === ownerLogin)
  }

  // When a task card carries a ticketId, check ONLY the ticket's owner (do not fall back to planId,
  // which could belong to the caller while the ticket belongs to another user).
  const taskCardOwned = (tc: { ticketId?: string; planId?: number } | undefined): boolean => {
    if (!tc) return false
    if (typeof tc.ticketId === 'string' && tc.ticketId.trim()) return ticketOwned(tc.ticketId)
    return planOwned(tc.planId)
  }

  const isOwned = (row: ConversationOwnerScanRow): boolean => {
    if (row.speaker === 'person') {
      return row.author?.trim() === ownerLogin
    }

    const { taskCards, proposalCards, taskCard } = getParsedCards(row)

    const scopedPlanId = typeof row.planId === 'number' ? row.planId : parsePlanTargetId(row.to)
    const rawTo = row.to?.trim()
    const targetTicketId = rawTo && rawTo !== 'main' && !rawTo.startsWith('plan:') ? rawTo : null

    const allPresentRefsOwned = (): boolean => {
      if (row.ticketId && !ticketOwned(row.ticketId)) return false
      if (scopedPlanId !== undefined && !planOwned(scopedPlanId)) return false
      if (row.planCardId !== null && !planOwned(row.planCardId)) return false
      if (row.planNoticeId !== null && !planOwned(row.planNoticeId)) return false
      if (row.planChangeId !== null && !planOwned(row.planChangeId)) return false
      if (taskCard && !taskCardOwned(taskCard)) return false
      if (row.proposalCardId && !proposalOwned(row.proposalCardId)) return false
      if (row.questionCardId && !questionOwned(row.questionCardId)) return false
      if (row.triggerId && !triggerOwned(row.triggerId)) return false
      if (targetTicketId && !ticketOwned(targetTicketId)) return false
      if (row.originTicketId && !ticketOwned(row.originTicketId)) return false
      if (row.originPlanId !== null && !planOwned(row.originPlanId)) return false
      return true
    }

    // Mixed-ownership aggregated summaries fail closed: every card and any explicit message-level
    // references (ticketId, planId/planCardId/planNoticeId/planChangeId, triggerId, questionCardId,
    // originTicketId/originPlanId, single taskCard/proposalCard) must belong to ownerLogin so
    // aggregated text/uiLinks/actionReceipts/originMeta never leak cross-tenant content.
    if (Array.isArray(taskCards) && taskCards.length > 0) {
      if (!taskCards.every((tc) => taskCardOwned(tc))) return false
      if (
        Array.isArray(proposalCards) &&
        proposalCards.length > 0 &&
        !proposalCards.every((pc) => proposalOwned(pc?.proposalId))
      ) {
        return false
      }
      return allPresentRefsOwned()
    }

    if (Array.isArray(proposalCards) && proposalCards.length > 0) {
      if (!proposalCards.every((pc) => proposalOwned(pc?.proposalId))) return false
      return allPresentRefsOwned()
    }

    if (row.ticketId) {
      return ticketOwned(row.ticketId)
    }
    if (scopedPlanId !== undefined) {
      return planOwned(scopedPlanId)
    }
    if (row.planCardId !== null) {
      return planOwned(row.planCardId)
    }
    if (row.planNoticeId !== null) {
      return planOwned(row.planNoticeId)
    }
    if (row.planChangeId !== null) {
      return planOwned(row.planChangeId)
    }
    if (taskCard) {
      return taskCardOwned(taskCard)
    }
    if (row.proposalCardId) {
      return proposalOwned(row.proposalCardId)
    }
    if (row.questionCardId) {
      return questionOwned(row.questionCardId)
    }
    if (row.triggerId) {
      return triggerOwned(row.triggerId)
    }
    if (targetTicketId) {
      return ticketOwned(targetTicketId)
    }
    if (row.originTicketId) {
      return ticketOwned(row.originTicketId)
    }
    if (row.originPlanId !== null) {
      return planOwned(row.originPlanId)
    }
    // Fail closed for unowned/system entries.
    return false
  }

  return { prefetchBatch, isOwned }
}

function readOwnedConversationPage(
  db: Db,
  opts: ConversationPageOptions & { ownerLogin: string },
  cap: number | undefined,
): ConversationPage {
  const ownerChecker = createConversationOwnerChecker(db, opts.ownerLogin)
  const batchSize =
    cap !== undefined
      ? Math.min(OWNER_SCAN_DEFAULT_BATCH, Math.max(64, cap * 2))
      : OWNER_SCAN_DEFAULT_BATCH

  const after = opts.after ?? 0
  if (opts.before !== undefined && opts.before <= 1) {
    return { items: [], hasMore: false, remainingOlder: 0 }
  }

  const scanBackward = cap !== undefined && (opts.before !== undefined || after <= 0)
  if (scanBackward) {
    let cursorId: number | undefined = opts.before
    const matchedIds: number[] = []
    let hasMore = false
    let exhausted = false

    while (!exhausted && !hasMore) {
      const batch = queryConversationOwnerScanBatch(db, {
        direction: 'desc',
        cursorId,
        to: opts.to,
        limit: batchSize,
      })
      if (batch.length === 0) {
        exhausted = true
        break
      }
      ownerChecker.prefetchBatch(batch)
      for (const row of batch) {
        if (ownerChecker.isOwned(row)) {
          if (matchedIds.length < cap) {
            matchedIds.push(row.id)
          } else {
            hasMore = true
            break
          }
        }
      }
      cursorId = batch[batch.length - 1].id
      if (batch.length < batchSize) exhausted = true
    }

    const pageIds = matchedIds.reverse()
    let remainingOlder = 0
    if (hasMore && pageIds.length > 0) {
      let countCursor: number | undefined = pageIds[0]
      let scanned = 0
      while (scanned < OWNER_SCAN_COUNT_CAP) {
        const batch = queryConversationOwnerScanBatch(db, {
          direction: 'desc',
          cursorId: countCursor,
          to: opts.to,
          limit: OWNER_SCAN_DEFAULT_BATCH,
        })
        if (batch.length === 0) break
        ownerChecker.prefetchBatch(batch)
        for (const row of batch) {
          if (ownerChecker.isOwned(row)) remainingOlder++
        }
        scanned += batch.length
        countCursor = batch[batch.length - 1].id
        if (batch.length < OWNER_SCAN_DEFAULT_BATCH) break
      }
    }

    const rows = getConversationRowsByIds(db, pageIds, { excludeImages: opts.excludeImages })
    return {
      items: hydrateConversationRows(db, rows, opts.projects, opts.now),
      hasMore,
      remainingOlder,
    }
  }

  // Forward scan (`after > 0` or unbounded `cap === undefined`).
  let cursorId: number | undefined = opts.before === undefined ? after : undefined
  const upperBound = opts.before
  const matchedIds: number[] = []
  let hasMore = false
  let exhausted = false

  while (!exhausted && !hasMore) {
    const batch = queryConversationOwnerScanBatch(db, {
      direction: 'asc',
      cursorId,
      to: opts.to,
      limit: batchSize,
    })
    if (batch.length === 0) {
      exhausted = true
      break
    }
    const inRangeBatch = upperBound !== undefined ? batch.filter((r) => r.id < upperBound) : batch
    if (inRangeBatch.length > 0) {
      ownerChecker.prefetchBatch(inRangeBatch)
    }
    for (const row of batch) {
      if (upperBound !== undefined && row.id >= upperBound) {
        exhausted = true
        break
      }
      if (ownerChecker.isOwned(row)) {
        if (cap === undefined || matchedIds.length < cap) {
          matchedIds.push(row.id)
        } else {
          hasMore = true
          break
        }
      }
    }
    cursorId = batch[batch.length - 1].id
    if (batch.length < batchSize) exhausted = true
  }

  const rows = getConversationRowsByIds(db, matchedIds, { excludeImages: opts.excludeImages })
  return {
    items: hydrateConversationRows(db, rows, opts.projects, opts.now),
    hasMore,
    remainingOlder: 0,
  }
}

export function readConversationPage(db: Db, opts: ConversationPageOptions = {}): ConversationPage {
  const cap =
    typeof opts.limit === 'number' && Number.isFinite(opts.limit) && opts.limit > 0
      ? Math.min(Math.floor(opts.limit), MAX_CONVERSATION_LIMIT)
      : undefined
  if (opts.ownerLogin !== undefined) {
    return readOwnedConversationPage(db, { ...opts, ownerLogin: opts.ownerLogin }, cap)
  }
  const page = queryConversationPageRows(db, {
    after: opts.after,
    before: opts.before,
    limit: cap,
    to: opts.to,
    excludeImages: opts.excludeImages,
  })
  return {
    items: hydrateConversationRows(db, page.rows, opts.projects, opts.now),
    hasMore: page.hasMore,
    remainingOlder: page.remainingOlder,
  }
}

export function conversationItemById(db: Db, id: number): ConversationItem | undefined {
  const row = getConversationRowById(db, id)
  if (!row) return undefined
  const parsed = JSON.parse(row.body) as ConversationEntry
  return { id: row.id, ...parsed, at: row.at }
}

export function conversationItemByIdForOwner(
  db: Db,
  id: number,
  ownerLogin: string,
): ConversationItem | undefined {
  const login = ownerLogin.trim()
  if (!login) return undefined
  const item = conversationItemById(db, id)
  if (!item) return undefined
  const ownerChecker = createConversationOwnerChecker(db, login)
  const scanRow = conversationItemToOwnerScanRow(item)
  ownerChecker.prefetchBatch([scanRow])
  return ownerChecker.isOwned(scanRow) ? item : undefined
}

function conversationItemToOwnerScanRow(item: ConversationItem): ConversationOwnerScanRow {
  return {
    id: item.id,
    at: item.at,
    speaker: item.speaker ?? null,
    author: typeof item.author === 'string' ? item.author : null,
    ticketId: typeof item.ticketId === 'string' ? item.ticketId : null,
    planId: typeof item.planId === 'number' ? item.planId : null,
    to: typeof item.to === 'string' ? item.to : null,
    triggerId: typeof item.triggerId === 'string' ? item.triggerId : null,
    planCardId: typeof item.planCard?.planId === 'number' ? item.planCard.planId : null,
    planNoticeId: typeof item.planNotice?.planId === 'number' ? item.planNotice.planId : null,
    planChangeId:
      typeof item.planChangeReceipt?.planId === 'number' ? item.planChangeReceipt.planId : null,
    taskCardJson: item.taskCard ? JSON.stringify(item.taskCard) : null,
    taskCardsJson: Array.isArray(item.taskCards) ? JSON.stringify(item.taskCards) : null,
    proposalCardId:
      typeof item.proposalCard?.proposalId === 'string' ? item.proposalCard.proposalId : null,
    proposalCardsJson: Array.isArray(item.proposalCards)
      ? JSON.stringify(item.proposalCards)
      : null,
    questionCardId:
      typeof item.questionCard?.questionId === 'string' ? item.questionCard.questionId : null,
    originTicketId: typeof item.originMeta?.ticketId === 'string' ? item.originMeta.ticketId : null,
    originPlanId: typeof item.originMeta?.planId === 'number' ? item.originMeta.planId : null,
  }
}

/**
 * Resolves and authorizes a `replyToId` for a plan-channel message inside the caller's transaction.
 * Rejects nonexistent IDs, messages outside `plan:<planId>` scope, and messages not visible to
 * non-admin callers with a uniform 400 error so cross-tenant existence is never leaked.
 */
export function resolveAuthorizedPlanReplyRef(
  db: Db,
  opts: {
    planId: number
    replyToId: number
    by: { login: string; admin: boolean }
  },
): { ok: true; replyTo: ConversationReplyRef } | { ok: false; status: number; error: string } {
  if (!Number.isInteger(opts.replyToId) || opts.replyToId <= 0) {
    return { ok: false, status: 400, error: 'invalid replyToId' }
  }
  const target = conversationItemById(db, opts.replyToId)
  if (!target) {
    return { ok: false, status: 400, error: 'invalid replyToId for this plan' }
  }
  if (!conversationRowInScope(db, opts.replyToId, planConversationScope(opts.planId))) {
    return { ok: false, status: 400, error: 'invalid replyToId for this plan' }
  }
  if (!opts.by.admin) {
    const ownerChecker = createConversationOwnerChecker(db, opts.by.login)
    const scanRow = conversationItemToOwnerScanRow(target)
    ownerChecker.prefetchBatch([scanRow])
    if (!ownerChecker.isOwned(scanRow)) {
      return { ok: false, status: 400, error: 'invalid replyToId for this plan' }
    }
  }
  const clean = target.text.replace(/\s+/g, ' ').trim()
  const preview = clean.length > 200 ? `${clean.slice(0, 199)}…` : clean
  return {
    ok: true,
    replyTo: { id: target.id, author: target.role ?? target.author, preview },
  }
}

/**
 * The person message a ticket's reply answers: the newest person conversation row among the
 * triggers that produced the ticket's inputs (its mandate trigger plus every input carrying a
 * trigger). A client cannot derive this — it scans backwards for the nearest person message,
 * which lands on another ticket's ask when two tickets interleave, and on nothing at all when
 * the answered message was sent from the ticket pane (`to = <ticketId>`) and so is absent from
 * the `to = main` stream. Returns undefined when the ticket has no person message to quote.
 *
 * Call this before appending the reply: only rows that already exist can be what it answers, so
 * a person message that lands later on the same trigger never becomes an earlier reply's quote.
 */
export function personMessageAnswered(db: Db, ticketId: string): ConversationReplyRef | undefined {
  const mandate = getTicketMandateRaw<{ triggerId?: string }>(db, ticketId)
  const triggerIds = new Set<string>()
  if (mandate?.triggerId) triggerIds.add(mandate.triggerId)
  for (const tid of listTicketInputTriggerIds(db, ticketId)) {
    triggerIds.add(tid)
  }
  let best: ConversationReplyRef | undefined
  for (const triggerId of triggerIds) {
    const row = findLatestPersonConversationForTrigger(db, triggerId)
    if (!row || (best && best.id >= row.id)) continue
    const parsed = JSON.parse(row.body) as ConversationEntry
    const clean = parsed.text.replace(/\s+/g, ' ').trim()
    if (!clean) continue
    best = {
      id: row.id,
      author: parsed.author,
      preview: clean.length > 200 ? `${clean.slice(0, 199)}…` : clean,
    }
  }
  return best
}
