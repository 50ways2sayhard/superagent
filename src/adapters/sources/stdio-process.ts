// Shared composable helpers for stdio JSON-RPC child processes (MCP & external plugins):
// safe child env allowlist, bounded UTF-8 stderr tail buffer, pending RPC timeout tracker,
// and graceful-to-SIGKILL child process termination.
import type { ChildProcess } from 'node:child_process'

export const MAX_STDERR_BYTES = 4 * 1024

export const SAFE_STDIO_ENV_KEYS = [
  'PATH',
  'HOME',
  'USER',
  'LANG',
  'LC_ALL',
  'TMPDIR',
  'TEMP',
  'TMP',
  'SHELL',
  'TERM',
  'NO_COLOR',
  'NODE_OPTIONS',
  'SSL_CERT_FILE',
  'NODE_EXTRA_CA_CERTS',
  'HTTP_PROXY',
  'HTTPS_PROXY',
  'NO_PROXY',
  'http_proxy',
  'https_proxy',
  'no_proxy',
] as const

export function buildSafeStdioEnv(
  baseEnv: NodeJS.ProcessEnv,
  extraEnv?: Record<string, string | undefined>,
  customEnv?: Record<string, string>,
): NodeJS.ProcessEnv {
  const out: NodeJS.ProcessEnv = {}
  for (const key of SAFE_STDIO_ENV_KEYS) {
    if (baseEnv[key] !== undefined) out[key] = baseEnv[key]
  }
  if (extraEnv) {
    for (const [k, v] of Object.entries(extraEnv)) {
      if (v !== undefined) out[k] = v
    }
  }
  if (customEnv) {
    for (const [k, v] of Object.entries(customEnv)) {
      out[k] = v
    }
  }
  return out
}

export class StderrTailBuffer {
  private readonly maxBytes: number
  private buf: Buffer = Buffer.alloc(0)

  constructor(maxBytes = MAX_STDERR_BYTES) {
    this.maxBytes = Math.max(0, maxBytes)
  }

  append(chunk: Buffer | string): void {
    if (this.maxBytes === 0) return
    const incoming = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk, 'utf8')
    if (incoming.length === 0) return
    if (incoming.length >= this.maxBytes) {
      this.buf = Buffer.from(incoming.subarray(incoming.length - this.maxBytes))
      return
    }
    const total = this.buf.length + incoming.length
    if (total <= this.maxBytes) {
      this.buf = Buffer.concat([this.buf, incoming], total)
      return
    }
    const keepFromOld = this.maxBytes - incoming.length
    const oldTail = this.buf.subarray(this.buf.length - keepFromOld)
    this.buf = Buffer.concat([oldTail, incoming], this.maxBytes)
  }

  clear(): void {
    this.buf = Buffer.alloc(0)
  }

  toString(): string {
    let start = 0
    while (start < this.buf.length && (this.buf[start] & 0xc0) === 0x80) {
      start += 1
    }
    return this.buf.subarray(start).toString('utf8')
  }

  trimmed(maxChars?: number): string {
    const text = this.toString().trim()
    if (maxChars === undefined) return text
    if (maxChars <= 0) return ''
    return text.slice(-maxChars)
  }
}

interface PendingEntry<T> {
  resolve(value: T): void
  reject(err: Error): void
  timer: NodeJS.Timeout
}

export class PendingRpcTracker<T> {
  private seq = 1
  private readonly entries = new Map<number, PendingEntry<T>>()

  get size(): number {
    return this.entries.size
  }

  nextId(): number {
    return this.seq++
  }

  has(id: number): boolean {
    return this.entries.has(id)
  }

  register(id: number, timeoutMs: number, createTimeoutError: () => Error): Promise<T> {
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.entries.delete(id)
        reject(createTimeoutError())
      }, timeoutMs)
      timer.unref()
      this.entries.set(id, { resolve, reject, timer })
    })
  }

  resolve(id: number, value: T): boolean {
    const entry = this.entries.get(id)
    if (!entry) return false
    this.entries.delete(id)
    clearTimeout(entry.timer)
    entry.resolve(value)
    return true
  }

  reject(id: number, err: Error): boolean {
    const entry = this.entries.get(id)
    if (!entry) return false
    this.entries.delete(id)
    clearTimeout(entry.timer)
    entry.reject(err)
    return true
  }

  failAll(err: Error): void {
    for (const [id, entry] of this.entries) {
      this.entries.delete(id)
      clearTimeout(entry.timer)
      entry.reject(err)
    }
  }
}

export interface TerminateChildProcessOptions {
  gracefulStopMs?: number
  sigkillDelayMs: number
}

export function terminateChildProcess(
  proc: ChildProcess,
  opts: TerminateChildProcessOptions,
): Promise<void> {
  const gracefulStopMs = Math.max(0, opts.gracefulStopMs ?? 0)
  const sigkillDelayMs = Math.max(0, opts.sigkillDelayMs)
  const hasExited = () => proc.exitCode !== null || proc.signalCode !== null

  try {
    proc.stdin?.end()
  } catch {
    // Ignore already-closed stdin or broken pipe.
  }

  if (hasExited() || proc.pid === undefined) return Promise.resolve()

  return new Promise<void>((resolve) => {
    let settled = false
    let sigtermTimer: NodeJS.Timeout | undefined
    let sigkillTimer: NodeJS.Timeout | undefined

    const finish = () => {
      if (settled) return
      settled = true
      if (sigtermTimer) clearTimeout(sigtermTimer)
      if (sigkillTimer) clearTimeout(sigkillTimer)
      proc.off('exit', finish)
      proc.off('error', finish)
      proc.off('close', finish)
      resolve()
    }

    const sendSigterm = () => {
      if (hasExited()) {
        finish()
        return
      }
      try {
        proc.kill('SIGTERM')
      } catch {
        finish()
        return
      }
      sigkillTimer = setTimeout(() => {
        if (!hasExited()) {
          try {
            proc.kill('SIGKILL')
          } catch {
            // Ignore already gone.
          }
        }
        finish()
      }, sigkillDelayMs)
      sigkillTimer.unref()
    }

    proc.once('exit', finish)
    proc.once('error', finish)
    proc.once('close', finish)

    if (gracefulStopMs === 0) {
      sendSigterm()
      return
    }

    sigtermTimer = setTimeout(sendSigterm, gracefulStopMs)
    sigtermTimer.unref()
  })
}
