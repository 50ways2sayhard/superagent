// Universal `SessionNotice` delivery (Triage-First), zero-token `mcp_poll` watch execution,
// webhook watch matching, and `scheduled_wakeup` firing.
import { randomUUID } from 'node:crypto'
import type { Trigger } from '../../domain/trigger.ts'
import type {
  NormalizedWebhookEvent,
  SessionTarget,
  WebhookDefaultTarget,
} from '../../domain/integration.ts'
import { activeAssignment, deliverFollowUp } from '../engine/assignments.ts'
import { enqueueEffect, liveTicket, notePhase, type Ctx } from '../engine/context.ts'
import { EFFECT_PRIORITY } from '../repos/effects.ts'
import { getPlanById } from '../repos/plans.ts'
import {
  findNoticeByDedupe,
  getSessionNoticeById,
  insertSessionNotice,
  listSessionNotices,
  updateSessionNoticeStatus,
  type SessionNoticeRecord,
  type SessionNoticeStatus,
} from '../repos/notices.ts'
import { insertTicketInput } from '../repos/tickets.ts'
import { insertTriggerRow } from '../repos/triggers.ts'
import {
  cancelActiveWatchesForIntegration,
  cancelActiveWatchesForOwner,
  cancelExternalWatchById,
  countExternalWatches,
  getExternalWatchById,
  insertExternalWatch,
  listActiveWebhookWatches,
  listDueMcpWatches,
  listExternalWatches,
  updateExternalWatchPollState,
  type ExternalWatchRecord,
  type McpPollWatchSpec,
  type WatchCondition,
  type WatchMode,
  type WatchOwnerKind,
  type WatchTriggerMode,
  type WebhookWatchSpec,
} from '../repos/watches.ts'
import { appendConversation } from '../store/conversation.ts'
import { tx } from '../store/db.ts'
import { journal } from '../store/journal.ts'
import { enqueuePlanCard } from '../store/plan-state.ts'
import {
  MAX_NOTICE_BODY_CHARS,
  MAX_NOTICE_DEPTH,
  MAX_NOTICE_TITLE_CHARS,
  MAX_NOTICE_TOPIC_CHARS,
  isSameSessionTarget,
  sanitizeNoticeText,
  sessionTargetKey,
} from '../services/notices.ts'
import {
  evaluateWatchCondition,
  extractMcpResultValue,
  matchWebhookWatch,
} from '../services/watch-eval.ts'
import {
  bumpAutoWakeupChain,
  cancelPendingWakeupById,
  cancelPendingWakeupByKey,
  cancelPendingWakeupsForOwner,
  countScheduledWakeups,
  listDueWakeups,
  listScheduledWakeups,
  markWakeupFired,
  scheduleWakeupInTx,
  type ScheduledWakeupRecord,
  type WakeupOwnerKind,
} from '../services/wakeups.ts'

export interface DeliverNoticeInput {
  target: SessionTarget
  sourceKind: string
  sourceRef?: string
  sender: string
  senderTarget?: SessionTarget
  topic: string
  title: string
  body: string
  meta?: Record<string, unknown>
  dedupeKey?: string
  depth?: number
}

export type DeliverNoticeResult =
  | { ok: true; notice: SessionNoticeRecord; deduped?: boolean }
  | { ok: false; status: number; error: string }

function planIsDeliverable(c: Ctx, planId: number): boolean {
  const row = getPlanById(c.db, planId)
  if (!row) return false
  // 4:completed, 5:cancelled, 6:archived
  return row.status !== 4 && row.status !== 5 && row.status !== 6
}

export function deliverSessionNotice(
  c: Ctx,
  input: DeliverNoticeInput,
  kick?: () => void,
): DeliverNoticeResult {
  const depth = input.depth ?? 0
  if (depth > MAX_NOTICE_DEPTH) {
    journal(c, 'notice.rejected', {}, { reason: 'max_depth', sourceKind: input.sourceKind, depth })
    return {
      ok: false,
      status: 429,
      error: `notice chain depth exceeded max (${MAX_NOTICE_DEPTH})`,
    }
  }
  if (isSameSessionTarget(input.senderTarget, input.target)) {
    return { ok: false, status: 400, error: 'a session cannot notify itself via notify_session' }
  }
  if (input.target.kind === 'plan' && !planIsDeliverable(c, input.target.planId)) {
    return { ok: false, status: 409, error: `plan #${input.target.planId} is not active` }
  }
  if (input.target.kind === 'ticket' && !liveTicket(c, input.target.ticketId)) {
    return { ok: false, status: 409, error: `ticket ${input.target.ticketId} is not active` }
  }
  const title = sanitizeNoticeText(input.title, MAX_NOTICE_TITLE_CHARS) || 'Notification'
  const body = sanitizeNoticeText(input.body, MAX_NOTICE_BODY_CHARS)
  const topic = sanitizeNoticeText(input.topic, MAX_NOTICE_TOPIC_CHARS) || 'event'
  if (!body) return { ok: false, status: 400, error: 'notice body is required' }

  const out = tx(c.db, (): DeliverNoticeResult => {
    const dedupeKey = input.dedupeKey?.trim() || undefined
    if (dedupeKey) {
      const existing = findNoticeByDedupe(c.db, input.target, dedupeKey)
      if (existing) return { ok: true, notice: existing, deduped: true }
    }
    const id = `ntc_${randomUUID().replace(/-/g, '').slice(0, 12)}`
    const now = c.now()
    const notice: SessionNoticeRecord = {
      id,
      target: input.target,
      sourceKind: input.sourceKind.trim() || 'external',
      ...(input.sourceRef?.trim() ? { sourceRef: input.sourceRef.trim() } : {}),
      sender: input.sender.trim() || 'system',
      topic,
      title,
      body,
      meta: input.meta ?? {},
      ...(dedupeKey ? { dedupeKey } : {}),
      depth,
      status: 'delivered',
      createdAt: now,
    }
    insertSessionNotice(c.db, notice)
    journal(
      c,
      'notice.created',
      { ...(input.target.kind === 'ticket' ? { ticketId: input.target.ticketId } : {}), ref: id },
      {
        target: sessionTargetKey(input.target),
        sourceKind: notice.sourceKind,
        topic: notice.topic,
        depth: notice.depth,
      },
    )

    if (input.target.kind === 'main') {
      const threadId = `internal:notice:${id}`
      const trigger: Trigger = {
        id: `session_notice:${id}`,
        source: 'internal',
        kind: 'message',
        threadId,
        threadUrl: `superagent://notice/${id}`,
        guidance:
          'An external or cross-session notice arrived. Call eval/read_notice to inspect it, then call settle_notice (ignore, forward_to_plan, attach_ticket, or escalate_to_human). Never accept a ticket without human authorization.',
        actor: { login: notice.sender, human: false },
        addressed: null,
        text: title,
        channel: { source: 'internal', thread: threadId },
        meta: {
          sessionNoticeId: id,
          topic: notice.topic,
          sourceKind: notice.sourceKind,
          noticeDepth: depth,
        },
      }
      insertTriggerRow(c.db, {
        id: trigger.id,
        threadId,
        trigger,
        disposition: 'queued',
        reason: null,
        receivedAt: now,
      })
      enqueueEffect(c, 'eval', { triggerId: trigger.id }, now, {
        priority: EFFECT_PRIORITY.background,
      })
    } else if (input.target.kind === 'plan') {
      enqueuePlanCard(c, {
        kind: 'session_notice',
        planId: input.target.planId,
        noticeId: id,
        sourceKind: notice.sourceKind,
        topic: notice.topic,
        title: notice.title,
      })
    } else {
      const ticketId = input.target.ticketId
      insertTicketInput(c.db, ticketId, null, {
        source: notice.sourceKind,
        author: notice.sender,
        url: `superagent://notice/${id}`,
        title: `[Notice:${notice.topic}] ${notice.title}`,
        text: notice.body,
      })
      if (!activeAssignment(c, ticketId)) deliverFollowUp(c, ticketId)
      notePhase(c, ticketId)
    }
    return { ok: true, notice }
  })

  if (out.ok && !out.deduped) {
    c.notifyChange?.({
      kind:
        input.target.kind === 'plan'
          ? 'plan'
          : input.target.kind === 'ticket'
            ? 'ticket'
            : 'conversation',
      ...(input.target.kind === 'plan' ? { planId: input.target.planId } : {}),
      ...(input.target.kind === 'ticket' ? { ticketId: input.target.ticketId } : {}),
    })
    kick?.()
  }
  return out
}

export function settleNotice(
  c: Ctx,
  noticeId: string,
  status: Extract<SessionNoticeStatus, 'handled' | 'ignored' | 'escalated' | 'failed'>,
  note?: string,
): SessionNoticeRecord | null {
  const existing = getSessionNoticeById(c.db, noticeId)
  if (!existing) return null
  tx(c.db, () => {
    updateSessionNoticeStatus(c.db, noticeId, status, { note, settledAt: c.now() })
    journal(
      c,
      'notice.settled',
      { ref: noticeId },
      { status, target: sessionTargetKey(existing.target) },
    )
  })
  return getSessionNoticeById(c.db, noticeId)
}

export function settleNoticeFallback(c: Ctx, noticeId: string, reason: string): void {
  const notice = getSessionNoticeById(c.db, noticeId)
  if (
    !notice ||
    notice.status === 'handled' ||
    notice.status === 'ignored' ||
    notice.status === 'escalated'
  )
    return
  updateSessionNoticeStatus(c.db, noticeId, 'escalated', { note: reason, settledAt: c.now() })
  appendConversation(
    c.db,
    c.now,
    {
      speaker: 'router',
      author: 'router',
      origin: 'system',
      originMeta: { sourceKind: 'system', noticeId },
      to: 'main',
      status: 'waiting',
      text: `收到外部通知「${notice.title}」（${notice.topic}），但主会话未能自动处置（${reason}），请查看：\n\n${notice.body.slice(0, 600)}`,
    },
    c.notifyChange,
  )
}

export interface CreateWatchInput {
  ownerKind: WatchOwnerKind
  ownerId: string
  target: SessionTarget
  integrationId: string
  mode: WatchMode
  label: string
  spec: McpPollWatchSpec | WebhookWatchSpec
  triggerMode?: WatchTriggerMode
  intervalSec?: number
  createdBy: string
}

export function createExternalWatch(
  c: Ctx,
  input: CreateWatchInput,
): { ok: true; watch: ExternalWatchRecord } | { ok: false; error: string } {
  const integrationId = input.integrationId.trim().toLowerCase()
  if (!integrationId) return { ok: false, error: 'integrationId is required' }
  const intg = c.integrations?.get(integrationId)
  if (c.integrations && !intg) {
    return {
      ok: false,
      error: `integration "${integrationId}" not found; configure it in Settings -> MCP / Plugins`,
    }
  }
  if (intg && !intg.enabled) {
    return {
      ok: false,
      error: `integration "${integrationId}" is disabled; request access via request_mcp_access or enable it in Settings -> MCP / Plugins`,
    }
  }
  if (input.mode === 'mcp_poll' && intg && intg.kind !== 'mcp') {
    return { ok: false, error: `integration "${integrationId}" is not an MCP server` }
  }
  if (input.mode === 'webhook' && intg && intg.kind !== 'plugin') {
    return { ok: false, error: `integration "${integrationId}" is not a plugin integration` }
  }
  const intervalSec = Math.max(15, Math.min(3600, Math.round(input.intervalSec ?? 60)))
  const now = c.now()
  const watch: ExternalWatchRecord = {
    id: `wch_${randomUUID().replace(/-/g, '').slice(0, 12)}`,
    ownerKind: input.ownerKind,
    ownerId: input.ownerId,
    target: input.target,
    integrationId,
    mode: input.mode,
    label: input.label.trim().slice(0, 160) || `${integrationId} watch`,
    spec: input.spec,
    triggerMode: input.triggerMode ?? 'once',
    status: 'active',
    intervalSec,
    ...(input.mode === 'mcp_poll' ? { nextPollAt: now } : {}),
    createdBy: input.createdBy,
    createdAt: now,
  }
  tx(c.db, () => {
    insertExternalWatch(c.db, watch)
    journal(
      c,
      'watch.created',
      { ref: watch.id, ...(input.ownerKind === 'ticket' ? { ticketId: input.ownerId } : {}) },
      {
        integrationId,
        mode: watch.mode,
        triggerMode: watch.triggerMode,
        target: sessionTargetKey(watch.target),
      },
    )
  })
  c.notifyChange?.({
    kind: 'watches',
    ...(input.ownerKind === 'plan' ? { planId: Number(input.ownerId) } : {}),
    ...(input.ownerKind === 'ticket' ? { ticketId: input.ownerId } : {}),
  })
  return { ok: true, watch }
}

async function withTimeout<T>(promise: Promise<T>, timeoutMs: number, message: string): Promise<T> {
  if (!(timeoutMs > 0)) return promise
  let timer: NodeJS.Timeout | undefined
  try {
    return await Promise.race([
      promise,
      new Promise<never>((_resolve, reject) => {
        timer = setTimeout(() => reject(new Error(message)), timeoutMs)
      }),
    ])
  } finally {
    if (timer) clearTimeout(timer)
  }
}

export async function pollDueWatches(
  c: Ctx,
  opts?: {
    forceAll?: boolean
    integrationId?: string
    kick?: () => void
    concurrency?: number
    timeoutMs?: number
  },
): Promise<{ checked: number; triggered: number; errors: number }> {
  if (!c.integrations) return { checked: 0, triggered: 0, errors: 0 }
  const integrations = c.integrations
  const now = c.now()
  const due = opts?.forceAll
    ? listExternalWatches(c.db, {
        status: 'active',
        mode: 'mcp_poll',
        ...(opts.integrationId ? { integrationId: opts.integrationId } : {}),
      })
    : listDueMcpWatches(c.db, now, 20)

  const candidates = opts?.integrationId
    ? due.filter((w) => w.integrationId === opts.integrationId)
    : due
  if (candidates.length === 0) return { checked: 0, triggered: 0, errors: 0 }

  const concurrency = Math.max(1, Math.floor(opts?.concurrency ?? c.timing.watchConcurrency ?? 4))
  const timeoutMs = opts?.timeoutMs ?? c.timing.watchTimeoutMs ?? 15_000

  let checked = 0
  let triggered = 0
  let errors = 0
  let cursor = 0

  const pollOne = async (w: ExternalWatchRecord): Promise<void> => {
    if (w.ownerKind === 'plan' && !planIsDeliverable(c, Number(w.ownerId))) {
      tx(c.db, () => cancelExternalWatchById(c.db, w.id))
      return
    }
    if (w.ownerKind === 'ticket' && !liveTicket(c, w.ownerId)) {
      tx(c.db, () => cancelExternalWatchById(c.db, w.id))
      return
    }
    const spec = w.spec as McpPollWatchSpec
    checked++
    try {
      const result = await withTimeout(
        integrations.callMcpTool(w.integrationId, spec.tool, spec.arguments ?? {}, {
          readOnly: true,
          ...(timeoutMs > 0 ? { timeoutMs } : {}),
        }),
        timeoutMs,
        `MCP watch ${w.id} (${w.integrationId}.${spec.tool}) timed out after ${timeoutMs}ms`,
      )
      if (result.isError) {
        throw new Error(result.rawText.slice(0, 300) || `MCP tool ${spec.tool} returned error`)
      }
      const value = extractMcpResultValue(result, spec.extractPath)
      const evalRes = evaluateWatchCondition(value, spec.condition, spec.expected, w.lastValueHash)
      const pollAt = c.now()
      const nextPollAt = pollAt + w.intervalSec * 1000
      if (evalRes.matched) {
        triggered++
        const nextStatus = w.triggerMode === 'once' ? 'triggered' : 'active'
        tx(c.db, () => {
          updateExternalWatchPollState(c.db, w.id, {
            lastPollAt: pollAt,
            nextPollAt: nextStatus === 'active' ? nextPollAt : null,
            lastValueHash: evalRes.valueHash,
            lastError: null,
            status: nextStatus,
            triggeredAt: pollAt,
          })
          journal(
            c,
            'watch.triggered',
            { ref: w.id },
            { integrationId: w.integrationId, condition: spec.condition },
          )
        })
        deliverSessionNotice(
          c,
          {
            target: w.target,
            sourceKind: 'mcp_watch',
            sourceRef: w.id,
            sender: `watch:${w.integrationId}`,
            topic: `watch:${w.integrationId}`,
            title: `监听触发：${w.label}`,
            body: `监听 ${w.label}（${w.integrationId}.${spec.tool}）已命中条件 ${spec.condition}${spec.expected !== undefined ? ` "${spec.expected}"` : ''}。\n当前提取值：${evalRes.valuePreview}\n原始响应摘要：\n${result.rawText.slice(0, 2000)}`,
            meta: {
              watchId: w.id,
              integrationId: w.integrationId,
              tool: spec.tool,
              valueHash: evalRes.valueHash,
            },
            dedupeKey: `watch:${w.id}:${evalRes.valueHash}:${w.triggerMode === 'once' ? 'once' : Math.floor(pollAt / 1000)}`,
          },
          opts?.kick,
        )
        c.notifyChange?.({
          kind: 'watches',
          ...(w.ownerKind === 'plan' ? { planId: Number(w.ownerId) } : {}),
          ...(w.ownerKind === 'ticket' ? { ticketId: w.ownerId } : {}),
        })
      } else {
        tx(c.db, () => {
          updateExternalWatchPollState(c.db, w.id, {
            lastPollAt: pollAt,
            nextPollAt,
            lastValueHash: evalRes.valueHash,
            lastError: null,
          })
        })
      }
    } catch (e) {
      errors++
      const msg = e instanceof Error ? e.message : String(e)
      const pollAt = c.now()
      const backoffMs = Math.min(w.intervalSec * 4, 600) * 1000
      tx(c.db, () => {
        updateExternalWatchPollState(c.db, w.id, {
          lastPollAt: pollAt,
          nextPollAt: pollAt + Math.max(backoffMs, 30_000),
          lastError: msg.slice(0, 300),
        })
        journal(c, 'watch.poll_error', { ref: w.id }, { integrationId: w.integrationId })
      })
    }
  }

  const workerCount = Math.min(concurrency, candidates.length)
  const workers = Array.from({ length: workerCount }, async () => {
    for (;;) {
      const idx = cursor++
      if (idx >= candidates.length) return
      await pollOne(candidates[idx])
    }
  })
  await Promise.all(workers)

  return { checked, triggered, errors }
}

export function handleIncomingWebhookEvent(
  c: Ctx,
  integrationId: string,
  defaultTarget: WebhookDefaultTarget | undefined,
  ev: NormalizedWebhookEvent,
  kick?: () => void,
): { matched: number; disposition: string } {
  const watches = listActiveWebhookWatches(c.db, integrationId)
  const hits = watches.filter((w) => matchWebhookWatch(w.spec as WebhookWatchSpec, ev))
  const now = c.now()

  if (hits.length > 0) {
    for (const w of hits) {
      const nextStatus = w.triggerMode === 'once' ? 'triggered' : 'active'
      tx(c.db, () => {
        updateExternalWatchPollState(c.db, w.id, {
          lastPollAt: now,
          nextPollAt: null,
          lastError: null,
          status: nextStatus,
          triggeredAt: now,
        })
        journal(
          c,
          'watch.triggered',
          { ref: w.id },
          { integrationId, eventType: ev.eventType, mode: 'webhook' },
        )
      })
      deliverSessionNotice(
        c,
        {
          target: w.target,
          sourceKind: 'webhook',
          sourceRef: w.id,
          sender: `webhook:${integrationId}`,
          topic: ev.eventType,
          title: ev.title,
          body: `${ev.summary}\n${ev.artifactRef ? `对象：${ev.artifactRef}\n` : ''}${ev.actor ? `操作者：${ev.actor}\n` : ''}`,
          meta: {
            watchId: w.id,
            integrationId,
            preset: ev.preset,
            eventType: ev.eventType,
            ...(ev.artifactRef ? { artifactRef: ev.artifactRef } : {}),
            ...(ev.threadId ? { threadId: ev.threadId } : {}),
            ...(ev.merged ? { merged: true } : {}),
          },
          dedupeKey: `${ev.dedupeKey}:watch:${w.id}`,
        },
        kick,
      )
      c.notifyChange?.({
        kind: 'watches',
        ...(w.ownerKind === 'plan' ? { planId: Number(w.ownerId) } : {}),
        ...(w.ownerKind === 'ticket' ? { ticketId: w.ownerId } : {}),
      })
    }
    return { matched: hits.length, disposition: 'watch_triggered' }
  }

  const dt = defaultTarget
  if (!dt || dt.kind === 'watches_only') {
    journal(
      c,
      'webhook.filtered',
      {},
      { integrationId, eventType: ev.eventType, reason: 'watches_only' },
    )
    return { matched: 0, disposition: 'filtered' }
  }

  const target: SessionTarget =
    dt.kind === 'plan' && dt.planId
      ? { kind: 'plan', planId: dt.planId }
      : dt.kind === 'ticket' && dt.ticketId
        ? { kind: 'ticket', ticketId: dt.ticketId }
        : { kind: 'main' }
  const res = deliverSessionNotice(
    c,
    {
      target,
      sourceKind: 'webhook',
      sourceRef: integrationId,
      sender: `webhook:${integrationId}`,
      topic: ev.eventType,
      title: ev.title,
      body: `${ev.summary}\n${ev.artifactRef ? `对象：${ev.artifactRef}\n` : ''}${ev.actor ? `操作者：${ev.actor}\n` : ''}`,
      meta: {
        integrationId,
        preset: ev.preset,
        eventType: ev.eventType,
        ...(ev.artifactRef ? { artifactRef: ev.artifactRef } : {}),
        ...(ev.threadId ? { threadId: ev.threadId } : {}),
        ...(ev.merged ? { merged: true } : {}),
      },
      dedupeKey: ev.dedupeKey,
    },
    kick,
  )
  return { matched: 0, disposition: res.ok ? 'delivered' : 'rejected' }
}

export function sweepDueWakeups(c: Ctx, kick?: () => void): number {
  const now = c.now()
  const due = listDueWakeups(c.db, now, 50)
  if (due.length === 0) return 0
  let fired = 0
  for (const w of due) {
    if (w.ownerKind === 'plan' && !planIsDeliverable(c, Number(w.ownerId))) {
      tx(c.db, () => cancelPendingWakeupById(c.db, w.id))
      continue
    }
    if (w.ownerKind === 'ticket' && !liveTicket(c, w.ownerId)) {
      tx(c.db, () => cancelPendingWakeupById(c.db, w.id))
      continue
    }
    const ok = tx(c.db, () => {
      if (!markWakeupFired(c.db, w.id, now)) return false
      bumpAutoWakeupChain(c.db, w.ownerKind, w.ownerId)
      journal(
        c,
        'wakeup.fired',
        { ref: w.id, ...(w.ownerKind === 'ticket' ? { ticketId: w.ownerId } : {}) },
        { ownerKind: w.ownerKind, ownerId: w.ownerId, key: w.wakeKey, chain: w.autoChainCount },
      )
      return true
    })
    if (!ok) continue
    fired++
    const target: SessionTarget =
      w.ownerKind === 'plan'
        ? { kind: 'plan', planId: Number(w.ownerId) }
        : { kind: 'ticket', ticketId: w.ownerId }
    deliverSessionNotice(
      c,
      {
        target,
        sourceKind: 'scheduled_wakeup',
        sourceRef: w.id,
        sender: 'scheduler',
        topic: `wakeup:${w.wakeKey}`,
        title: `定时复查：${w.wakeKey}`,
        body: w.about,
        meta: { wakeupId: w.id, key: w.wakeKey, autoChainCount: w.autoChainCount },
        dedupeKey: `wakeup:${w.id}`,
      },
      kick,
    )
    c.notifyChange?.({
      kind: 'watches',
      ...(w.ownerKind === 'plan' ? { planId: Number(w.ownerId) } : {}),
      ...(w.ownerKind === 'ticket' ? { ticketId: w.ownerId } : {}),
    })
  }
  return fired
}

export {
  cancelActiveWatchesForIntegration,
  cancelActiveWatchesForOwner,
  cancelExternalWatchById,
  cancelPendingWakeupById,
  cancelPendingWakeupByKey,
  cancelPendingWakeupsForOwner,
  countExternalWatches,
  countScheduledWakeups,
  getExternalWatchById,
  getSessionNoticeById,
  listExternalWatches,
  listScheduledWakeups,
  listSessionNotices,
  scheduleWakeupInTx,
  type ExternalWatchRecord,
  type McpPollWatchSpec,
  type ScheduledWakeupRecord,
  type WakeupOwnerKind,
  type WatchCondition,
  type WatchTriggerMode,
  type WebhookWatchSpec,
}
