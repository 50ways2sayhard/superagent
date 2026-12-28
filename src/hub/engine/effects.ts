// Effects and Outbox execution (§12 L1): run what the Engine persisted, after commit, with
// backoff on transient failures.
import { randomUUID } from 'node:crypto'
import type { ChannelAddress } from '../../domain/trigger.ts'
import {
  appendConversation,
  buildTaskCard,
  oneLineReceiptSummary,
  planConversationScope,
} from '../store/conversation.ts'
import { notePhase, resolveSource, ticketChannel, ticketPlacement, type Ctx } from './context.ts'
import { journal } from '../store/journal.ts'
import { relayOriginKey, runRelayBatch } from './reports.ts'
import { hasRouterConversationMessage } from '../repos/conversations.ts'
import {
  EFFECT_PRIORITY,
  claimEffects,
  deferRelayEffects,
  hasDueHumanEffect,
  listDueEffects,
  listDueOutbox,
  markEffectDone,
  markEffectFailed,
  markOutboxFailed,
  markOutboxSent,
  releaseEffectClaims,
  renewEffectClaims,
  type DueEffectRow,
  type DueOutboxRow,
} from '../repos/effects.ts'
import { deleteState, getStateJson, setStateJson } from '../repos/kv.ts'
import { tx } from '../store/db.ts'
import { bindPlanThread } from '../store/plan-state.ts'

export type EffectHandler = (c: Ctx, payload: any) => Promise<void>
export type EffectGiveUpHandler = (c: Ctx, payload: any, err: unknown) => void

export interface ClaimedEffectWork {
  ids: number[]
  claimId: string
  effectKind: string
  isRelay: boolean
  payload?: string
  run: () => Promise<void>
}

export type ClaimNextEffectResult =
  | { kind: 'none' }
  | { kind: 'yielded_to_human' }
  | { kind: 'claimed'; work: ClaimedEffectWork }

export interface ClaimNextEffectOptions {
  only?: readonly string[]
  excludeKinds?: readonly string[]
  skipRelay?: boolean
  shouldSkip?: (e: DueEffectRow) => boolean
  respectHumanPriority?: boolean
  onGiveUp?: Record<string, EffectGiveUpHandler>
}

const RELAY_RATE_WINDOW_KEY = 'relay_rate_window'

interface RelayPayloadMeta {
  reportId?: number
  ticketId?: string
  enqueuedAt?: number
  urgent?: boolean
}

function parseRelayPayload(raw: string): RelayPayloadMeta {
  try {
    return JSON.parse(raw) as RelayPayloadMeta
  } catch {
    return {}
  }
}

function readActiveRateWindow(c: Ctx, now: number, windowMs: number): number[] {
  const raw = getStateJson<unknown>(c.db, RELAY_RATE_WINDOW_KEY)
  if (!Array.isArray(raw)) return []
  return raw.filter(
    (v): v is number => typeof v === 'number' && Number.isFinite(v) && v > now - windowMs,
  )
}

function recordRateWindowDelivery(c: Ctx, now: number, windowMs: number): void {
  const next = readActiveRateWindow(c, now, windowMs)
  next.push(now)
  setStateJson(c.db, RELAY_RATE_WINDOW_KEY, next)
}

function originKeyForRelay(c: Ctx, payload: RelayPayloadMeta): string {
  if (typeof payload.ticketId !== 'string' || !payload.ticketId) return 'unknown'
  try {
    return relayOriginKey(ticketChannel(c, payload.ticketId))
  } catch {
    return 'unknown'
  }
}

const MAX_HEARTBEAT_INTERVAL_MS = 2_147_483_647

function startEffectLeaseHeartbeat(
  c: Ctx,
  ids: readonly number[],
  claimId: string,
  leaseMs: number,
): () => void {
  if (!Number.isFinite(leaseMs) || leaseMs <= 0 || ids.length === 0) {
    return () => {}
  }
  const intervalMs = Math.min(MAX_HEARTBEAT_INTERVAL_MS, Math.max(1, Math.floor(leaseMs / 3)))
  let stopped = false
  const timer = setInterval(() => {
    if (stopped) return
    try {
      const renewed = tx(c.db, () => renewEffectClaims(c.db, ids, claimId, c.now() + leaseMs))
      if (renewed === 0) {
        stopped = true
        clearInterval(timer)
      }
    } catch {
      // Best-effort lease renewal; stop cleanly if DB is already closing.
      stopped = true
      clearInterval(timer)
    }
  }, intervalMs)
  timer.unref?.()
  return () => {
    stopped = true
    clearInterval(timer)
  }
}

function executeRelayBatchWork(
  c: Ctx,
  claimedBatch: { row: DueEffectRow; meta: RelayPayloadMeta }[],
  claimId: string,
  leaseMs: number,
  consumesRateSlot: boolean,
  rateLimitWindowMs: number,
  onGiveUp?: Record<string, EffectGiveUpHandler>,
): () => Promise<void> {
  const claimedIds = claimedBatch.map((r) => r.row.id)
  return async () => {
    let settled = false
    const stopHeartbeat = startEffectLeaseHeartbeat(c, claimedIds, claimId, leaseMs)
    try {
      const batchPayloads = claimedBatch.map(
        (r) =>
          JSON.parse(r.row.payload) as { reportId: number; ticketId: string; urgent?: boolean },
      )
      await runRelayBatch(c, batchPayloads)
      tx(c.db, () => {
        for (const r of claimedBatch) markEffectDone(c.db, r.row.id)
        if (consumesRateSlot) recordRateWindowDelivery(c, c.now(), rateLimitWindowMs)
      })
      settled = true
    } catch (err) {
      const msg = errorMessage(err)
      tx(c.db, () => {
        for (let i = 0; i < claimedBatch.length; i++) {
          const re = claimedBatch[i].row
          let payload: { reportId?: number; ticketId?: string } | undefined
          try {
            payload = JSON.parse(re.payload) as { reportId?: number; ticketId?: string }
          } catch {
            payload = undefined
          }
          const attempts = re.attempts + 1
          const giveUp = !isTransient(err) || attempts > c.timing.maxRetries
          markEffectFailed(c.db, re.id, {
            giveUp,
            attempts,
            nextAt: c.now() + backoff(attempts, 2_000, 60_000),
            lastError: msg,
          })
          journal(
            c,
            giveUp ? 'effect.gave_up' : 'effect.failed',
            {
              ref: re.id,
              ...(typeof payload?.ticketId === 'string' ? { ticketId: payload.ticketId } : {}),
            },
            { effect: re.kind, attempts, error: msg },
          )
          if (giveUp) onGiveUp?.[re.kind]?.(c, payload, err)
        }
      })
      settled = true
    } finally {
      stopHeartbeat()
      if (!settled) {
        try {
          releaseEffectClaims(c.db, claimedIds, claimId)
        } catch {
          // Best-effort lease release if DB is already closing.
        }
      }
    }
  }
}

function executeSingleEffectWork(
  c: Ctx,
  e: DueEffectRow,
  claimId: string,
  leaseMs: number,
  handlers: Record<string, EffectHandler>,
  rateLimitEnabled: boolean,
  rateLimitWindowMs: number,
  onGiveUp?: Record<string, EffectGiveUpHandler>,
): () => Promise<void> {
  return async () => {
    let settled = false
    let payload: any
    const stopHeartbeat = startEffectLeaseHeartbeat(c, [e.id], claimId, leaseMs)
    try {
      payload = JSON.parse(e.payload)
      const consumesRateSlot = e.kind === 'relay' && rateLimitEnabled && !payload?.urgent
      const handler = handlers[e.kind]
      if (!handler)
        throw Object.assign(new Error(`unknown effect kind: ${e.kind}`), { transient: false })
      await handler(c, payload)
      tx(c.db, () => {
        markEffectDone(c.db, e.id)
        if (consumesRateSlot) recordRateWindowDelivery(c, c.now(), rateLimitWindowMs)
        if (e.kind === 'role_card' && typeof payload?.ticketId === 'string')
          notePhase(c, payload.ticketId)
      })
      settled = true
    } catch (err) {
      const attempts = e.attempts + 1
      const giveUp = !isTransient(err) || attempts > c.timing.maxRetries
      const msg = errorMessage(err)
      tx(c.db, () => {
        markEffectFailed(c.db, e.id, {
          giveUp,
          attempts,
          nextAt: c.now() + backoff(attempts, 2_000, 60_000),
          lastError: msg,
        })
        journal(
          c,
          giveUp ? 'effect.gave_up' : 'effect.failed',
          {
            ref: e.id,
            ...(typeof payload?.triggerId === 'string' ? { triggerId: payload.triggerId } : {}),
            ...(typeof payload?.ticketId === 'string' ? { ticketId: payload.ticketId } : {}),
          },
          { effect: e.kind, attempts, error: msg },
        )
        if (giveUp) onGiveUp?.[e.kind]?.(c, payload, err)
      })
      settled = true
    } finally {
      stopHeartbeat()
      if (!settled) {
        try {
          releaseEffectClaims(c.db, [e.id], claimId)
        } catch {
          // Best-effort lease release if DB is already closing.
        }
      }
    }
  }
}

// Claim the next runnable effect (or same-origin relay batch) using short synchronous SQLite
// transactions, returning a lease-guarded async work unit to execute outside any lock.
export function claimNextEffect(
  c: Ctx,
  handlers: Record<string, EffectHandler>,
  opts: ClaimNextEffectOptions = {},
): ClaimNextEffectResult {
  const excludeSet = opts.excludeKinds?.length ? new Set(opts.excludeKinds) : undefined
  const rawDue = listDueEffects(c.db, c.now(), opts.only ? [...opts.only] : undefined)
  const due = rawDue.filter((e) => {
    if (excludeSet?.has(e.kind)) return false
    if (opts.skipRelay && (e.kind === 'relay' || e.kind === 'relay_deadline')) return false
    if (opts.shouldSkip?.(e)) return false
    return true
  })
  if (due.length === 0) return { kind: 'none' }

  const rateLimitMax = c.timing.relayRateLimitMax ?? 0
  const rateLimitWindowMs = c.timing.relayRateLimitWindowMs ?? 60_000
  const rateLimitEnabled = rateLimitMax > 0 && rateLimitWindowMs > 0
  const leaseMs = c.timing.effectLeaseMs ?? 5 * 60_000
  const checkHumanPriority = opts.respectHumanPriority ?? !opts.only

  const relayEffects = opts.skipRelay ? [] : due.filter((e) => e.kind === 'relay')
  const deferredIds = new Set<number>()
  const runnableRelays: { row: DueEffectRow; meta: RelayPayloadMeta }[] = []

  if (relayEffects.length > 0) {
    const busy = Boolean(c.mainSession.isBusy?.())
    const maxDefer = c.timing.relayMaxDeferMs ?? 60_000
    const deferredRelays: { id: number; reportId?: number }[] = []
    for (const re of relayEffects) {
      const parsed = parseRelayPayload(re.payload)
      const enqueuedAt = typeof parsed.enqueuedAt === 'number' ? parsed.enqueuedAt : c.now()
      if (busy && !parsed.urgent && c.now() - enqueuedAt < maxDefer) {
        deferredRelays.push({
          id: re.id,
          reportId: typeof parsed.reportId === 'number' ? parsed.reportId : undefined,
        })
        deferredIds.add(re.id)
      } else {
        runnableRelays.push({ row: re, meta: parsed })
      }
    }
    if (deferredRelays.length > 0) {
      const deferUntil = c.now() + 1_000
      const deadlineFloor = deferUntil + c.timing.relayWaitMs
      tx(c.db, () => {
        deferRelayEffects(c.db, deferredRelays, deferUntil, deadlineFloor)
      })
    }

    // Rolling rate-limit window on non-urgent relays (urgent relays NEVER wait).
    if (rateLimitEnabled) {
      const nonUrgent = runnableRelays.filter((r) => !r.meta.urgent)
      if (nonUrgent.length > 0) {
        const now = c.now()
        const recent = readActiveRateWindow(c, now, rateLimitWindowMs)
        if (recent.length >= rateLimitMax) {
          const oldest = Math.min(...recent)
          const deferUntil = Math.max(now + 1_000, oldest + rateLimitWindowMs)
          const deadlineFloor = deferUntil + c.timing.relayWaitMs
          const rateDeferred = nonUrgent.map((r) => ({
            id: r.row.id,
            reportId: typeof r.meta.reportId === 'number' ? r.meta.reportId : undefined,
          }))
          tx(c.db, () => {
            deferRelayEffects(c.db, rateDeferred, deferUntil, deadlineFloor)
            journal(
              c,
              'relay.rate_limited',
              {},
              {
                deferred: rateDeferred.length,
                windowCount: recent.length,
                limit: rateLimitMax,
                deferUntil,
              },
            )
          })
          for (const r of nonUrgent) deferredIds.add(r.row.id)
        }
      }
    }
  }

  const activeRunnableRelays = runnableRelays.filter((r) => !deferredIds.has(r.row.id))

  for (const e of due) {
    if (e.kind === 'relay') {
      if (deferredIds.has(e.id)) continue
      if (activeRunnableRelays.length >= 2) {
        const currentMeta = parseRelayPayload(e.payload)
        const origin = originKeyForRelay(c, currentMeta)
        const sameOrigin = activeRunnableRelays.filter(
          (r) => originKeyForRelay(c, r.meta) === origin,
        )
        if (sameOrigin.length >= 2) {
          const allBackground = sameOrigin.every(
            (r) => r.row.priority >= EFFECT_PRIORITY.background,
          )
          if (checkHumanPriority && allBackground && hasDueHumanEffect(c.db, c.now())) {
            journal(
              c,
              'effect.yielded_to_human',
              { ref: e.id },
              { effect: e.kind, batchSize: sameOrigin.length },
            )
            return { kind: 'yielded_to_human' }
          }
          const claimId = randomUUID()
          const nowForClaim = c.now()
          const claimedIdSet = new Set(
            tx(c.db, () =>
              claimEffects(
                c.db,
                sameOrigin.map((r) => r.row.id),
                claimId,
                nowForClaim,
                nowForClaim + leaseMs,
              ),
            ),
          )
          const claimedBatch = sameOrigin.filter((r) => claimedIdSet.has(r.row.id))
          if (claimedBatch.length === 0) continue
          const claimedIds = claimedBatch.map((r) => r.row.id)
          const consumesRateSlot = rateLimitEnabled && claimedBatch.some((r) => !r.meta.urgent)
          return {
            kind: 'claimed',
            work: {
              ids: claimedIds,
              claimId,
              effectKind: 'relay',
              isRelay: true,
              run: executeRelayBatchWork(
                c,
                claimedBatch,
                claimId,
                leaseMs,
                consumesRateSlot,
                rateLimitWindowMs,
                opts.onGiveUp,
              ),
            },
          }
        }
      }
    }

    if (
      checkHumanPriority &&
      e.priority >= EFFECT_PRIORITY.background &&
      hasDueHumanEffect(c.db, c.now())
    ) {
      journal(c, 'effect.yielded_to_human', { ref: e.id }, { effect: e.kind })
      return { kind: 'yielded_to_human' }
    }

    const claimId = randomUUID()
    const nowForClaim = c.now()
    const claimed = tx(c.db, () =>
      claimEffects(c.db, [e.id], claimId, nowForClaim, nowForClaim + leaseMs),
    )
    if (claimed.length === 0) continue

    return {
      kind: 'claimed',
      work: {
        ids: [e.id],
        claimId,
        effectKind: e.kind,
        isRelay: e.kind === 'relay',
        payload: e.payload,
        run: executeSingleEffectWork(
          c,
          e,
          claimId,
          leaseMs,
          handlers,
          rateLimitEnabled,
          rateLimitWindowMs,
          opts.onGiveUp,
        ),
      },
    }
  }

  return { kind: 'none' }
}

// `only`: run just these kinds and leave the rest due (the pause switch).
export async function runEffects(
  c: Ctx,
  handlers: Record<string, EffectHandler>,
  only?: string[],
  onGiveUp?: Record<string, EffectGiveUpHandler>,
): Promise<boolean> {
  const due = listDueEffects(c.db, c.now(), only)
  const relayEffects = due.filter((e) => e.kind === 'relay')
  const busy = Boolean(c.mainSession.isBusy?.())
  const maxDefer = c.timing.relayMaxDeferMs ?? 60_000
  const rateLimitMax = c.timing.relayRateLimitMax ?? 0
  const rateLimitWindowMs = c.timing.relayRateLimitWindowMs ?? 60_000
  const rateLimitEnabled = rateLimitMax > 0 && rateLimitWindowMs > 0
  const leaseMs = c.timing.effectLeaseMs ?? 5 * 60_000

  const runnableRelays: { row: DueEffectRow; meta: RelayPayloadMeta }[] = []
  const deferredRelays: { id: number; reportId?: number }[] = []
  const deferredIds = new Set<number>()
  for (const re of relayEffects) {
    const parsed = parseRelayPayload(re.payload)
    const enqueuedAt = typeof parsed.enqueuedAt === 'number' ? parsed.enqueuedAt : c.now()
    if (busy && !parsed.urgent && c.now() - enqueuedAt < maxDefer) {
      deferredRelays.push({
        id: re.id,
        reportId: typeof parsed.reportId === 'number' ? parsed.reportId : undefined,
      })
      deferredIds.add(re.id)
    } else {
      runnableRelays.push({ row: re, meta: parsed })
    }
  }
  if (deferredRelays.length > 0) {
    const deferUntil = c.now() + 1_000
    const deadlineFloor = deferUntil + c.timing.relayWaitMs
    tx(c.db, () => {
      deferRelayEffects(c.db, deferredRelays, deferUntil, deadlineFloor)
    })
  }

  // Rolling rate-limit window on non-urgent relays (urgent relays NEVER wait).
  if (rateLimitEnabled) {
    const nonUrgent = runnableRelays.filter((r) => !r.meta.urgent)
    if (nonUrgent.length > 0) {
      const now = c.now()
      const recent = readActiveRateWindow(c, now, rateLimitWindowMs)
      if (recent.length >= rateLimitMax) {
        const oldest = Math.min(...recent)
        const deferUntil = Math.max(now + 1_000, oldest + rateLimitWindowMs)
        const deadlineFloor = deferUntil + c.timing.relayWaitMs
        const rateDeferred = nonUrgent.map((r) => ({
          id: r.row.id,
          reportId: typeof r.meta.reportId === 'number' ? r.meta.reportId : undefined,
        }))
        tx(c.db, () => {
          deferRelayEffects(c.db, rateDeferred, deferUntil, deadlineFloor)
          journal(
            c,
            'relay.rate_limited',
            {},
            {
              deferred: rateDeferred.length,
              windowCount: recent.length,
              limit: rateLimitMax,
              deferUntil,
            },
          )
        })
        for (const r of nonUrgent) deferredIds.add(r.row.id)
      }
    }
  }

  const activeRunnableRelays = runnableRelays.filter((r) => !deferredIds.has(r.row.id))
  const handledRelayIds = new Set<number>()
  let executed = false

  for (const e of due) {
    if (e.kind === 'relay') {
      if (deferredIds.has(e.id) || handledRelayIds.has(e.id)) continue
      if (activeRunnableRelays.length >= 2) {
        const currentMeta = parseRelayPayload(e.payload)
        const origin = originKeyForRelay(c, currentMeta)
        const sameOrigin = activeRunnableRelays.filter(
          (r) => !handledRelayIds.has(r.row.id) && originKeyForRelay(c, r.meta) === origin,
        )
        if (sameOrigin.length >= 2) {
          const allBackground = sameOrigin.every(
            (r) => r.row.priority >= EFFECT_PRIORITY.background,
          )
          if (!only && allBackground && hasDueHumanEffect(c.db, c.now())) {
            journal(
              c,
              'effect.yielded_to_human',
              { ref: e.id },
              { effect: e.kind, batchSize: sameOrigin.length },
            )
            return true
          }
          const claimId = randomUUID()
          const nowForClaim = c.now()
          const claimedIdSet = new Set(
            tx(c.db, () =>
              claimEffects(
                c.db,
                sameOrigin.map((r) => r.row.id),
                claimId,
                nowForClaim,
                nowForClaim + leaseMs,
              ),
            ),
          )
          const claimedBatch = sameOrigin.filter((r) => claimedIdSet.has(r.row.id))
          for (const r of sameOrigin) handledRelayIds.add(r.row.id)
          if (claimedBatch.length === 0) continue
          executed = true
          const claimedIds = claimedBatch.map((r) => r.row.id)
          const batchPayloads = claimedBatch.map(
            (r) =>
              JSON.parse(r.row.payload) as { reportId: number; ticketId: string; urgent?: boolean },
          )
          const consumesRateSlot = rateLimitEnabled && claimedBatch.some((r) => !r.meta.urgent)
          let settled = false
          const stopHeartbeat = startEffectLeaseHeartbeat(c, claimedIds, claimId, leaseMs)
          try {
            await runRelayBatch(c, batchPayloads)
            tx(c.db, () => {
              for (const r of claimedBatch) markEffectDone(c.db, r.row.id)
              if (consumesRateSlot) recordRateWindowDelivery(c, c.now(), rateLimitWindowMs)
            })
            settled = true
          } catch (err) {
            const msg = errorMessage(err)
            tx(c.db, () => {
              for (let i = 0; i < claimedBatch.length; i++) {
                const re = claimedBatch[i].row
                const payload = batchPayloads[i]
                const attempts = re.attempts + 1
                const giveUp = !isTransient(err) || attempts > c.timing.maxRetries
                markEffectFailed(c.db, re.id, {
                  giveUp,
                  attempts,
                  nextAt: c.now() + backoff(attempts, 2_000, 60_000),
                  lastError: msg,
                })
                journal(
                  c,
                  giveUp ? 'effect.gave_up' : 'effect.failed',
                  {
                    ref: re.id,
                    ...(typeof payload?.ticketId === 'string'
                      ? { ticketId: payload.ticketId }
                      : {}),
                  },
                  { effect: re.kind, attempts, error: msg },
                )
                if (giveUp) onGiveUp?.[re.kind]?.(c, payload, err)
              }
            })
            settled = true
          } finally {
            stopHeartbeat()
            if (!settled) releaseEffectClaims(c.db, claimedIds, claimId)
          }
          // Re-enter runEffects on the next drain pass so busy/rate-limit/human-priority
          // state is refreshed before dispatching another origin or background effect.
          return true
        }
        // Only 1 relay for this origin: mark it handled and fall through to single-effect path.
        handledRelayIds.add(e.id)
      }
    }

    if (!only && e.priority >= EFFECT_PRIORITY.background && hasDueHumanEffect(c.db, c.now())) {
      journal(c, 'effect.yielded_to_human', { ref: e.id }, { effect: e.kind })
      return true
    }

    const claimId = randomUUID()
    const nowForClaim = c.now()
    const claimed = tx(c.db, () =>
      claimEffects(c.db, [e.id], claimId, nowForClaim, nowForClaim + leaseMs),
    )
    if (claimed.length === 0) continue

    executed = true
    const payload = JSON.parse(e.payload)
    const consumesRateSlot = e.kind === 'relay' && rateLimitEnabled && !payload?.urgent
    let settled = false
    const stopHeartbeat = startEffectLeaseHeartbeat(c, [e.id], claimId, leaseMs)
    try {
      await handlers[e.kind](c, payload)
      tx(c.db, () => {
        markEffectDone(c.db, e.id)
        if (consumesRateSlot) recordRateWindowDelivery(c, c.now(), rateLimitWindowMs)
        if (e.kind === 'role_card' && typeof payload?.ticketId === 'string')
          notePhase(c, payload.ticketId)
      })
      settled = true
    } catch (err) {
      const attempts = e.attempts + 1
      const giveUp = !isTransient(err) || attempts > c.timing.maxRetries
      const msg = errorMessage(err)
      tx(c.db, () => {
        markEffectFailed(c.db, e.id, {
          giveUp,
          attempts,
          nextAt: c.now() + backoff(attempts, 2_000, 60_000),
          lastError: msg,
        })
        journal(
          c,
          giveUp ? 'effect.gave_up' : 'effect.failed',
          {
            ref: e.id,
            ...(typeof payload?.triggerId === 'string' ? { triggerId: payload.triggerId } : {}),
            ...(typeof payload?.ticketId === 'string' ? { ticketId: payload.ticketId } : {}),
          },
          { effect: e.kind, attempts, error: msg },
        )
        if (giveUp) onGiveUp?.[e.kind]?.(c, payload, err)
      })
      settled = true
    } finally {
      stopHeartbeat()
      if (!settled) releaseEffectClaims(c.db, [e.id], claimId)
    }
    if (consumesRateSlot) return true
  }
  return executed
}

function trimId(value: unknown): string {
  if (typeof value === 'string') return value.trim()
  if (typeof value === 'number' && Number.isFinite(value)) return String(value)
  return ''
}

function canonicalPluginFallback(pluginAddr: Record<string, unknown>): string {
  const keys = Object.keys(pluginAddr).sort()
  if (keys.length === 0) return ''
  const ordered: Record<string, unknown> = {}
  for (const k of keys) ordered[k] = pluginAddr[k]
  return JSON.stringify(ordered)
}

export function outboxDestinationKey(rawAddress: string, fallbackRowId?: number): string {
  let address: ChannelAddress
  try {
    const parsed = JSON.parse(rawAddress) as unknown
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return `invalid:${fallbackRowId ?? rawAddress}`
    }
    address = parsed as ChannelAddress
  } catch {
    return `invalid:${fallbackRowId ?? rawAddress}`
  }
  const source = trimId(address.source)
  const integrationId = trimId(address.integrationId)
  const pluginAddr =
    address.pluginAddress &&
    typeof address.pluginAddress === 'object' &&
    !Array.isArray(address.pluginAddress)
      ? (address.pluginAddress as Record<string, unknown>)
      : undefined
  const repo = trimId(address.repo ?? pluginAddr?.repo)
  const issueNum = trimId(
    address.number ??
      address.issue ??
      pluginAddr?.number ??
      pluginAddr?.issueNumber ??
      pluginAddr?.issue,
  )
  if (repo && issueNum) {
    return `${source}:${integrationId}:repo:${repo}#${issueNum}`
  }
  const chatId = trimId(pluginAddr?.chatId ?? address.chatId)
  const threadId = trimId(
    pluginAddr?.threadId ?? pluginAddr?.thread ?? address.threadId ?? address.thread,
  )
  if (chatId || threadId) {
    return `${source}:${integrationId}:chat:${chatId}:thread:${threadId}`
  }
  if (pluginAddr) {
    const fallback = canonicalPluginFallback(pluginAddr)
    if (fallback) return `${source}:${integrationId}:plugin:${fallback}`
  }
  return `${source}:${integrationId}`
}

export async function deliverOutboxRow(c: Ctx, m: DueOutboxRow): Promise<void> {
  try {
    const address: ChannelAddress = JSON.parse(m.address)
    const integrationId =
      typeof address.integrationId === 'string' ? address.integrationId : undefined
    const src = resolveSource(c, address.source, integrationId)
    if (!src) throw Object.assign(new Error(`unknown source ${address.source}`), { status: 400 })
    const sendRes = await src.send(address, m.body)
    markOutboxSent(c.db, m.id)
    const extMsgId =
      typeof sendRes?.externalMessageId === 'string' ? sendRes.externalMessageId.trim() : ''
    if (
      extMsgId &&
      typeof address.planId === 'number' &&
      typeof address.integrationId === 'string' &&
      address.integrationId.trim()
    ) {
      const pluginAddr =
        address.pluginAddress &&
        typeof address.pluginAddress === 'object' &&
        !Array.isArray(address.pluginAddress)
          ? (address.pluginAddress as Record<string, unknown>)
          : undefined
      const rawChatId = pluginAddr?.chatId ?? address.chatId
      const chatId = typeof rawChatId === 'string' ? rawChatId.trim() : ''
      if (chatId) {
        bindPlanThread(
          c,
          `${address.source}:${address.integrationId.trim()}:${chatId}:${extMsgId}`,
          address.planId,
        )
      }
    }
    const placement = m.ticketId ? ticketPlacement(c, m.ticketId) : null
    const convHandled = deleteState(c.db, `outbox_conv_handled:${m.id}`)
    const mechanicalNotice =
      /^On it — tracking as T-/.test(m.body) ||
      /^T-[A-Za-z0-9_-]+ was closed by /.test(m.body) ||
      /^Carrying that on as part of T-/.test(m.body) ||
      /^Reviewed by an agent \(.*\); finishing up\.$/m.test(m.body)
    const alreadyInConversation = !m.ticketId && hasRouterConversationMessage(c.db, m.body)
    if (!convHandled && !mechanicalNotice && !alreadyInConversation) {
      if (m.ticketId) {
        const isPlanScoped = typeof placement?.planId === 'number' && placement.mode !== 'plan'
        if (isPlanScoped) {
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'router',
              author: 'router',
              ticketId: m.ticketId,
              planId: placement!.planId!,
              to: planConversationScope(placement!.planId!),
              origin: 'child_report',
              originMeta: {
                sourceKind: 'worker',
                ticketId: m.ticketId,
                planId: placement!.planId!,
                summary: oneLineReceiptSummary(m.body),
              },
              text: m.body,
            },
            c.notifyChange,
          )
        } else {
          const taskCard = buildTaskCard(c.db, m.ticketId, {
            event: 'ready',
            rawText: m.body,
            projects: c.projects,
          })
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'router',
              author: 'router',
              ticketId: m.ticketId,
              origin: 'forwarded',
              originMeta: {
                sourceKind: 'worker',
                ticketId: m.ticketId,
                ...(taskCard.role ? { role: taskCard.role } : {}),
              },
              taskCard,
              text: taskCard.summary,
            },
            c.notifyChange,
          )
        }
      } else {
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'router',
            author: 'router',
            origin: 'system',
            originMeta: { sourceKind: 'system' },
            text: m.body,
          },
          c.notifyChange,
        )
      }
    }
    journal(c, 'outbox.sent', { ticketId: m.ticketId, ref: m.id }, { attempts: m.attempts + 1 })
  } catch (err) {
    const attempts = m.attempts + 1
    const giveUp = !isTransient(err) || attempts > c.timing.maxRetries
    markOutboxFailed(c.db, m.id, {
      giveUp,
      attempts,
      nextAt: c.now() + backoff(attempts, 5_000, 300_000),
      lastError: String(err),
    })
    journal(
      c,
      giveUp ? 'outbox.gave_up' : 'outbox.failed',
      { ticketId: m.ticketId, ref: m.id },
      { attempts, error: String(err) },
    )
  }
}

export async function runOutbox(c: Ctx): Promise<boolean> {
  const due = listDueOutbox(c.db, c.now())
  for (const m of due) {
    await deliverOutboxRow(c, m)
  }
  return due.length > 0
}

// Fibonacci backoff: delay grows as base * fib(attempts) — 1x, 1x, 2x, 3x, 5x, 8x, ...
// Gentler than exponential doubling early on, still clamped to `max` for later retries.
function backoff(attempts: number, base: number, max: number): number {
  return Math.min(max, base * fib(attempts))
}

function fib(n: number): number {
  let prev = 0
  let curr = 1
  for (let i = 1; i < n; i++) {
    const next = prev + curr
    prev = curr
    curr = next
  }
  return curr
}

function errorMessage(err: unknown): string {
  return (err instanceof Error ? err.message : String(err)).slice(0, 500)
}

// 408 / 429 / 5xx / network errors. Errors without an HTTP status count as network,
// unless marked `transient: false` (e.g. a durable session that exhausted its own retries).
function isTransient(err: unknown): boolean {
  if ((err as { transient?: boolean })?.transient === false) return false
  const status = (err as { status?: number })?.status
  return status === undefined || status === 408 || status === 429 || status >= 500
}
