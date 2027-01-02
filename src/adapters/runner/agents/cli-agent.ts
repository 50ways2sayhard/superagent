// Shared machinery for headless agent CLIs (Claude Code, Codex, pi): one process per turn in its
// own process group, LF-delimited JSON events, the superagent-report protocol with in-session
// repair (§7.3), a clean environment, and the run archive. Subclasses say how to build argv,
// how to read their event stream, and where their agent looks for Skills.
import { spawn, execFile, type ChildProcess } from 'node:child_process'
import { tmpdir } from 'node:os'
import type { Readable } from 'node:stream'
import { StringDecoder } from 'node:string_decoder'
import { INHERITED_SESSION_VARS, isBlockedProfileEnvKey } from '../../../protocol/assignment.ts'
import { cleanReport } from '../../../protocol/report.ts'
import type {
  AgentAdapter,
  AgentEvent,
  AssignmentContext,
  ProbeResult,
  RuntimeAuthStatus,
  SessionHandle,
} from './adapter.ts'

export const REPORT_INSTRUCTIONS = `You are a worker for SuperAgent. When you finish this turn, end your final message with exactly one block:

\`\`\`superagent-report
{"status": "ready" | "waiting" | "blocked" | "failed" | "dropped", "summary": "<direct reply to the human>", "pr": "<pull request URL, if you opened or updated one>"}
\`\`\`

Only the superagent-report block is delivered to the human; anything written outside it is recorded only as internal run activity. During multi-step or long-running work, briefly output a concise 1-line progress note before major phases (e.g. diagnosis complete, starting edits, running verification tests) so a human watching the live feed can track progress without waiting in silence — keep in mind those interim lines are progress-only and never reach the orchestrator, so still put your final answer inside superagent-report. Put your complete answer directly inside "summary" (or "deliverable" for a structured document), speaking directly to the human — never write the answer outside the block and then describe it in the third person ("explained to the user...") inside "summary".

When you were asked to review, also include "verdict": "approve" or "changes".
When the result is something for a person to read (a digest, a report, findings), also include
"deliverable": {"kind": "document" | "report" | "handoff", "title": "<short title>", "body": "<the full text, markdown>", "links": ["<url>", ...]} (omit "kind" or use "handoff" for internal step handoffs to an orchestrator, use "document" or "report" for final human-facing deliverables, and never attach "deliverable" on waiting/blocked/failed — put those in "summary").
To ask for follow-on work by another agent, include "emit": [{"key": "<id>", "topic": "<kind of work>", "text": "<what is needed>"}];
the same key means the same request (sent once per ticket), so use a new key for a new request; it only runs if a rule allows that topic.
To be woken up later in this same session (e.g. to check CI), report "waiting" and include
"later": {"key": "<id>", "after_seconds": <n>, "about": "<what to check>"}; a newer later with the same key replaces it.

- ready: the work is done (include "pr" if you opened a pull request; add "needsDecision": true ONLY if a human decision or sign-off is genuinely required before closing).
- waiting: you need input from a human; ask in "summary".
- blocked / failed: you cannot proceed; explain why.
- dropped: there is nothing to do.
If you worked on a git branch, push it before reporting ready.`

export const REPAIR_PROMPT =
  'Your last message did not end with a valid superagent-report block. Do not redo any work and do not call any tools: ' +
  'only rewrite your final message so that it ends with exactly one superagent-report block as specified, with your full reply to the human inside "summary" (or "deliverable").'

// For CLIs without a system-prompt flag: the instructions lead the first prompt of a session.
export function withInstructions(prompt: string): string {
  return `${REPORT_INSTRUCTIONS}\n\n---\n\n${prompt}`
}

const MAX_REPAIRS = 2
const CANCEL_GRACE_MS = 10_000

export type TurnMode = 'new' | 'resume' | 'fork' | 'repair'

export type TurnEnd =
  | { ok: true; text: string }
  | { ok: false; error: Extract<AgentEvent, { type: 'error' }> }

// Reads one turn's stdout. `line` sees each parsed JSON line; `end` decides the outcome.
export interface TurnReader {
  line(msg: any): AgentEvent[]
  end(exitCode: number | null, stderr: string): TurnEnd
}

export interface CliHandle extends SessionHandle {
  ctx: AssignmentContext
  child: ChildProcess
  cancelled?: boolean
}

export interface CliAuthProbeOptions {
  args: string[]
  timeoutDetail: string
  unauthenticatedDetail: string
  timeoutMs?: number
  parseJson?: (
    parsed: Record<string, unknown>,
  ) => { authenticated: boolean; authDetail?: string } | undefined
}

const UNKNOWN_AUTH_CMD_RE =
  /unknown (?:command|subcommand|option)|unrecognized (?:command|subcommand|option)|invalid (?:command|option)/i
const UNAUTHENTICATED_RE =
  /not logged in|not authenticated|unauthenticated|logged out|please log in|login required/i
const AUTHENTICATED_RE = /\blogged in\b|\bauthenticated\b/i

export abstract class CliAgent implements AgentAdapter {
  abstract kind: string
  bin: string
  protected profileEnv?: Record<string, string>

  constructor(bin: string, profileEnv?: Record<string, string>) {
    this.bin = bin
    this.profileEnv =
      profileEnv && Object.keys(profileEnv).length > 0 ? { ...profileEnv } : undefined
  }

  // The session id to start with: chosen up front when the CLI lets us, '' when it only tells us.
  protected abstract newRef(ctx: AssignmentContext): string
  protected abstract args(
    ctx: AssignmentContext,
    prompt: string,
    ref: string,
    mode: TurnMode,
  ): string[]
  protected abstract reader(h: CliHandle): TurnReader
  // Make the pinned Skills visible to this agent (§9.3). Called once per Assignment.
  protected installSkills(_ctx: AssignmentContext): void | Promise<void> {}
  // Allow subclasses to adjust the clean child environment without reading process.env directly.
  protected env(_ctx: AssignmentContext, base: NodeJS.ProcessEnv): NodeJS.ProcessEnv {
    return base
  }

  // Optional lightweight auth check run after `--version` succeeds. Must never invoke billable
  // model endpoints, fail probe().ok, or expose secret values.
  protected async probeAuth(
    _env: NodeJS.ProcessEnv,
  ): Promise<{ authStatus: RuntimeAuthStatus; authDetail?: string }> {
    return { authStatus: 'unknown' }
  }

  protected execProbe(
    args: string[],
    env: NodeJS.ProcessEnv,
    timeoutMs = 4_000,
  ): Promise<{
    ok: boolean
    code: number | null
    stdout: string
    stderr: string
    timedOut: boolean
  }> {
    return new Promise((resolve) => {
      execFile(
        this.bin,
        args,
        { timeout: timeoutMs, env, cwd: tmpdir() },
        (err, stdout, stderr) => {
          const out = String(stdout ?? '')
          const errOut = String(stderr ?? '')
          if (!err) {
            return resolve({ ok: true, code: 0, stdout: out, stderr: errOut, timedOut: false })
          }
          const e = err as NodeJS.ErrnoException & { killed?: boolean; code?: number | string }
          const timedOut = Boolean(e.killed || e.code === 'ETIMEDOUT')
          const code = typeof e.code === 'number' ? e.code : null
          resolve({ ok: false, code, stdout: out, stderr: errOut, timedOut })
        },
      )
    })
  }

  protected async probeCliAuth(
    env: NodeJS.ProcessEnv,
    opts: CliAuthProbeOptions,
  ): Promise<{ authStatus: RuntimeAuthStatus; authDetail?: string }> {
    const res = await this.execProbe(opts.args, env, opts.timeoutMs ?? 4_000)
    if (res.timedOut) {
      return { authStatus: 'unknown', authDetail: opts.timeoutDetail }
    }
    const cleanOut = stripAnsi(res.stdout).trim()
    const cleanErr = stripAnsi(res.stderr).trim()
    if (cleanOut.startsWith('{') && opts.parseJson) {
      try {
        const parsed = JSON.parse(cleanOut) as Record<string, unknown>
        const jsonAuth = opts.parseJson(parsed)
        if (jsonAuth !== undefined) {
          return jsonAuth.authenticated
            ? {
                authStatus: 'authenticated',
                authDetail: jsonAuth.authDetail ?? 'CLI session active',
              }
            : {
                authStatus: 'unauthenticated',
                authDetail: jsonAuth.authDetail ?? opts.unauthenticatedDetail,
              }
        }
      } catch {
        // Fall through to plain-text parsing.
      }
    }
    const combined = [cleanOut, cleanErr].filter(Boolean).join('\n')
    if (UNKNOWN_AUTH_CMD_RE.test(combined)) {
      return { authStatus: 'unknown' }
    }
    if (UNAUTHENTICATED_RE.test(combined)) {
      return { authStatus: 'unauthenticated', authDetail: opts.unauthenticatedDetail }
    }
    if (res.ok && AUTHENTICATED_RE.test(combined)) {
      return { authStatus: 'authenticated', authDetail: 'CLI session active' }
    }
    return { authStatus: 'unknown' }
  }

  async probe(envOverride?: NodeJS.ProcessEnv): Promise<ProbeResult> {
    const env = cleanEnv(envOverride ?? process.env)
    const versionRes = await new Promise<ProbeResult>((resolve) => {
      execFile(this.bin, ['--version'], { timeout: 10_000, env }, (err, stdout) => {
        if (err) return resolve({ ok: false, error: err.message })
        const version = /\d+\.\d+\.\d+/.exec(stdout)?.[0]
        resolve(
          version
            ? { ok: true, version }
            : { ok: false, error: `unexpected --version output: ${stdout.trim()}` },
        )
      })
    })
    if (!versionRes.ok) return versionRes
    let auth: { authStatus: RuntimeAuthStatus; authDetail?: string } = { authStatus: 'unknown' }
    try {
      auth = await this.probeAuth(env)
    } catch {
      auth = { authStatus: 'unknown' }
    }
    return {
      ...versionRes,
      authStatus: auth.authStatus,
      ...(auth.authDetail ? { authDetail: auth.authDetail } : {}),
    }
  }

  async start(ctx: AssignmentContext): Promise<SessionHandle> {
    if (ctx.skills?.length) await this.installSkills(ctx)
    const ref = ctx.resumeRef ?? this.newRef(ctx)
    const handle: CliHandle = { ref, ctx, child: undefined as unknown as ChildProcess }
    const mode: TurnMode = ctx.resumeRef ? (ctx.forkSession ? 'fork' : 'resume') : 'new'
    handle.child = this.spawnTurn(handle, ctx.prompt, mode, 'work')
    return handle
  }

  async *events(h: SessionHandle): AsyncIterable<AgentEvent> {
    const handle = h as CliHandle
    for (let repairs = 0; ; repairs++) {
      const turn = yield* this.readTurn(handle, repairs > 0)
      if (!turn.ok) {
        if (!handle.cancelled) yield turn.error
        return
      }
      if (handle.cancelled) return
      const report = parseReport(turn.text)
      if (report) {
        yield report
        break
      }
      if (repairs === MAX_REPAIRS || !handle.ref) {
        yield {
          type: 'report',
          status: 'blocked',
          summary: `The agent finished without a readable report. Its last message:\n\n${turn.text.trim()}`,
        }
        break
      }
      // Ask for the report again without redoing any work (same session).
      handle.child = this.spawnTurn(handle, REPAIR_PROMPT, 'repair', 'repair')
    }
    yield { type: 'turn_end' }
  }

  async cancel(h: SessionHandle): Promise<void> {
    const handle = h as CliHandle
    handle.cancelled = true
    const { child } = handle
    if (child.exitCode !== null || child.signalCode !== null || child.pid === undefined) return
    const exited = new Promise<void>((r) => child.once('exit', () => r()))
    killGroup(child.pid, 'SIGTERM')
    const timer = setTimeout(() => killGroup(child.pid!, 'SIGKILL'), CANCEL_GRACE_MS)
    await exited
    clearTimeout(timer)
    // The leader may exit first; make sure nothing it started is left behind.
    killGroup(child.pid, 'SIGKILL')
  }

  private spawnTurn(
    h: CliHandle,
    prompt: string,
    mode: TurnMode,
    purpose: 'work' | 'repair',
  ): ChildProcess {
    const { ctx } = h
    const args = this.args(ctx, prompt, h.ref, mode)
    const baseEnv = cleanEnv()
    const safeProfileEnv: Record<string, string> = {}
    if (this.profileEnv) {
      for (const [k, v] of Object.entries(this.profileEnv)) {
        // Defense-in-depth: never allow profileEnv to re-inject SA_*, inherited session vars,
        // or dynamic loader/runtime injection vars even if constructed programmatically.
        if (!isBlockedProfileEnvKey(k)) {
          safeProfileEnv[k] = v
        }
      }
    }
    const safeProjectEnv: Record<string, string> = {}
    if (ctx.env) {
      for (const [k, v] of Object.entries(ctx.env)) {
        if (!isBlockedProfileEnvKey(k)) {
          safeProjectEnv[k] = v
        }
      }
    }
    const mergedEnv: NodeJS.ProcessEnv =
      Object.keys(safeProfileEnv).length > 0 || Object.keys(safeProjectEnv).length > 0
        ? { ...baseEnv, ...safeProfileEnv, ...safeProjectEnv }
        : baseEnv
    const env = {
      ...this.env(ctx, mergedEnv),
      SA_TICKET: ctx.ticketId,
      SA_ASSIGNMENT: ctx.assignmentId,
      SA_NAME: ctx.shortName,
      SA_DIR: ctx.dir,
    }
    ctx.archive?.process({ purpose, argv: args, cwd: ctx.dir, envNames: Object.keys(env).sort() })
    // Own process group, so cancel can stop everything the agent started.
    return spawn(this.bin, args, {
      cwd: ctx.dir,
      stdio: ['ignore', 'pipe', 'pipe'],
      detached: true,
      env,
    })
  }

  private async *readTurn(h: CliHandle, isRepair = false): AsyncGenerator<AgentEvent, TurnEnd> {
    const child = h.child
    const archive = h.ctx.archive
    let spawnError = ''
    let recordedExit = false
    const exited = new Promise<number | null>((resolve) => {
      child.once('exit', (code) => resolve(code))
      child.once('error', (err) => {
        spawnError = err.message
        archive?.stderr(`${err.message}\n`)
        resolve(-1)
      })
    })
    let stderr = ''
    child.stderr!.on('data', (d) => {
      stderr += d
      archive?.stderr(String(d))
    })
    const reader = this.reader(h)
    try {
      for await (const line of lines(child.stdout!)) {
        if (!line.trim()) continue
        archive?.stdout(line)
        let msg: any
        try {
          msg = JSON.parse(line)
        } catch {
          continue
        }
        for (const ev of reader.line(msg)) {
          if (isRepair && ev.type === 'usage') {
            yield { ...ev, repair: true }
          } else {
            yield ev
          }
        }
      }
      const code = await exited
      recordedExit = true
      archive?.exit(code)
      return reader.end(code, stderr || spawnError)
    } finally {
      if (!recordedExit) {
        recordedExit = true
        if (child.exitCode === null && child.signalCode === null && !h.cancelled) {
          // Consumer exited abnormally (e.g. threw inside `for await`) without cancelling;
          // terminate the child so awaiting exit cannot hang forever.
          await this.cancel(h)
        }
        const code =
          child.exitCode !== null || child.signalCode !== null ? child.exitCode : await exited
        archive?.exit(code)
      }
    }
  }
}

// Split on LF only: JSON may legally contain U+2028/U+2029, which readline treats as line breaks.
export async function* lines(stream: Readable): AsyncIterable<string> {
  const decoder = new StringDecoder('utf8')
  const parts: string[] = []
  for await (const chunk of stream) {
    const text = typeof chunk === 'string' ? chunk : decoder.write(chunk)
    let start = 0
    let nl = text.indexOf('\n', start)
    while (nl !== -1) {
      const seg = text.slice(start, nl)
      if (parts.length > 0) {
        if (seg) parts.push(seg)
        yield parts.join('')
        parts.length = 0
      } else {
        yield seg
      }
      start = nl + 1
      nl = text.indexOf('\n', start)
    }
    if (start < text.length) {
      parts.push(start === 0 ? text : text.slice(start))
    }
  }
  const tail = decoder.end()
  if (tail) parts.push(tail)
  if (parts.length > 0) {
    yield parts.join('')
  }
}

export function parseReport(text: string): Extract<AgentEvent, { type: 'report' }> | null {
  const m = /```superagent-report\s*\n([\s\S]*?)\n```/.exec(text)
  if (!m) return null
  try {
    const r = cleanReport(JSON.parse(m[1]))
    return r ? { type: 'report', ...r } : null
  } catch {
    return null
  }
}

const BUDGET_OR_TURN_LIMIT_ERROR =
  /error_max_turns|error_max_budget_usd|exceeded (?:the )?max(?:imum)? (?:budget|turns)|reached max(?:imum)? (?:budget|turns)|budget (?:limit )?(?:exceeded|reached)|max(?:_budget_usd|_turns) exceeded/i

const ENVIRONMENT_ERROR =
  /model is no longer available|switch to a different model|model\s+\S+\s+not found|unsupported model|invalid model|not logged in|please log in|authentication_error|invalid[_ ]api[_ ]key|credit balance is too low|local directory not found|local path is not a directory|\bENOENT\b|\bEACCES\b|unknown option|unrecognized option|invalid_request_error|permission_error|not_found_error|invalid git clone arguments|repository not found|could not read from remote repository|authentication failed/i

// Usage / rate limits wait for the reset instead of burning retries (§12). Message shapes are
// best-effort per CLI; "...|<epoch seconds>" carries a reset time.
export function classifyError(
  message: string,
  quota = /usage limit|limit reached|rate limit|\b429\b/i,
): Extract<AgentEvent, { type: 'error' }> {
  // Check budget/turn limit errors before `quota` so messages like "Budget limit reached" or
  // "Reached maximum budget ($2.00)" are never misclassified and retried as quota/rate limits.
  if (BUDGET_OR_TURN_LIMIT_ERROR.test(message)) {
    return { type: 'error', message, kind: 'environment' }
  }
  if (quota.test(message)) {
    const epoch = /\|(\d{9,})\s*$/.exec(message)
    return {
      type: 'error',
      message,
      kind: 'quota',
      ...(epoch ? { retryAt: Number(epoch[1]) * 1000 } : {}),
    }
  }
  if (ENVIRONMENT_ERROR.test(message)) {
    return { type: 'error', message, kind: 'environment' }
  }
  return { type: 'error', message }
}

function killGroup(pid: number, signal: NodeJS.Signals) {
  try {
    process.kill(-pid, signal)
  } catch {}
}

// eslint-disable-next-line no-control-regex
const ANSI_ESCAPE = /\x1B\[[0-9;?]*[ -/]*[@-~]/g

export function stripAnsi(text: string): string {
  return text.replace(ANSI_ESCAPE, '')
}

export function cleanEnv(source: NodeJS.ProcessEnv = process.env): NodeJS.ProcessEnv {
  const env = { ...source }
  for (const k of INHERITED_SESSION_VARS) delete env[k]
  for (const k of Object.keys(env)) if (k.startsWith('SA_')) delete env[k]
  return env
}
