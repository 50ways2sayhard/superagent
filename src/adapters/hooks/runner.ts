// Shell hook runner adapter: executes deterministic `command` hooks in their own process group,
// writes context JSON & combined log under `<hubDir>/.hooks/`, enforces timeouts, and guards log reads.
// Zero runtime imports from `src/hub/`.
import { spawn, type ChildProcess } from 'node:child_process'
import { createWriteStream } from 'node:fs'
import { mkdir, open, realpath, stat, writeFile } from 'node:fs/promises'
import { join, resolve, sep } from 'node:path'
import { expandHome } from '../../config/path.ts'
import {
  MAX_HOOK_TIMEOUT_MS,
  MIN_HOOK_TIMEOUT_MS,
  type HookExecutionRequest,
  type HookExecutionResult,
  type HookRunnerPort,
} from '../../protocol/hooks.ts'
import { truncateHeadTail } from '../../protocol/text.ts'
import { cleanEnv } from '../runner/agents/cli-agent.ts'

const MAX_CAPTURE_BYTES = 128 * 1024
const HALF_CAPTURE_BYTES = Math.floor(MAX_CAPTURE_BYTES / 2)
const MAX_STREAM_CAPTURE_BYTES = 32 * 1024
const KILL_GRACE_MS = 1_500
const SUMMARY_MAX_CHARS = 1_200

const SECRET_ENV_VARS = [
  'ANTHROPIC_API_KEY',
  'OPENAI_API_KEY',
  'GOOGLE_API_KEY',
  'GEMINI_API_KEY',
  'DEEPSEEK_API_KEY',
  'OPENROUTER_API_KEY',
  'GITHUB_TOKEN',
  'GH_TOKEN',
]

function sanitizeEnvKey(raw: string): string {
  return raw
    .toUpperCase()
    .replace(/[^A-Z0-9]+/g, '_')
    .replace(/^_+|_+$/g, '')
}

function buildHookEnv(req: HookExecutionRequest, contextPath: string): NodeJS.ProcessEnv {
  const env = cleanEnv()
  for (const key of SECRET_ENV_VARS) delete env[key]
  for (const key of Object.keys(env)) {
    if (key.startsWith('SUPERAGENT_')) delete env[key]
  }
  if (req.dryRun) {
    env.SUPERAGENT_HOOK_DRY_RUN = '1'
  }
  env.SA_HOOK_ID = req.hookId
  env.SA_HOOK_RUN_ID = req.runId
  env.SA_HOOK_EVENT = req.event
  env.SA_PLAN_ID = String(req.context.plan.id)
  env.SA_PLAN_SLUG = req.context.plan.slug
  env.SA_PLAN_STATUS = req.context.plan.status
  env.SA_HOOK_CONTEXT_FILE = contextPath
  if (req.context.project) {
    if (req.context.project.id) env.SA_PROJECT_ID = req.context.project.id
    env.SA_PROJECT_NAME = req.context.project.name
    if (req.context.project.dir) env.SA_PROJECT_DIR = req.context.project.dir
  }
  for (const [k, v] of Object.entries(req.context.vars)) {
    const safeKey = sanitizeEnvKey(k)
    if (safeKey) env[`SA_VAR_${safeKey}`] = v
  }
  return env
}

function killGroup(pid: number, signal: NodeJS.Signals): void {
  try {
    process.kill(-pid, signal)
  } catch {
    // Process group already exited.
  }
}

function trimUtf8Lead(buf: Buffer): Buffer {
  let start = 0
  while (start < buf.length && start < 3 && (buf[start]! & 0xc0) === 0x80) {
    start++
  }
  return start > 0 ? buf.subarray(start) : buf
}

function trimUtf8Trail(buf: Buffer): Buffer {
  const len = buf.length
  if (len === 0) return buf
  const last = buf[len - 1]!
  if ((last & 0x80) === 0) return buf
  let lead = len - 1
  while (lead > 0 && len - lead < 4 && (buf[lead]! & 0xc0) === 0x80) {
    lead--
  }
  const b = buf[lead]!
  let expected = 0
  if ((b & 0xe0) === 0xc0) expected = 2
  else if ((b & 0xf0) === 0xe0) expected = 3
  else if ((b & 0xf8) === 0xf0) expected = 4
  else return buf
  return len - lead < expected ? buf.subarray(0, lead) : buf
}

function createBoundedStreamCapture(maxBytes: number) {
  const half = Math.max(1, Math.floor(maxBytes / 2))
  const headChunks: Buffer[] = []
  let headBytes = 0
  const tailRing = Buffer.alloc(half)
  let tailPos = 0
  let tailFilled = 0
  let totalBytes = 0

  const appendTail = (chunk: Buffer) => {
    const len = chunk.length
    if (len === 0) return
    if (len >= half) {
      chunk.copy(tailRing, 0, len - half, len)
      tailPos = 0
      tailFilled = half
      return
    }
    const firstPart = Math.min(len, half - tailPos)
    chunk.copy(tailRing, tailPos, 0, firstPart)
    if (firstPart < len) {
      chunk.copy(tailRing, 0, firstPart, len)
    }
    tailPos = (tailPos + len) % half
    tailFilled = Math.min(half, tailFilled + len)
  }

  const getTailBuffer = (): Buffer => {
    if (tailFilled === 0) return Buffer.alloc(0)
    if (tailFilled < half) return tailRing.subarray(0, tailFilled)
    if (tailPos === 0) return tailRing
    return Buffer.concat([tailRing.subarray(tailPos), tailRing.subarray(0, tailPos)])
  }

  return {
    push(chunk: Buffer) {
      if (chunk.length === 0) return
      totalBytes += chunk.length
      if (headBytes < half) {
        const take = Math.min(chunk.length, half - headBytes)
        headChunks.push(chunk.subarray(0, take))
        headBytes += take
      }
      appendTail(chunk)
    },
    toString(): string {
      if (totalBytes === 0) return ''
      const tailBuf = getTailBuffer()
      const combined =
        totalBytes <= maxBytes
          ? Buffer.concat([
              ...headChunks,
              tailBuf.subarray(Math.max(0, tailBuf.length - Math.max(0, totalBytes - headBytes))),
            ])
          : Buffer.concat([
              trimUtf8Trail(Buffer.concat(headChunks)),
              Buffer.from('\n... (output truncated) ...\n'),
              trimUtf8Lead(tailBuf),
            ])
      return combined.toString('utf8')
    },
  }
}

export interface ShellHookRunnerOptions {
  hooksDir: string
}

export class ShellHookRunner implements HookRunnerPort {
  readonly hooksDir: string
  private readonly active = new Map<string, ChildProcess>()
  private closed = false

  constructor(opts: ShellHookRunnerOptions) {
    this.hooksDir = resolve(expandHome(opts.hooksDir))
  }

  async run(req: HookExecutionRequest): Promise<HookExecutionResult> {
    const startedAt = Date.now()
    const safeRunId = req.runId.replace(/[^a-zA-Z0-9._-]/g, '_')
    const contextPath = join(this.hooksDir, `${safeRunId}.context.json`)
    const logPath = join(this.hooksDir, `${safeRunId}.log`)
    const abortedResult = (): HookExecutionResult => ({
      status: 'failed',
      durationMs: Math.max(0, Date.now() - startedAt),
      error: 'aborted during hub shutdown',
      logPath,
      contextPath,
    })

    if (this.closed) return abortedResult()
    await mkdir(this.hooksDir, { recursive: true, mode: 0o700 })
    if (this.closed) return abortedResult()

    await writeFile(contextPath, JSON.stringify(req.context, null, 2), {
      encoding: 'utf8',
      mode: 0o600,
    })
    if (this.closed) return abortedResult()

    const resolvedCwd = resolve(expandHome(req.cwd))
    let cwdIsDir = false
    try {
      cwdIsDir = (await stat(resolvedCwd)).isDirectory()
    } catch {
      cwdIsDir = false
    }
    if (this.closed) return abortedResult()
    if (!cwdIsDir) {
      const msg = `working directory not found: ${resolvedCwd}`
      await writeFile(logPath, `${msg}\n`, { encoding: 'utf8', mode: 0o600 })
      return {
        status: 'failed',
        durationMs: Math.max(0, Date.now() - startedAt),
        error: msg,
        stdout: '',
        stderr: '',
        timedOut: false,
        logPath,
        contextPath,
      }
    }

    const timeoutMs = Math.min(
      MAX_HOOK_TIMEOUT_MS,
      Math.max(MIN_HOOK_TIMEOUT_MS, Math.floor(req.timeoutMs)),
    )
    const env = buildHookEnv(req, contextPath)

    if (this.closed) return abortedResult()
    const logStream = createWriteStream(logPath, { flags: 'w', mode: 0o600 })
    let logWriteEnabled = true
    let activeChild: ChildProcess | undefined
    let waitingForDrain = false
    const resumeChildStreams = () => {
      if (!waitingForDrain) return
      waitingForDrain = false
      logStream.off('drain', resumeChildStreams)
      activeChild?.stdout?.resume()
      activeChild?.stderr?.resume()
    }
    logStream.on('error', () => {
      logWriteEnabled = false
      resumeChildStreams()
    })

    const headChunks: Buffer[] = []
    let headBytes = 0
    const tailRing = Buffer.alloc(HALF_CAPTURE_BYTES)
    let tailPos = 0
    let tailFilled = 0
    let totalBytes = 0

    const appendTail = (chunk: Buffer) => {
      const len = chunk.length
      if (len === 0) return
      if (len >= HALF_CAPTURE_BYTES) {
        chunk.copy(tailRing, 0, len - HALF_CAPTURE_BYTES, len)
        tailPos = 0
        tailFilled = HALF_CAPTURE_BYTES
        return
      }
      const firstPart = Math.min(len, HALF_CAPTURE_BYTES - tailPos)
      chunk.copy(tailRing, tailPos, 0, firstPart)
      if (firstPart < len) {
        chunk.copy(tailRing, 0, firstPart, len)
      }
      tailPos = (tailPos + len) % HALF_CAPTURE_BYTES
      tailFilled = Math.min(HALF_CAPTURE_BYTES, tailFilled + len)
    }

    const getTailBuffer = (): Buffer => {
      if (tailFilled === 0) return Buffer.alloc(0)
      if (tailFilled < HALF_CAPTURE_BYTES) {
        return tailRing.subarray(0, tailFilled)
      }
      if (tailPos === 0) {
        return tailRing
      }
      return Buffer.concat([tailRing.subarray(tailPos), tailRing.subarray(0, tailPos)])
    }

    const capture = (chunk: Buffer) => {
      totalBytes += chunk.length
      if (headBytes < HALF_CAPTURE_BYTES) {
        const take = Math.min(chunk.length, HALF_CAPTURE_BYTES - headBytes)
        headChunks.push(chunk.subarray(0, take))
        headBytes += take
      }
      appendTail(chunk)
      if (logWriteEnabled) {
        try {
          if (!logStream.write(chunk) && !waitingForDrain && activeChild) {
            waitingForDrain = true
            activeChild.stdout?.pause()
            activeChild.stderr?.pause()
            logStream.once('drain', resumeChildStreams)
          }
        } catch {
          logWriteEnabled = false
          resumeChildStreams()
        }
      }
    }

    const buildSummary = (): string | undefined => {
      const tailBuf = getTailBuffer()
      const combined =
        totalBytes <= MAX_CAPTURE_BYTES
          ? Buffer.concat([
              ...headChunks,
              tailBuf.subarray(Math.max(0, tailBuf.length - Math.max(0, totalBytes - headBytes))),
            ])
          : Buffer.concat([
              trimUtf8Trail(Buffer.concat(headChunks)),
              Buffer.from('\n... (log truncated) ...\n'),
              trimUtf8Lead(tailBuf),
            ])
      const text = combined.toString('utf8').trim()
      if (!text) return undefined
      return truncateHeadTail(text, { maxChars: SUMMARY_MAX_CHARS, pointer: 'see full hook log' })
        .text
    }

    const closeLogStream = (): Promise<void> => {
      const shouldEnd = logWriteEnabled
      logWriteEnabled = false
      resumeChildStreams()
      if (logStream.closed || logStream.destroyed) return Promise.resolve()
      return new Promise<void>((resolveClose) => {
        let done = false
        const onDone = () => {
          if (done) return
          done = true
          logStream.off('close', onDone)
          logStream.off('error', onDone)
          resolveClose()
        }
        logStream.once('close', onDone)
        logStream.once('error', onDone)
        if (!shouldEnd) {
          logStream.destroy()
          return
        }
        try {
          logStream.end()
        } catch {
          onDone()
        }
      })
    }

    return new Promise<HookExecutionResult>((resolveResult) => {
      let settled = false
      let timedOut = false
      let killTimer: NodeJS.Timeout | undefined
      const stdoutCapture = createBoundedStreamCapture(MAX_STREAM_CAPTURE_BYTES)
      const stderrCapture = createBoundedStreamCapture(MAX_STREAM_CAPTURE_BYTES)

      let child: ChildProcess
      try {
        child = spawn('/bin/sh', ['-c', req.command], {
          cwd: resolvedCwd,
          env,
          detached: true,
          stdio: ['ignore', 'pipe', 'pipe'],
        })
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err)
        capture(Buffer.from(`spawn error: ${message}\n`))
        void closeLogStream().then(() =>
          resolveResult({
            status: 'failed',
            durationMs: Math.max(0, Date.now() - startedAt),
            summary: buildSummary(),
            error: message,
            stdout: stdoutCapture.toString(),
            stderr: stderrCapture.toString(),
            timedOut: false,
            logPath,
            contextPath,
          }),
        )
        return
      }
      activeChild = child
      this.active.set(req.runId, child)

      const finish = (res: HookExecutionResult) => {
        if (settled) return
        settled = true
        clearTimeout(timeoutTimer)
        if (killTimer) clearTimeout(killTimer)
        this.active.delete(req.runId)
        void closeLogStream().then(() => resolveResult(res))
      }

      const timeoutTimer = setTimeout(() => {
        timedOut = true
        if (child.pid) {
          killGroup(child.pid, 'SIGTERM')
          killTimer = setTimeout(() => {
            if (child.pid) killGroup(child.pid, 'SIGKILL')
          }, KILL_GRACE_MS)
          killTimer.unref?.()
        }
      }, timeoutMs)
      timeoutTimer.unref?.()

      child.stdout?.on('data', (d: Buffer | string) => {
        const buf = Buffer.isBuffer(d) ? d : Buffer.from(d)
        capture(buf)
        stdoutCapture.push(buf)
      })
      child.stderr?.on('data', (d: Buffer | string) => {
        const buf = Buffer.isBuffer(d) ? d : Buffer.from(d)
        capture(buf)
        stderrCapture.push(buf)
      })

      child.on('error', (err) => {
        capture(Buffer.from(`spawn error: ${err.message}\n`))
        finish({
          status: 'failed',
          durationMs: Math.max(0, Date.now() - startedAt),
          summary: buildSummary(),
          error: err.message,
          stdout: stdoutCapture.toString(),
          stderr: stderrCapture.toString(),
          timedOut: false,
          logPath,
          contextPath,
        })
      })

      child.on('close', (code, signal) => {
        const durationMs = Math.max(0, Date.now() - startedAt)
        const summary = buildSummary()
        const stdout = stdoutCapture.toString()
        const stderr = stderrCapture.toString()
        if (timedOut) {
          finish({
            status: 'timed_out',
            ...(typeof code === 'number' ? { exitCode: code } : {}),
            durationMs,
            ...(summary ? { summary } : {}),
            error: `hook timed out after ${timeoutMs}ms`,
            stdout,
            stderr,
            timedOut: true,
            logPath,
            contextPath,
          })
          return
        }
        if (code === 0 && !this.closed) {
          finish({
            status: 'succeeded',
            exitCode: 0,
            durationMs,
            ...(summary ? { summary } : {}),
            stdout,
            stderr,
            timedOut: false,
            logPath,
            contextPath,
          })
          return
        }
        const errText =
          code !== null
            ? `exited with code ${code}`
            : signal
              ? `terminated by signal ${signal}`
              : this.closed
                ? 'aborted during hub shutdown'
                : 'process exited unexpectedly'
        finish({
          status: 'failed',
          ...(typeof code === 'number' ? { exitCode: code } : {}),
          durationMs,
          ...(summary ? { summary } : {}),
          error: errText,
          stdout,
          stderr,
          timedOut: false,
          logPath,
          contextPath,
        })
      })
    })
  }

  async readLog(
    logPath: string,
    opts?: { tailBytes?: number },
  ): Promise<{ ok: true; content: string; truncated: boolean } | { ok: false; error: string }> {
    if (!logPath) {
      return { ok: false, error: 'hook log not found' }
    }
    try {
      const rootReal = await realpath(this.hooksDir)
      const targetResolved = resolve(logPath)
      const targetReal = await realpath(targetResolved)
      if (targetReal !== rootReal && !targetReal.startsWith(rootReal + sep)) {
        return { ok: false, error: 'hook log path escapes hooks directory' }
      }
      const st = await stat(targetReal)
      if (!st.isFile()) {
        return { ok: false, error: 'hook log path is not a file' }
      }
      const maxBytes = Math.min(512 * 1024, Math.max(1024, Math.floor(opts?.tailBytes ?? 65_536)))
      const truncated = st.size > maxBytes
      const readLen = truncated ? maxBytes : st.size
      const start = truncated ? st.size - maxBytes : 0
      const fh = await open(targetReal, 'r')
      try {
        const buf = Buffer.alloc(readLen)
        const { bytesRead } = await fh.read(buf, 0, readLen, start)
        const slice = buf.subarray(0, bytesRead)
        const content = (truncated ? trimUtf8Lead(slice) : slice).toString('utf8')
        return { ok: true, content, truncated }
      } finally {
        await fh.close()
      }
    } catch (err) {
      if ((err as NodeJS.ErrnoException)?.code === 'ENOENT') {
        return { ok: false, error: 'hook log not found' }
      }
      return { ok: false, error: err instanceof Error ? err.message : String(err) }
    }
  }

  async close(): Promise<void> {
    this.closed = true
    const entries = [...this.active.values()]
    for (const child of entries) {
      if (child.pid) killGroup(child.pid, 'SIGTERM')
    }
    if (entries.length === 0) return
    await new Promise<void>((r) => {
      const t = setTimeout(() => {
        for (const child of entries) {
          if (child.pid) killGroup(child.pid, 'SIGKILL')
        }
        r()
      }, KILL_GRACE_MS)
      t.unref?.()
      let remaining = entries.length
      for (const child of entries) {
        if (child.exitCode !== null || child.signalCode !== null) {
          remaining--
          if (remaining <= 0) {
            clearTimeout(t)
            r()
          }
          continue
        }
        child.once('close', () => {
          remaining--
          if (remaining <= 0) {
            clearTimeout(t)
            r()
          }
        })
      }
    })
  }
}
