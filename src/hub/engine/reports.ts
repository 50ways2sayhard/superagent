// Reports (§7.3): what the Hub does with each status an Assignment reports.
import type { ChannelAddress } from '../../domain/trigger.ts'
import type { Deliverable, Report } from '../../protocol/assignment.ts'
import {
  appendConversation,
  buildTaskCard,
  personMessageAnswered,
  type TaskCardPayload,
} from '../store/conversation.ts'
import type { UiActionLink } from '../control/ui-actions.ts'
import { laterThread } from '../shared/internal.ts'
import type { RelayCard } from '../session/main-session.ts'
import {
  appendActivityIfChanged,
  countCompletedReviewRounds,
  getAssignmentStatusAndRole,
  getLatestReviewVerdict,
  getPreviousReadyAssignmentRowid,
  getReportBasicById,
  getReportStatus,
  getReportStatusAndRole,
  hasNewerNonProgressReport,
  insertReport,
  markAssignmentEnded,
} from '../repos/assignments.ts'
import {
  EFFECT_PRIORITY,
  cancelPendingLaterEffect,
  completeRelayDeadlineForReport,
  earliestPendingRelayAt,
  hasOtherPendingRelayOrEval,
  hasPendingRelayOrDeadlineForReport,
  supersedePendingRelayEffects,
} from '../repos/effects.ts'
import { getLatestPlacementWaitingData } from '../repos/journal.ts'
import {
  deleteState,
  getState,
  getStateJson,
  hasState,
  listStateByPrefix,
  setState,
  setStateIfAbsent,
  setStateJson,
} from '../repos/kv.ts'
import {
  addSubscription,
  getTicketLifecycle,
  getTicketMandateRaw,
  hasHumanInputAfterAssignmentRowid,
  hasOtherActiveNonPlanStepTicket,
  hasTriggeredInputAfterAssignmentRowid,
  insertTicketInput,
} from '../repos/tickets.ts'
import { clearSnoozeInTx } from '../services/snooze.ts'
import { tx } from '../store/db.ts'
import { createAssignment, runDepth, writerSession } from './assignment-ops.ts'
import {
  archiveTicketRecord,
  assignmentTicket,
  endTicket,
  enqueueEffect,
  enqueueReply,
  liveTicket,
  notePhase,
  setTicketFollows,
  ticketChannel,
  ticketFollows,
  ticketPlacement,
  type Ctx,
  type FollowedThread,
} from './context.ts'
import { journal } from '../store/journal.ts'

export interface RelayDeliveryMeta {
  speaker: 'role' | 'router'
  author: string
  role?: string
  status: string
  event: TaskCardPayload['event']
  verdict?: string
  deliverableTitle?: string
  links?: string[]
  needsPerson?: boolean
  phaseHint?: string
  uiLinks?: UiActionLink[]
  rawText: string
  emitMainCard: boolean
}

const relayMetaKey = (reportId: number) => `relay_meta:${reportId}`

export function saveRelayMeta(c: Pick<Ctx, 'db'>, reportId: number, meta: RelayDeliveryMeta) {
  setStateJson(c.db, relayMetaKey(reportId), meta)
}

export function peekRelayMeta(c: Pick<Ctx, 'db'>, reportId: number): RelayDeliveryMeta | undefined {
  return getStateJson<RelayDeliveryMeta>(c.db, relayMetaKey(reportId))
}

export function takeRelayMeta(c: Pick<Ctx, 'db'>, reportId: number): RelayDeliveryMeta | undefined {
  const meta = peekRelayMeta(c, reportId)
  deleteState(c.db, relayMetaKey(reportId))
  return meta
}

export function emitMainTaskCardForReport(
  c: Ctx,
  ticketId: string,
  opts: { meta: RelayDeliveryMeta; summaryOverride?: string },
): TaskCardPayload {
  const { meta, summaryOverride } = opts
  const taskCard = buildTaskCard(c.db, ticketId, {
    event: meta.event,
    role: meta.role,
    rawText: meta.rawText,
    deliverableTitle: meta.deliverableTitle,
    links: meta.links,
    needsPerson: meta.needsPerson,
    phaseHint: meta.phaseHint,
    projects: c.projects,
    ...(summaryOverride !== undefined ? { summaryOverride } : {}),
  })
  // What this card answers, resolved from the ticket's inputs: a client cannot derive it.
  const answersTo = personMessageAnswered(c.db, ticketId)
  appendConversation(
    c.db,
    c.now,
    {
      speaker: meta.speaker,
      author: meta.author,
      ...(meta.role ? { role: meta.role } : {}),
      ticketId,
      ...(taskCard.planId ? { planId: taskCard.planId } : {}),
      to: 'main',
      origin: 'forwarded',
      originMeta: {
        sourceKind: meta.role ? 'role' : 'worker',
        ticketId,
        ...(meta.role ? { role: meta.role } : {}),
        ...(taskCard.planId ? { planId: taskCard.planId } : {}),
        ...(taskCard.planSlug ? { planSlug: taskCard.planSlug } : {}),
        ...(taskCard.stepKey ? { stepKey: taskCard.stepKey } : {}),
        ...(answersTo ? { answersTo } : {}),
      },
      status: meta.status,
      ...(meta.verdict ? { verdict: meta.verdict } : {}),
      taskCard,
      ...(meta.uiLinks?.length ? { uiLinks: meta.uiLinks } : {}),
      text: taskCard.summary,
    },
    c.notifyChange,
  )
  return taskCard
}

export function applyReport(c: Ctx, assignmentId: string, report: Report) {
  const ticketId = assignmentTicket(c, assignmentId)
  const { role } = getAssignmentStatusAndRole(c.db, assignmentId)!
  const reportId = insertReport(c.db, {
    ticketId,
    assignmentId,
    status: report.status,
    data: report,
    at: c.now(),
    origin: role === 'review' ? 'review' : 'worker',
  })
  if (report.status !== 'progress') {
    clearSnoozeInTx(c, 'ticket', ticketId, { reason: 'new_report' })
  }
  journal(
    c,
    'report.received',
    { ticketId, assignmentId },
    {
      status: report.status,
      ...(report.pr ? { pr: report.pr } : {}),
      ...(report.verdict ? { verdict: report.verdict } : {}),
    },
  )
  if (report.status === 'progress') {
    const summary = report.summary?.trim().slice(0, 2000)
    if (summary) {
      const a = getAssignmentStatusAndRole(c.db, assignmentId)
      if (a && a.status !== 'ended') {
        appendActivityIfChanged(c.db, {
          ticketId,
          assignmentId,
          kind: 'text',
          text: summary,
          at: c.now(),
        })
      }
    }
  }
  const channel = ticketChannel(c, ticketId)
  const placement = ticketPlacement(c, ticketId)
  const isPlanScoped =
    !!placement && typeof placement.planId === 'number' && placement.mode !== 'plan'
  requestFollowOn(c, ticketId, assignmentId, report, channel)
  if (role !== 'review' && report.status === 'ready') {
    const artifact = !isPlanScoped && report.pr ? resolveArtifact(c, report.pr) : null
    if (artifact) {
      const follows = ticketFollows(c, ticketId)
      if (!follows.some((f) => f.threadId === artifact.threadId))
        follows.push({ ...artifact, closed: false })
      setTicketFollows(c, ticketId, follows)
      addSubscription(c.db, ticketId, artifact.threadId)
      journal(c, 'ticket.pr_bound', { ticketId, assignmentId }, { url: artifact.url })
    }
  }
  if (c.roles.length > 0)
    return c.hooks?.handleRoleWorkerReport?.(c, ticketId, assignmentId, role, reportId, report)
  if (role === 'review' && report.status === 'ready')
    return applyVerdict(c, ticketId, assignmentId, report, reportId)
  if (report.status === 'ready') {
    // Only an open PR is waiting for a review; after a reopen the old ones may all be merged.
    const openFollows =
      !isPlanScoped && ticketFollows(c, ticketId).filter((f) => !f.closed).length > 0
    if (openFollows && c.settings.review) {
      requestReview(c, ticketId, report)
    } else if (openFollows) {
      const prText = [`Ready for review: ${openPr(c, ticketId)}`, report.summary ?? '']
        .join('\n\n')
        .trim()
      const prLinks = [openPr(c, ticketId), ...(report.deliverable?.links ?? [])].filter(Boolean)
      speak(c, ticketId, channel, reportId, prText, {
        speaker: 'router',
        author: 'router',
        status: 'ready',
        event: 'ready',
        links: prLinks,
        needsPerson: true,
        phaseHint: 'person/review',
        rawText: prText,
        emitMainCard: true,
      })
    } else if (
      c.settings.review &&
      ticketPlacement(c, ticketId)?.inPlace &&
      !approved(c, ticketId)
    ) {
      requestReview(c, ticketId, report)
    } else {
      const { tell, longLived } =
        getTicketMandateRaw<{ tell?: string; longLived?: string }>(c.db, ticketId) ?? {}
      const fullText = report.deliverable
        ? renderDeliverable(report.deliverable)
        : (report.summary ?? 'Done.')
      const needsDecision = report.needsDecision === true
      const reportLinks = [...(report.pr ? [report.pr] : []), ...(report.deliverable?.links ?? [])]
      if (tell === 'needed' && !personWaiting(c, ticketId))
        journal(c, 'report.kept_quiet', { ticketId, assignmentId }, { rule_tell: 'needed' })
      else {
        speak(c, ticketId, channel, reportId, fullText, {
          speaker: 'router',
          author: 'router',
          status: 'ready',
          event: 'ready',
          deliverableTitle: report.deliverable?.title,
          links: reportLinks,
          needsPerson: needsDecision,
          phaseHint: needsDecision ? 'person/review' : 'ended',
          rawText: fullText,
          emitMainCard: true,
        })
      }
      // Ordinary completed work ends automatically unless it is long-lived or explicitly asks for a human decision.
      if (!longLived && report.needsDecision !== true) endTicket(c, ticketId, 'ready')
    }
  } else if (report.status === 'dropped') {
    // Nothing worth saying: end and quietly archive so it stays out of ended/active views.
    endTicket(c, ticketId, 'dropped')
    archiveTicketRecord(c, ticketId, { by: 'system', at: c.now(), reason: 'dropped' })
  } else if (report.status !== 'progress') {
    const errText = report.summary ?? `${ticketId} is ${report.status}.`
    const cardEvent: TaskCardPayload['event'] =
      report.status === 'waiting' || report.status === 'blocked' || report.status === 'failed'
        ? report.status
        : 'failed'
    const phaseHint =
      report.status === 'waiting'
        ? 'person/answer'
        : report.status === 'blocked'
          ? 'person/blocked'
          : 'person/failed'
    speak(c, ticketId, channel, reportId, errText, {
      speaker: 'router',
      author: 'router',
      status: report.status,
      event: cardEvent,
      needsPerson: true,
      phaseHint,
      rawText: errText,
      emitMainCard: true,
    })
  }
}

// True when another non-plan-step ticket is currently active or another relay is already pending,
// meaning a short batch window can genuinely aggregate concurrent completions instead of stalling solo work.
export function hasConcurrentRelayWork(c: Pick<Ctx, 'db'>, ticketId: string): boolean {
  if (hasOtherActiveNonPlanStepTicket(c.db, ticketId)) return true
  return hasOtherPendingRelayOrEval(c.db, ticketId)
}

// Cancel any older undelivered relay / relay_deadline effects for `ticketId` when a newer report
// or human follow-up supersedes them, preventing zombie fallback cards minutes later.
export function supersedePendingRelays(c: Pick<Ctx, 'db'>, ticketId: string) {
  const seenReportIds = supersedePendingRelayEffects(c.db, ticketId)
  for (const reportId of seenReportIds) {
    markDelivered(c, reportId)
    takeRelayMeta(c, reportId)
  }
}

export const MAX_BACKSTOP_RETRIES = 6
export const BACKSTOP_GRACE_MS = 10_000

// Canonical grouping key for `sameOrigin` relay batching. All GUI tickets share `gui:main`
// because each ticket uses its own thread id; external plugins group by integration/chat/thread.
export function relayOriginKey(channel: ChannelAddress): string {
  if (channel.source === 'gui') return 'gui:main'
  if (channel.source === 'cli') return 'cli:inbox'
  if (channel.source === 'github') {
    const repo = typeof channel.repo === 'string' ? channel.repo : ''
    const issue = channel.issue ?? ''
    return `github:${repo}#${issue}`
  }
  const pluginAddr =
    channel.pluginAddress &&
    typeof channel.pluginAddress === 'object' &&
    !Array.isArray(channel.pluginAddress)
      ? (channel.pluginAddress as Record<string, unknown>)
      : undefined
  const integrationId =
    typeof channel.integrationId === 'string' ? channel.integrationId.trim() : ''
  const rawChatId = pluginAddr?.chatId ?? channel.chatId
  const chatId = typeof rawChatId === 'string' ? rawChatId.trim() : ''
  const rawThreadId = pluginAddr?.threadId ?? channel.thread
  const threadId = typeof rawThreadId === 'string' ? rawThreadId.trim() : ''
  return `${channel.source}:${integrationId}:${chatId}:${threadId}`
}

// Low-frequency backstop reconciling orphaned `relay_meta:*` records whose relay and
// relay_deadline effects are both missing while the report has not been delivered yet.
export function sweepRelayBackstop(c: Ctx): number {
  if (!c.mainSession.relay) return 0
  const rows = listStateByPrefix(c.db, 'relay_meta:')
  let recovered = 0
  for (const row of rows) {
    const reportIdRaw = row.key.slice('relay_meta:'.length)
    const reportId = Number(reportIdRaw)
    if (!Number.isInteger(reportId) || reportId <= 0) continue
    if (delivered(c, reportId)) continue
    if (hasPendingRelayOrDeadlineForReport(c.db, reportId)) continue
    const report = getReportBasicById(c.db, reportId)
    if (!report) continue
    const now = c.now()
    if (now - report.at < BACKSTOP_GRACE_MS) continue
    let meta: RelayDeliveryMeta
    try {
      meta = JSON.parse(row.value) as RelayDeliveryMeta
    } catch {
      continue
    }
    const mootReason = isRelayMoot(c, { reportId, ticketId: report.ticketId }, meta)
    if (mootReason) {
      if (mootReason !== 'already_delivered') {
        dropMootRelay(c, { reportId, ticketId: report.ticketId }, mootReason)
      }
      continue
    }
    const retriesKey = `backstop_retries:${reportId}`
    const retries = Number(getState(c.db, retriesKey) ?? '0') || 0
    if (retries >= MAX_BACKSTOP_RETRIES) {
      tx(c.db, () => {
        markDelivered(c, reportId)
        takeRelayMeta(c, reportId)
        deleteState(c.db, retriesKey)
        journal(c, 'backstop.gave_up', { ticketId: report.ticketId }, { reportId, retries })
      })
      continue
    }
    const urgent =
      meta.needsPerson === true || (meta.status !== undefined && meta.status !== 'ready')
    tx(c.db, () => {
      setState(c.db, retriesKey, String(retries + 1))
      enqueueEffect(
        c,
        'relay',
        { reportId, ticketId: report.ticketId, enqueuedAt: now, urgent },
        now,
        { priority: urgent ? EFFECT_PRIORITY.normal : EFFECT_PRIORITY.background },
      )
      enqueueEffect(
        c,
        'relay_deadline',
        {
          reportId,
          ticketId: report.ticketId,
          text: meta.rawText || `${report.ticketId} is ${report.status}.`,
        },
        now + c.timing.relayWaitMs,
        { priority: urgent ? EFFECT_PRIORITY.normal : EFFECT_PRIORITY.background },
      )
      journal(
        c,
        'backstop.recovered',
        { ticketId: report.ticketId },
        { reportId, attempt: retries + 1 },
      )
    })
    recovered += 1
  }
  return recovered
}

// A worker's message reaches the person through the main session (§6, one exit): a relay
// card offers the report, the session reads it and composes the reply with `deliver`.
// Without a session that relays — or when it goes quiet — the verbatim text goes out at
// the deadline, so the message is never lost.
export function speak(
  c: Ctx,
  ticketId: string,
  channel: ChannelAddress,
  reportId: number,
  text: string,
  meta?: RelayDeliveryMeta,
) {
  supersedePendingRelays(c, ticketId)
  if (!c.mainSession.relay) {
    enqueueReply(c, ticketId, channel, text, { skipConversation: !!meta && !meta.emitMainCard })
    return
  }
  if (meta) saveRelayMeta(c, reportId, meta)
  const now = c.now()
  const urgent =
    meta?.needsPerson === true || (meta?.status !== undefined && meta.status !== 'ready')
  let relayAt = now
  if (!urgent && c.timing.relayBatchWindowMs > 0 && hasConcurrentRelayWork(c, ticketId)) {
    const earliest = earliestPendingRelayAt(c.db)
    const targetAt = now + c.timing.relayBatchWindowMs
    relayAt = earliest !== undefined && earliest > now ? Math.min(earliest, targetAt) : targetAt
  }
  enqueueEffect(c, 'relay', { reportId, ticketId, enqueuedAt: now, urgent }, relayAt, {
    priority: urgent ? EFFECT_PRIORITY.normal : EFFECT_PRIORITY.background,
  })
  enqueueEffect(c, 'relay_deadline', { reportId, ticketId, text }, relayAt + c.timing.relayWaitMs, {
    priority: urgent ? EFFECT_PRIORITY.normal : EFFECT_PRIORITY.background,
  })
}

// One delivery mark per report, shared by the session's `deliver` and the fallback.
function delivered(c: Pick<Ctx, 'db'>, reportId: number): boolean {
  return hasState(c.db, `report_delivered:${reportId}`)
}

export function markDelivered(c: Pick<Ctx, 'db'>, reportId: number): boolean {
  return setStateIfAbsent(c.db, `report_delivered:${reportId}`, '1')
}

export function isRelayMoot(
  c: Pick<Ctx, 'db'>,
  payload: { reportId: number; ticketId: string },
  meta?: RelayDeliveryMeta,
): string | null {
  if (delivered(c, payload.reportId)) return 'already_delivered'
  const reportStatus = getReportStatus(c.db, payload.reportId)
  if (!reportStatus) return 'report_missing'
  if (hasNewerNonProgressReport(c.db, payload.ticketId, payload.reportId))
    return 'superseded_by_newer_report'
  const ticketRow = getTicketLifecycle(c.db, payload.ticketId)
  if (!ticketRow) return 'ticket_missing'
  if (ticketRow.archived !== null) return 'ticket_archived'
  if (
    meta?.needsPerson === true &&
    ticketRow.phase &&
    !ticketRow.phase.startsWith('person/') &&
    !ticketRow.phase.startsWith('working')
  ) {
    return 'no_longer_needs_person'
  }
  if (ticketRow.ended !== null) {
    try {
      const parsed = JSON.parse(ticketRow.ended) as { reason?: string }
      if (
        (parsed.reason === 'closed' ||
          parsed.reason === 'stopped' ||
          parsed.reason === 'dropped') &&
        reportStatus !== 'ready'
      ) {
        return 'ticket_closed'
      }
    } catch {
      // ignore malformed ended JSON
    }
  }
  return null
}

export function dropMootRelay(
  c: Ctx,
  payload: { reportId: number; ticketId: string },
  reason: string,
) {
  tx(c.db, () => {
    markDelivered(c, payload.reportId)
    takeRelayMeta(c, payload.reportId)
    completeRelayDeadlineForReport(c.db, payload.reportId)
    journal(
      c,
      'report.relay_dropped_moot',
      { ticketId: payload.ticketId },
      { reportId: payload.reportId, reason },
    )
  })
}

// Offer the report to the main session. The card carries ids and code-built fields only;
// the session reads the content through the `report` tool.
export async function runRelay(c: Ctx, payload: { reportId: number; ticketId: string }) {
  if (!c.mainSession.relay) return
  const meta = peekRelayMeta(c, payload.reportId)
  const mootReason = isRelayMoot(c, payload, meta)
  if (mootReason) {
    if (mootReason !== 'already_delivered') dropMootRelay(c, payload, mootReason)
    return
  }
  const r = getReportStatusAndRole(c.db, payload.reportId)
  if (!r) return
  await c.mainSession.relay({
    kind: 'relay',
    reportId: payload.reportId,
    ticketId: payload.ticketId,
    status: r.status,
    role: r.role,
  })
  journal(
    c,
    'report.relayed',
    { ticketId: payload.ticketId },
    { reportId: payload.reportId, status: r.status, role: r.role },
  )
}

// Offer multiple concurrently due reports to the main session as one batch when supported.
export async function runRelayBatch(c: Ctx, payloads: { reportId: number; ticketId: string }[]) {
  if (!c.mainSession.relay) return
  const latestByTicket = new Map<string, number>()
  for (const payload of payloads) {
    const prev = latestByTicket.get(payload.ticketId)
    if (prev === undefined || payload.reportId > prev)
      latestByTicket.set(payload.ticketId, payload.reportId)
  }
  const cards: RelayCard[] = []
  for (const payload of payloads) {
    if (latestByTicket.get(payload.ticketId) !== payload.reportId) {
      if (!delivered(c, payload.reportId)) dropMootRelay(c, payload, 'superseded_in_batch')
      continue
    }
    const meta = peekRelayMeta(c, payload.reportId)
    const mootReason = isRelayMoot(c, payload, meta)
    if (mootReason) {
      if (mootReason !== 'already_delivered') dropMootRelay(c, payload, mootReason)
      continue
    }
    const r = getReportStatusAndRole(c.db, payload.reportId)
    if (!r) continue
    cards.push({
      kind: 'relay',
      reportId: payload.reportId,
      ticketId: payload.ticketId,
      status: r.status,
      role: r.role,
    })
  }
  if (cards.length === 0) return
  if (cards.length === 1) {
    await c.mainSession.relay(cards[0])
    journal(
      c,
      'report.relayed',
      { ticketId: cards[0].ticketId },
      { reportId: cards[0].reportId, status: cards[0].status, role: cards[0].role },
    )
    return
  }
  if (c.mainSession.relayBatch) {
    await c.mainSession.relayBatch(cards)
    for (const card of cards) {
      journal(
        c,
        'report.relayed',
        { ticketId: card.ticketId },
        { reportId: card.reportId, status: card.status, role: card.role, batchSize: cards.length },
      )
    }
    return
  }
  for (const card of cards) {
    await c.mainSession.relay(card)
    journal(
      c,
      'report.relayed',
      { ticketId: card.ticketId },
      { reportId: card.reportId, status: card.status, role: card.role },
    )
  }
}

// The session had its chance; the person still gets the worker's message verbatim.
export async function runRelayDeadline(
  c: Ctx,
  payload: { reportId: number; ticketId: string; text: string },
) {
  tx(c.db, () => {
    if (!markDelivered(c, payload.reportId)) return
    const meta = takeRelayMeta(c, payload.reportId)
    if (hasNewerNonProgressReport(c.db, payload.ticketId, payload.reportId)) return
    if (meta?.needsPerson) {
      const tRow = getTicketLifecycle(c.db, payload.ticketId)
      if (tRow?.phase && !tRow.phase.startsWith('person/')) return
    }
    enqueueReply(c, payload.ticketId, ticketChannel(c, payload.ticketId), payload.text, {
      skipConversation: !!meta,
    })
    if (meta?.emitMainCard) {
      emitMainTaskCardForReport(c, payload.ticketId, { meta })
    }
    journal(
      c,
      'report.delivered',
      { ticketId: payload.ticketId },
      { reportId: payload.reportId, via: 'fallback' },
    )
  })
}

// emit / later from a report go out after this transaction (the Source path opens its own).
function requestFollowOn(
  c: Ctx,
  ticketId: string,
  assignmentId: string,
  report: Report,
  channel: ChannelAddress,
) {
  if (report.emit?.length) {
    const depth = runDepth(c, assignmentId) + 1
    for (const e of report.emit)
      enqueueEffect(c, 'internal', {
        source: 'internal',
        kind: 'emit',
        ticketId,
        channel,
        depth,
        ...e,
      })
  }
  const l = report.later
  if (l) {
    const at = l.at ? Date.parse(l.at) : c.now() + l.after_seconds! * 1000
    // One reminder per key: a newer one replaces the pending one.
    cancelPendingLaterEffect(c.db, ticketId, l.key)
    addSubscription(c.db, ticketId, laterThread(ticketId))
    // The reminder wakes a run at this run's depth, so setting one cannot restart a chain.
    enqueueEffect(
      c,
      'internal',
      {
        source: 'internal',
        kind: 'later',
        ticketId,
        channel,
        key: l.key,
        about: l.about,
        at,
        depth: runDepth(c, assignmentId),
      },
      at,
    )
    journal(c, 'later.scheduled', { ticketId }, { key: l.key, at })
  }
}

// A person's message was handed to a run after the previous result: they get an answer whatever
// the rule's tell (also when the message came in while that previous run was still going).
export function personWaiting(c: Ctx, ticketId: string): boolean {
  const prevRowid = getPreviousReadyAssignmentRowid(c.db, ticketId)
  return hasHumanInputAfterAssignmentRowid(c.db, ticketId, prevRowid ?? 0)
}

export function renderDeliverable(d: Deliverable): string {
  return [
    ...(d.title ? [`# ${d.title}`] : []),
    d.body,
    ...(d.links?.length ? [d.links.map((l) => `- ${l}`).join('\n')] : []),
  ].join('\n\n')
}

function resolveArtifact(c: Ctx, url: string): Omit<FollowedThread, 'closed'> | null {
  for (const src of c.sources.values()) {
    const found = src.resolveArtifact(url)
    if (found) return found
  }
  return c.resolveDynamicArtifact?.(url) ?? null
}

// §10 cross review: a fresh session of the review class reads the PR. Its verdict either hands
// the Ticket to a person or sends the findings back to the author.
// Work done in place (no PR) is reviewed in the writer's workspace, on the same Node.
function requestReview(c: Ctx, ticketId: string, authorReport: Report) {
  const pr = openPr(c, ticketId)
  const ref = pr || `superagent://${ticketId}`
  const round = reviewRounds(c, ticketId) + 1
  const prompt = [
    `Review ${pr ? `the pull request ${pr}` : 'the changes in the current directory'} for ticket ${ticketId} (review round ${round} of ${c.settings.review!.maxRounds}).`,
    pr
      ? 'Read the diff and run the checks you need, but do not change code or push.'
      : 'Read the changes and run the checks you need, but do not change any file.',
    'Only raise problems that would really cause errors or break the request; skip style preferences.',
    'Report status "ready" with "verdict": "approve" if it can go to a person, or "changes" with concrete findings in "summary".',
  ].join('\n')
  const context = authorReport.summary
    ? [
        {
          source: 'superagent',
          author: 'author agent',
          url: ref,
          title: 'What the author says it did',
          text: authorReport.summary,
        },
      ]
    : []
  const reviewId = createAssignment(c, ticketId, prompt, context, {
    cause: 'review',
    role: 'review',
  })
  // A review nobody can take (no reviewer, or the workspace's Node is gone) must not wait forever.
  enqueueEffect(
    c,
    'review_deadline',
    { ticketId, assignmentId: reviewId },
    c.now() + c.timing.unplacedAfterMs,
  )
  journal(c, 'review.requested', { ticketId }, { round, pr })
}

function applyVerdict(
  c: Ctx,
  ticketId: string,
  assignmentId: string,
  report: Report,
  reportId: number,
) {
  const round = reviewRounds(c, ticketId)
  const max = c.settings.review?.maxRounds ?? 1
  const verdict = report.verdict ?? 'approve'
  journal(c, 'review.verdict', { ticketId, assignmentId }, { round, verdict })
  const pr = openPr(c, ticketId)
  const ref = pr || `superagent://${ticketId}`
  const channel = ticketChannel(c, ticketId)
  if (verdict === 'approve') {
    const rounds = round === 1 ? '1 round' : `${round} rounds`
    // In place, the writer wraps up once this review run ends (startWrapUp).
    if (!pr)
      return enqueueReply(c, ticketId, channel, `Reviewed by an agent (${rounds}); finishing up.`)
    const prReviewText = [
      `Ready for review: ${pr}`,
      `Reviewed by an agent (${rounds}).`,
      report.summary ?? '',
    ]
      .join('\n\n')
      .trim()
    speak(c, ticketId, channel, reportId, prReviewText, {
      speaker: 'router',
      author: 'router',
      status: 'ready',
      event: 'ready',
      verdict: 'approve',
      links: pr ? [pr] : undefined,
      needsPerson: true,
      phaseHint: 'person/review',
      rawText: prReviewText,
      emitMainCard: true,
    })
    return
  }
  if (round >= max) {
    const exhaustedText = [
      ...(pr ? [`Ready for review: ${pr}`] : []),
      `The agent reviewer still requests changes after ${round} review rounds; please decide. Last findings:`,
      report.summary ?? '',
    ]
      .join('\n\n')
      .trim()
    speak(c, ticketId, channel, reportId, exhaustedText, {
      speaker: 'router',
      author: 'router',
      status: 'ready',
      event: 'blocked',
      verdict: 'changes',
      links: pr ? [pr] : undefined,
      needsPerson: true,
      phaseHint: 'person/review',
      rawText: exhaustedText,
      emitMainCard: true,
    })
    return
  }
  // Delivered when the review run ends, resuming the author's session (startFollowUp).
  insertTicketInput(c.db, ticketId, null, {
    source: 'superagent',
    author: `agent reviewer (round ${round})`,
    url: ref,
    title: 'Review findings',
    text: report.summary ?? '',
  })
}

// After an approving review of work done in place, the writer's session gets one more turn to
// finish: commit, push where that is how the work is delivered, remove scratch files. Its ready
// report then ends the Ticket. Called when the review run ends.
export function startWrapUp(
  c: Ctx,
  ticketId: string,
  reviewId: string,
  resumeRef?: string,
): boolean {
  const r = getAssignmentStatusAndRole(c.db, reviewId)!
  // Work that went out as a PR after all is the PR's business, not a wrap-up's.
  if (
    r.role !== 'review' ||
    !ticketPlacement(c, ticketId)?.inPlace ||
    openPr(c, ticketId) ||
    !approved(c, ticketId)
  )
    return false
  const prompt = [
    `The review approved your work on ticket ${ticketId}. Finish it now:`,
    '- if the current directory is a git repository, commit the change; push it if the request asked for that and there is a remote;',
    '- remove temporary files you created that are not part of the result.',
    'Then report status "ready" with the final summary for the person who asked.',
  ].join('\n')
  createAssignment(c, ticketId, prompt, [], {
    resumeRef: resumeRef ?? writerSession(c, ticketId),
    cause: 'wrapup',
  })
  return true
}

// The latest verdict approved, and nobody has asked for more since: a ready report now is the
// wrap-up's, not new work to review. A review resumed after a restart may give no verdict of its
// own; the one it gave before still stands.
function approved(c: Ctx, ticketId: string): boolean {
  const review = getLatestReviewVerdict(c.db, ticketId)
  if (!review || review.report.verdict === 'changes') return false
  return !hasTriggeredInputAfterAssignmentRowid(c.db, ticketId, review.assignmentRowid)
}

// The run never started: stop waiting for it and let the asker decide (reply to try again,
// or close). Why no Profile could take it comes from the last placement attempt.
export async function runReviewDeadline(
  c: Ctx,
  payload: { ticketId: string; assignmentId: string },
) {
  tx(c.db, () => {
    const a = getAssignmentStatusAndRole(c.db, payload.assignmentId)
    if (a?.status !== 'pending' || !liveTicket(c, payload.ticketId)) return
    markAssignmentEnded(c.db, payload.assignmentId, 'unplaced', null)
    enqueueEffect(c, 'cancel', { assignmentId: payload.assignmentId })
    const waiting = getLatestPlacementWaitingData(c.db, payload.assignmentId)
    const all = [...new Set((waiting?.rejected ?? []).map((r) => r.reason))]
    const reasons = all.length > 1 ? all.filter((r) => r !== 'class_not_satisfied') : all
    const review = a.role === 'review'
    if (c.roles.length > 0 && review) {
      c.hooks?.handleReviewWorkerUnplaced?.(c, payload.ticketId, payload.assignmentId, reasons)
      notePhase(c, payload.ticketId)
      return
    }
    journal(
      c,
      review ? 'review.unplaced' : 'assignment.unplaced',
      { ticketId: payload.ticketId, assignmentId: payload.assignmentId },
      { reasons },
    )
    const why = reasons.length ? ` (${reasons.join(', ')})` : ''
    const msg = review
      ? `No reviewer could take the review of ${payload.ticketId}${why}. The work is done but unreviewed. Reply to try again once a reviewer is available, or close the ticket.`
      : `No profile on this machine may take ${payload.ticketId}${why}. Update worker settings or reply to try again.`
    const hasRole = !!ticketPlacement(c, payload.ticketId)?.role
    enqueueReply(c, payload.ticketId, ticketChannel(c, payload.ticketId), msg, {
      skipConversation: hasRole,
    })
    if (hasRole) {
      appendConversation(
        c.db,
        c.now,
        {
          speaker: 'router',
          author: 'router',
          ticketId: payload.ticketId,
          origin: 'system',
          originMeta: { sourceKind: 'system', ticketId: payload.ticketId },
          status: 'blocked',
          text: msg,
        },
        c.notifyChange,
      )
    }
    notePhase(c, payload.ticketId)
  })
}

// Rounds that reached a verdict.
function reviewRounds(c: Ctx, ticketId: string): number {
  return countCompletedReviewRounds(c.db, ticketId)
}

export function openPr(c: Ctx, ticketId: string): string {
  const follows = ticketFollows(c, ticketId)
  return (follows.filter((f) => !f.closed).at(-1) ?? follows.at(-1))?.url ?? ''
}
