// Shared watch-loop runner for CLI streaming/polling commands (`messages --follow`,
// `submit --wait`, `conversation --follow`, `plugin auth --wait`).
// Handles SIGINT/SIGTERM cancellation, --timeout deadlines, and bounded exponential backoff
// retries on transient HubUnreachable and 5xx ApiError failures.
import { ApiError, HubUnreachable, RequestAborted } from './client.ts'

export const DEFAULT_INITIAL_BACKOFF_MS = 250
export const DEFAULT_MAX_BACKOFF_MS = 5_000

export interface WatchContext {
  signal: AbortSignal
  remainingMs: () => number
  sleep: (ms: number) => Promise<void>
}

export type WatchStepResult = { done: true; exitCode: number } | { done: false; delayMs?: number }

export interface WatchOptions {
  /** Total deadline in milliseconds from loop start. */
  timeoutMs: number
  /** Initial transient retry backoff in ms (default: 250). */
  initialBackoffMs?: number
  /** Maximum transient retry backoff in ms (default: 5000). */
  maxBackoffMs?: number
  /** Writer for stderr notices (default: console.error). */
  logErr?: (msg: string) => void
  /** Called once when SIGINT or SIGTERM interrupts the watch loop. Return a string to log to stderr. */
  onInterrupt?: () => string | void
  /** Called when the deadline expires. Return a string to log to stderr. */
  onTimeout?: () => string | void
  /** Optional custom formatter for transient reconnect notices written to stderr. */
  formatReconnect?: (err: Error, delayMs: number, attempt: number) => string
  /** Single poll/watch iteration. */
  step: (ctx: WatchContext) => Promise<WatchStepResult>
}

export function isTransientWatchError(err: unknown): err is HubUnreachable | ApiError {
  if (err instanceof HubUnreachable) return true
  if (err instanceof ApiError && err.status >= 500 && err.status < 600) return true
  return false
}

export function abortableSleep(ms: number, signal: AbortSignal): Promise<void> {
  if (ms <= 0) return Promise.resolve()
  if (signal.aborted) return Promise.reject(new RequestAborted('aborted', { cause: signal.reason }))
  return new Promise((resolve, reject) => {
    const onAbort = () => {
      clearTimeout(timer)
      reject(new RequestAborted('aborted', { cause: signal.reason }))
    }
    const timer = setTimeout(() => {
      signal.removeEventListener('abort', onAbort)
      resolve()
    }, ms)
    signal.addEventListener('abort', onAbort, { once: true })
  })
}

function defaultFormatReconnect(err: Error, delayMs: number): string {
  const sec = delayMs >= 1000 ? `${(delayMs / 1000).toFixed(1)}s` : `${delayMs}ms`
  return `reconnecting in ${sec} (${err.message})`
}

export async function runWatchLoop(opts: WatchOptions): Promise<number> {
  const logErr = opts.logErr ?? ((msg: string) => console.error(msg))
  const initialBackoffMs = opts.initialBackoffMs ?? DEFAULT_INITIAL_BACKOFF_MS
  const maxBackoffMs = opts.maxBackoffMs ?? DEFAULT_MAX_BACKOFF_MS
  const formatReconnect = opts.formatReconnect ?? defaultFormatReconnect
  const deadline = Date.now() + Math.max(0, opts.timeoutMs)

  const ac = new AbortController()
  let interrupted = false
  const onSignal = () => {
    if (interrupted) return
    interrupted = true
    ac.abort(new RequestAborted('interrupted'))
  }

  process.on('SIGINT', onSignal)
  process.on('SIGTERM', onSignal)

  const handleInterrupt = (): number => {
    const msg = opts.onInterrupt?.()
    if (typeof msg === 'string' && msg.length > 0) logErr(msg)
    return 130
  }

  const handleTimeout = (): number => {
    const msg = opts.onTimeout?.()
    if (typeof msg === 'string' && msg.length > 0) logErr(msg)
    return 4
  }

  const ctx: WatchContext = {
    signal: ac.signal,
    remainingMs: () => Math.max(0, deadline - Date.now()),
    sleep: (ms: number) => abortableSleep(ms, ac.signal),
  }

  let retryAttempt = 0
  try {
    for (;;) {
      if (interrupted || ac.signal.aborted) return handleInterrupt()
      let result: WatchStepResult
      try {
        result = await opts.step(ctx)
        retryAttempt = 0
      } catch (err) {
        if (interrupted || ac.signal.aborted || err instanceof RequestAborted) {
          return handleInterrupt()
        }
        if (isTransientWatchError(err)) {
          const remaining = deadline - Date.now()
          if (remaining <= 0) return handleTimeout()
          const rawDelay = Math.min(maxBackoffMs, Math.floor(initialBackoffMs * 2 ** retryAttempt))
          retryAttempt++
          const delayMs = Math.min(rawDelay, remaining)
          logErr(formatReconnect(err, delayMs, retryAttempt))
          try {
            await abortableSleep(delayMs, ac.signal)
          } catch (sleepErr) {
            if (interrupted || ac.signal.aborted || sleepErr instanceof RequestAborted) {
              return handleInterrupt()
            }
            throw sleepErr
          }
          if (Date.now() >= deadline) return handleTimeout()
          continue
        }
        throw err
      }

      if (result.done) return result.exitCode
      if (interrupted || ac.signal.aborted) return handleInterrupt()
      if (Date.now() >= deadline) return handleTimeout()

      if (result.delayMs && result.delayMs > 0) {
        const sleepMs = Math.min(result.delayMs, Math.max(0, deadline - Date.now()))
        if (sleepMs > 0) {
          try {
            await abortableSleep(sleepMs, ac.signal)
          } catch (sleepErr) {
            if (interrupted || ac.signal.aborted || sleepErr instanceof RequestAborted) {
              return handleInterrupt()
            }
            throw sleepErr
          }
        }
        if (interrupted || ac.signal.aborted) return handleInterrupt()
        if (Date.now() >= deadline) return handleTimeout()
      }
    }
  } finally {
    process.off('SIGINT', onSignal)
    process.off('SIGTERM', onSignal)
  }
}
