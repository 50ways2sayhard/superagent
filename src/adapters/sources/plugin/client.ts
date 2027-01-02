// Managed stdio JSON-RPC 2.0 transport client for `sa-ext/v1` external plugins.
// Implements L1 OS pipe backpressure (bounded Buffer framer + stdout.pause/resume),
// per-frame size cap, time-sliced drain, safe child env allowlist, and graceful shutdown.
import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process'
import { mkdirSync } from 'node:fs'
import type { PluginIntegrationSettings } from '../../../domain/integration.ts'
import { SA_EXT_PROTOCOL_VERSION, type JsonRpcResponse } from '../../../protocol/extension.ts'
import { redactSensitiveText } from '../../../protocol/text.ts'

const DEFAULT_TIMEOUT_MS = 30_000
const DEFAULT_MAX_FRAME_BYTES = 256 * 1024
const DEFAULT_MAX_PENDING_FRAMES = 64
const DEFAULT_MAX_BATCH_PER_TICK = 10
const DEFAULT_GRACEFUL_STOP_MS = 3_000
const DEFAULT_SIGKILL_DELAY_MS = 1_500
const MAX_STDERR_BYTES = 4 * 1024

const SAFE_ENV_KEYS = [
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
]

export interface PluginProcessClientOptions {
  integrationId: string
  settings: PluginIntegrationSettings
  dataDir?: string
  baseEnv?: NodeJS.ProcessEnv
  maxFrameBytes?: number
  maxPendingFrames?: number
  maxBatchPerTick?: number
  gracefulStopMs?: number
  onNotification?: (method: string, params: unknown) => void
  onProtocolError?: (reason: string) => void
  onExit?: (info: { code: number | null; signal: NodeJS.Signals | null; stderr: string }) => void
}

interface PendingRpc {
  resolve(result: unknown): void
  reject(err: Error): void
  timer: NodeJS.Timeout
}

export function buildPluginEnv(
  integrationId: string,
  customEnv: Record<string, string> | undefined,
  baseEnv: NodeJS.ProcessEnv,
  dataDir?: string,
): NodeJS.ProcessEnv {
  const out: NodeJS.ProcessEnv = {}
  for (const key of SAFE_ENV_KEYS) {
    if (baseEnv[key] !== undefined) out[key] = baseEnv[key]
  }
  out.SA_INTEGRATION_ID = integrationId
  out.SA_PROTOCOL_VERSION = SA_EXT_PROTOCOL_VERSION
  if (dataDir) out.SA_DATA_DIR = dataDir
  if (customEnv) {
    for (const [k, v] of Object.entries(customEnv)) {
      out[k] = v
    }
  }
  return out
}

export class PluginProcessClient {
  private readonly integrationId: string
  private readonly settings: PluginIntegrationSettings
  private readonly dataDir?: string
  private readonly baseEnv: NodeJS.ProcessEnv
  private readonly maxFrameBytes: number
  private readonly maxPendingFrames: number
  private readonly maxBatchPerTick: number
  private readonly gracefulStopMs: number
  private readonly onNotification?: (method: string, params: unknown) => void
  private readonly onProtocolError?: (reason: string) => void
  private readonly onExit?: (info: {
    code: number | null
    signal: NodeJS.Signals | null
    stderr: string
  }) => void

  private proc?: ChildProcessWithoutNullStreams
  private nextId = 1
  private pending = new Map<number, PendingRpc>()
  private closed = false
  private exited = false
  private stderrBuf = ''

  // L1 controlled NDJSON Buffer framer + bounded queue
  private lineChunks: Buffer[] = []
  private lineBytes = 0
  private discardingOversizedLine = false
  private pendingLines: Buffer[] = []
  private stdoutPaused = false
  private drainScheduled = false
  private pauseCount = 0
  private oversizedCount = 0

  constructor(opts: PluginProcessClientOptions) {
    this.integrationId = opts.integrationId
    this.settings = opts.settings
    this.dataDir = opts.dataDir
    this.baseEnv = opts.baseEnv ?? process.env
    this.maxFrameBytes = opts.maxFrameBytes ?? DEFAULT_MAX_FRAME_BYTES
    this.maxPendingFrames = opts.maxPendingFrames ?? DEFAULT_MAX_PENDING_FRAMES
    this.maxBatchPerTick = opts.maxBatchPerTick ?? DEFAULT_MAX_BATCH_PER_TICK
    this.gracefulStopMs = opts.gracefulStopMs ?? DEFAULT_GRACEFUL_STOP_MS
    this.onNotification = opts.onNotification
    this.onProtocolError = opts.onProtocolError
    this.onExit = opts.onExit
  }

  get pid(): number | undefined {
    return this.proc?.pid
  }

  private secretValues(): string[] {
    const out: string[] = []
    if (this.settings.env) {
      for (const v of Object.values(this.settings.env)) {
        if (typeof v === 'string' && v.trim()) out.push(v)
      }
    }
    if (this.settings.secrets) {
      for (const v of Object.values(this.settings.secrets)) {
        if (typeof v === 'string' && v.trim()) out.push(v)
      }
    }
    return out
  }

  get stderrTail(): string {
    const raw = this.stderrBuf.trim()
    return raw ? redactSensitiveText(raw, this.secretValues()) : ''
  }

  get stats(): {
    pauseCount: number
    oversizedCount: number
    pendingFrames: number
    stdoutPaused: boolean
  } {
    return {
      pauseCount: this.pauseCount,
      oversizedCount: this.oversizedCount,
      pendingFrames: this.pendingLines.length,
      stdoutPaused: this.stdoutPaused,
    }
  }

  start(): void {
    if (this.proc || this.closed) return
    if (this.dataDir) {
      mkdirSync(this.dataDir, { recursive: true, mode: 0o700 })
    }
    const env = buildPluginEnv(this.integrationId, this.settings.env, this.baseEnv, this.dataDir)
    const proc = spawn(this.settings.command, this.settings.args ?? [], {
      stdio: ['pipe', 'pipe', 'pipe'],
      env,
    })
    this.proc = proc

    proc.stdout.on('data', (chunk: Buffer) => this.handleStdoutChunk(chunk))
    proc.stderr.on('data', (chunk: Buffer) => {
      if (chunk.length === 0) return
      const next = this.stderrBuf + chunk.toString('utf8')
      this.stderrBuf =
        next.length > MAX_STDERR_BYTES ? next.slice(next.length - MAX_STDERR_BYTES) : next
    })
    proc.stdin.on('error', () => {
      // Ignore EPIPE when child exits during shutdown or write.
    })
    proc.on('error', (err) => {
      this.stderrBuf = `${this.stderrBuf}\nspawn error: ${err.message}`.slice(-MAX_STDERR_BYTES)
      this.failAllPending(err)
      if (!this.exited) {
        this.exited = true
        if (!this.closed) this.onExit?.({ code: null, signal: null, stderr: this.stderrTail })
      }
    })
    proc.on('exit', (code, signal) => {
      this.exited = true
      const detail = this.stderrTail ? ` (${this.stderrTail.slice(-200)})` : ''
      this.failAllPending(
        new Error(
          `plugin "${this.integrationId}" exited (code=${code ?? 'null'}, signal=${signal ?? 'null'})${detail}`,
        ),
      )
      if (!this.closed) {
        this.onExit?.({ code, signal, stderr: this.stderrTail })
      }
    })
  }

  async request<T = unknown>(
    method: string,
    params?: Record<string, unknown>,
    timeoutMs = this.settings.timeoutMs ?? DEFAULT_TIMEOUT_MS,
  ): Promise<T> {
    if (this.closed || this.exited || !this.proc) {
      throw Object.assign(new Error(`plugin "${this.integrationId}" is not running`), {
        status: 503,
        transient: true,
      })
    }
    const id = this.nextId++
    const frame = `${JSON.stringify({ jsonrpc: '2.0', id, method, ...(params !== undefined ? { params } : {}) })}\n`
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id)
        reject(
          Object.assign(
            new Error(`plugin "${this.integrationId}" ${method} timed out after ${timeoutMs}ms`),
            { status: 504, transient: true },
          ),
        )
      }, timeoutMs)
      timer.unref()
      this.pending.set(id, { resolve: resolve as (v: unknown) => void, reject, timer })
      try {
        this.proc!.stdin.write(frame, 'utf8')
      } catch (err) {
        clearTimeout(timer)
        this.pending.delete(id)
        reject(err instanceof Error ? err : new Error(String(err)))
      }
    })
  }

  notify(method: string, params?: Record<string, unknown>): boolean {
    if (this.closed || this.exited || !this.proc || !this.proc.stdin.writable) return false
    const frame = `${JSON.stringify({ jsonrpc: '2.0', method, ...(params !== undefined ? { params } : {}) })}\n`
    try {
      this.proc.stdin.write(frame, 'utf8')
      return true
    } catch {
      return false
    }
  }

  async close(reason = 'shutdown'): Promise<void> {
    if (this.closed) return
    const proc = this.proc
    if (!proc || this.exited) {
      this.closed = true
      this.pendingLines = []
      this.lineChunks = []
      this.lineBytes = 0
      this.failAllPending(new Error(`plugin "${this.integrationId}" closed`))
      return
    }

    // Send best-effort shutdown RPC before closing stdin.
    try {
      await this.request('shutdown', { reason }, 2_000)
    } catch {
      // Child may not implement shutdown or may already be exiting.
    }

    this.closed = true
    this.pendingLines = []
    this.lineChunks = []
    this.lineBytes = 0
    this.failAllPending(new Error(`plugin "${this.integrationId}" closed`))

    try {
      proc.stdin.end()
    } catch {
      // Ignore already-closed stdin.
    }

    await new Promise<void>((resolve) => {
      if (this.exited) {
        resolve()
        return
      }
      let settled = false
      let sigkillTimer: NodeJS.Timeout | undefined
      const finish = () => {
        if (settled) return
        settled = true
        clearTimeout(sigtermTimer)
        if (sigkillTimer) clearTimeout(sigkillTimer)
        proc.off('exit', finish)
        resolve()
      }
      proc.once('exit', finish)
      const sigtermTimer = setTimeout(() => {
        if (this.exited) {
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
          if (!this.exited) {
            try {
              proc.kill('SIGKILL')
            } catch {
              // Ignore already gone.
            }
          }
          finish()
        }, DEFAULT_SIGKILL_DELAY_MS)
        sigkillTimer.unref()
      }, this.gracefulStopMs)
      sigtermTimer.unref()
    })
  }

  private handleStdoutChunk(chunk: Buffer): void {
    if (this.closed) return
    let start = 0
    while (start < chunk.length) {
      const nl = chunk.indexOf(0x0a, start)
      if (nl === -1) {
        const slice = chunk.subarray(start)
        if (!this.discardingOversizedLine) {
          if (this.lineBytes + slice.length > this.maxFrameBytes) {
            this.tripOversized()
          } else if (slice.length > 0) {
            this.lineChunks.push(Buffer.from(slice))
            this.lineBytes += slice.length
          }
        }
        break
      }

      const slice = chunk.subarray(start, nl)
      start = nl + 1
      if (this.discardingOversizedLine) {
        this.discardingOversizedLine = false
        continue
      }
      if (this.lineBytes + slice.length > this.maxFrameBytes) {
        this.tripOversized()
        this.discardingOversizedLine = false
        continue
      }

      let fullLine: Buffer
      if (this.lineChunks.length === 0) {
        fullLine = slice.length > 0 ? Buffer.from(slice) : Buffer.alloc(0)
      } else {
        if (slice.length > 0) this.lineChunks.push(Buffer.from(slice))
        fullLine = Buffer.concat(this.lineChunks, this.lineBytes + slice.length)
        this.lineChunks = []
        this.lineBytes = 0
      }

      if (fullLine.length > 0 && fullLine[fullLine.length - 1] === 0x0d) {
        fullLine = fullLine.subarray(0, fullLine.length - 1)
      }
      if (fullLine.length === 0) continue

      this.pendingLines.push(fullLine)
      if (!this.stdoutPaused && this.pendingLines.length >= this.maxPendingFrames && this.proc) {
        this.stdoutPaused = true
        this.pauseCount += 1
        this.proc.stdout.pause()
      }
    }
    this.scheduleDrain()
  }

  private tripOversized(): void {
    this.discardingOversizedLine = true
    this.lineChunks = []
    this.lineBytes = 0
    this.oversizedCount += 1
    this.onProtocolError?.('frame_too_large')
  }

  private scheduleDrain(): void {
    if (this.drainScheduled || this.closed || this.pendingLines.length === 0) return
    this.drainScheduled = true
    setImmediate(() => this.drainBatch())
  }

  private drainBatch(): void {
    this.drainScheduled = false
    if (this.closed) return
    const batchCount = Math.min(this.maxBatchPerTick, this.pendingLines.length)
    for (let i = 0; i < batchCount; i++) {
      const line = this.pendingLines.shift()!
      this.processLine(line)
      if (this.closed) return
    }
    if (
      this.stdoutPaused &&
      this.pendingLines.length <= Math.floor(this.maxPendingFrames / 2) &&
      this.proc
    ) {
      this.stdoutPaused = false
      this.proc.stdout.resume()
    }
    if (this.pendingLines.length > 0) {
      this.scheduleDrain()
    }
  }

  private processLine(line: Buffer): void {
    let msg: Record<string, unknown>
    try {
      const parsed: unknown = JSON.parse(line.toString('utf8'))
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
        this.onProtocolError?.('invalid_rpc_frame')
        return
      }
      msg = parsed as Record<string, unknown>
    } catch {
      this.onProtocolError?.('invalid_json')
      return
    }

    const hasId = 'id' in msg && msg.id !== undefined && msg.id !== null
    const hasMethod = typeof msg.method === 'string' && msg.method.length > 0

    if (hasId && !hasMethod) {
      const rpc = msg as unknown as JsonRpcResponse
      const numId = typeof rpc.id === 'number' ? rpc.id : Number(rpc.id)
      const pending = this.pending.get(numId)
      if (!pending) return
      this.pending.delete(numId)
      clearTimeout(pending.timer)
      if (rpc.error) {
        const status =
          typeof rpc.error.data?.status === 'number' ? rpc.error.data.status : undefined
        const retryable =
          typeof rpc.error.data?.retryable === 'boolean'
            ? rpc.error.data.retryable
            : status === undefined || status === 408 || status === 429 || status >= 500
        const err = Object.assign(new Error(rpc.error.message || 'plugin RPC error'), {
          code: rpc.error.code,
          ...(status !== undefined ? { status } : {}),
          transient: retryable,
        })
        pending.reject(err)
      } else {
        pending.resolve(rpc.result)
      }
      return
    }

    if (hasMethod && !hasId) {
      this.onNotification?.(msg.method as string, msg.params)
      return
    }

    this.onProtocolError?.('invalid_rpc_frame')
  }

  private failAllPending(err: Error): void {
    for (const [id, p] of this.pending.entries()) {
      clearTimeout(p.timer)
      p.reject(err)
      this.pending.delete(id)
    }
  }
}
