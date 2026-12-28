// L2/L3/L4 flood protection and circuit breaker for external `sa-ext/v1` plugin processes.
// Pure in-memory module with injectable clock (`now`) for deterministic unit testing.
import type { PluginRateLimitSettings } from '../../../domain/integration.ts'

export interface PluginGuardOptions {
  limits?: PluginRateLimitSettings
  dedupeCapacity?: number
  maxRateDropsInWindow?: number
  rateDropWindowMs?: number
  maxProtocolErrorsInWindow?: number
  protocolErrorWindowMs?: number
  rateLogIntervalMs?: number
  now?: () => number
}

export type PluginEventCheckResult =
  | 'allow'
  | 'duplicate'
  | 'rate_limited'
  | 'eval_budget_exceeded'
  | { action: 'trip_circuit'; reason: string }

interface TokenBucket {
  tokens: number
  lastRefillAt: number
  perSec: number
  burst: number
}

const DEFAULT_CHANNEL_PER_SEC = 5
const DEFAULT_CHANNEL_BURST = 15
const DEFAULT_NOTICE_PER_SEC = 10
const DEFAULT_NOTICE_BURST = 30
const DEFAULT_MAX_EVALS_PER_MIN = 20
const DEFAULT_DEDUPE_CAPACITY = 1_000
const DEFAULT_MAX_RATE_DROPS = 30
const DEFAULT_RATE_DROP_WINDOW_MS = 15_000
const DEFAULT_MAX_PROTOCOL_ERRORS = 10
const DEFAULT_PROTOCOL_ERROR_WINDOW_MS = 30_000
const DEFAULT_RATE_LOG_INTERVAL_MS = 10_000
const EVAL_WINDOW_MS = 60_000

function consumeToken(bucket: TokenBucket, now: number): boolean {
  if (now > bucket.lastRefillAt) {
    const elapsedSec = (now - bucket.lastRefillAt) / 1_000
    bucket.tokens = Math.min(bucket.burst, bucket.tokens + elapsedSec * bucket.perSec)
    bucket.lastRefillAt = now
  }
  if (bucket.tokens < 1) return false
  bucket.tokens -= 1
  return true
}

function pruneWindow(timestamps: number[], cutoff: number): void {
  let i = 0
  while (i < timestamps.length && timestamps[i] < cutoff) i++
  if (i > 0) timestamps.splice(0, i)
}

export class PluginGuard {
  private readonly now: () => number
  private readonly dedupeCapacity: number
  private readonly maxRateDropsInWindow: number
  private readonly rateDropWindowMs: number
  private readonly maxProtocolErrorsInWindow: number
  private readonly protocolErrorWindowMs: number
  private readonly rateLogIntervalMs: number

  private channelBucket: TokenBucket
  private noticeBucket: TokenBucket
  private maxEvalsPerMin: number
  private seenKeys = new Map<string, true>()
  private evalTimestamps: number[] = []
  private rateDropTimestamps: number[] = []
  private protocolErrorTimestamps: number[] = []
  private circuitOpen = false
  private circuitReason?: string
  private lastRateLogAt = 0
  private suppressedDrops = 0

  constructor(opts?: PluginGuardOptions) {
    this.now = opts?.now ?? Date.now
    const now = this.now()
    const limits = opts?.limits
    this.dedupeCapacity = opts?.dedupeCapacity ?? DEFAULT_DEDUPE_CAPACITY
    this.maxRateDropsInWindow = opts?.maxRateDropsInWindow ?? DEFAULT_MAX_RATE_DROPS
    this.rateDropWindowMs = opts?.rateDropWindowMs ?? DEFAULT_RATE_DROP_WINDOW_MS
    this.maxProtocolErrorsInWindow = opts?.maxProtocolErrorsInWindow ?? DEFAULT_MAX_PROTOCOL_ERRORS
    this.protocolErrorWindowMs = opts?.protocolErrorWindowMs ?? DEFAULT_PROTOCOL_ERROR_WINDOW_MS
    this.rateLogIntervalMs = opts?.rateLogIntervalMs ?? DEFAULT_RATE_LOG_INTERVAL_MS

    const chBurst = limits?.channelBurst ?? DEFAULT_CHANNEL_BURST
    const ntBurst = limits?.noticesBurst ?? DEFAULT_NOTICE_BURST
    this.channelBucket = {
      tokens: chBurst,
      lastRefillAt: now,
      perSec: limits?.channelEventsPerSec ?? DEFAULT_CHANNEL_PER_SEC,
      burst: chBurst,
    }
    this.noticeBucket = {
      tokens: ntBurst,
      lastRefillAt: now,
      perSec: limits?.noticesPerSec ?? DEFAULT_NOTICE_PER_SEC,
      burst: ntBurst,
    }
    this.maxEvalsPerMin = limits?.maxEvalsPerMin ?? DEFAULT_MAX_EVALS_PER_MIN
  }

  get isCircuitOpen(): boolean {
    return this.circuitOpen
  }

  get openReason(): string | undefined {
    return this.circuitReason
  }

  updateLimits(limits: PluginRateLimitSettings | undefined): void {
    const chBurst = limits?.channelBurst ?? DEFAULT_CHANNEL_BURST
    const ntBurst = limits?.noticesBurst ?? DEFAULT_NOTICE_BURST
    this.channelBucket.perSec = limits?.channelEventsPerSec ?? DEFAULT_CHANNEL_PER_SEC
    this.channelBucket.burst = chBurst
    this.channelBucket.tokens = Math.min(this.channelBucket.tokens, chBurst)
    this.noticeBucket.perSec = limits?.noticesPerSec ?? DEFAULT_NOTICE_PER_SEC
    this.noticeBucket.burst = ntBurst
    this.noticeBucket.tokens = Math.min(this.noticeBucket.tokens, ntBurst)
    this.maxEvalsPerMin = limits?.maxEvalsPerMin ?? DEFAULT_MAX_EVALS_PER_MIN
  }

  checkChannelEvent(eventId: string): PluginEventCheckResult {
    if (this.circuitOpen) {
      return { action: 'trip_circuit', reason: this.circuitReason ?? 'circuit_open' }
    }
    const key = `c:${eventId}`
    if (this.hasOrRemember(key)) return 'duplicate'

    const now = this.now()
    if (!consumeToken(this.channelBucket, now)) {
      return this.recordDrop(now, 'rate_limited', 'sustained channel/event flood')
    }
    pruneWindow(this.evalTimestamps, now - EVAL_WINDOW_MS)
    if (this.evalTimestamps.length >= this.maxEvalsPerMin) {
      return this.recordDrop(now, 'eval_budget_exceeded', 'channel/event eval budget exceeded')
    }
    this.evalTimestamps.push(now)
    return 'allow'
  }

  checkNotice(dedupeKey: string): PluginEventCheckResult {
    if (this.circuitOpen) {
      return { action: 'trip_circuit', reason: this.circuitReason ?? 'circuit_open' }
    }
    const key = `n:${dedupeKey}`
    if (this.hasOrRemember(key)) return 'duplicate'

    const now = this.now()
    if (!consumeToken(this.noticeBucket, now)) {
      return this.recordDrop(now, 'rate_limited', 'sustained notice/emit flood')
    }
    return 'allow'
  }

  recordProtocolError(reason: string): { tripped: boolean; reason?: string } {
    if (this.circuitOpen) return { tripped: true, reason: this.circuitReason }
    const now = this.now()
    pruneWindow(this.protocolErrorTimestamps, now - this.protocolErrorWindowMs)
    this.protocolErrorTimestamps.push(now)
    if (this.protocolErrorTimestamps.length >= this.maxProtocolErrorsInWindow) {
      this.circuitOpen = true
      this.circuitReason = `protocol_errors (${reason})`
      return { tripped: true, reason: this.circuitReason }
    }
    return { tripped: false }
  }

  shouldEmitRateLimitLog(): { emit: boolean; suppressed: number } {
    const now = this.now()
    if (this.suppressedDrops === 0) return { emit: false, suppressed: 0 }
    if (this.lastRateLogAt === 0 || now - this.lastRateLogAt >= this.rateLogIntervalMs) {
      const count = this.suppressedDrops
      this.suppressedDrops = 0
      this.lastRateLogAt = now
      return { emit: true, suppressed: count }
    }
    return { emit: false, suppressed: 0 }
  }

  reset(): void {
    const now = this.now()
    this.channelBucket.tokens = this.channelBucket.burst
    this.channelBucket.lastRefillAt = now
    this.noticeBucket.tokens = this.noticeBucket.burst
    this.noticeBucket.lastRefillAt = now
    this.seenKeys.clear()
    this.evalTimestamps = []
    this.rateDropTimestamps = []
    this.protocolErrorTimestamps = []
    this.circuitOpen = false
    this.circuitReason = undefined
    this.lastRateLogAt = 0
    this.suppressedDrops = 0
  }

  private hasOrRemember(key: string): boolean {
    if (this.seenKeys.has(key)) {
      // Refresh insertion order for LRU behavior.
      this.seenKeys.delete(key)
      this.seenKeys.set(key, true)
      return true
    }
    if (this.seenKeys.size >= this.dedupeCapacity) {
      const oldest = this.seenKeys.keys().next().value
      if (oldest !== undefined) this.seenKeys.delete(oldest)
    }
    this.seenKeys.set(key, true)
    return false
  }

  private recordDrop(
    now: number,
    result: 'rate_limited' | 'eval_budget_exceeded',
    tripReason: string,
  ): PluginEventCheckResult {
    this.suppressedDrops += 1
    pruneWindow(this.rateDropTimestamps, now - this.rateDropWindowMs)
    this.rateDropTimestamps.push(now)
    if (this.rateDropTimestamps.length >= this.maxRateDropsInWindow) {
      this.circuitOpen = true
      this.circuitReason = tripReason
      return { action: 'trip_circuit', reason: tripReason }
    }
    return result
  }
}
