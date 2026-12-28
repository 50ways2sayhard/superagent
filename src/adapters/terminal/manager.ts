// Terminal session manager: spawns login shells through the injected
// `PtyProvider`, keeps a bounded replay ring buffer per session so dropped
// WebSocket clients can catch up, and enforces caps, idle grace, and the
// SIGHUP -> SIGKILL escalation learned in the M0 spike (interactive zsh
// ignores SIGTERM; SIGHUP is correct but asynchronous).
import { existsSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { randomUUID } from 'node:crypto'
import { resolve, join } from 'node:path'
import type { RawWsPeer } from '../../protocol/ws.ts'
import type { PtyProcess, PtyProvider, TerminalSessionSummary } from './types.ts'

export interface TerminalManagerOptions {
  ptyProvider: PtyProvider
  maxSessions?: number
  graceMs?: number
  replayBufferBytes?: number
  killEscalationMs?: number
  now?: () => number
  log?: (event: string, fields: Record<string, unknown>) => void
}

interface SessionUser {
  login: string
}

interface ManagedSession {
  id: string
  pty: PtyProcess
  shell: string
  cwd: string
  cols: number
  rows: number
  peer: RawWsPeer | null
  exited: boolean
  exitCode: number | null
  exitSignal: number | undefined
  replay: Buffer[]
  replayBytes: number
  graceTimer: NodeJS.Timeout | null
  killTimer: NodeJS.Timeout | null
}

export class TerminalManager {
  private readonly provider: PtyProvider
  private readonly maxSessions: number
  private readonly graceMs: number
  private readonly replayBufferBytes: number
  private readonly killEscalationMs: number
  private readonly log: (event: string, fields: Record<string, unknown>) => void
  private readonly sessions = new Map<string, ManagedSession>()
  private closed = false

  constructor(options: TerminalManagerOptions) {
    this.provider = options.ptyProvider
    this.maxSessions = options.maxSessions ?? 8
    this.graceMs = options.graceMs ?? 5 * 60 * 1000
    this.replayBufferBytes = options.replayBufferBytes ?? 64 * 1024
    this.killEscalationMs = options.killEscalationMs ?? 1500
    this.log = options.log ?? (() => {})
  }

  private activeCount(): number {
    let n = 0
    for (const s of this.sessions.values()) if (!s.exited) n++
    return n
  }

  createSession(input: {
    user: SessionUser
    cwd?: string
    cols?: number
    rows?: number
    shell?: string
  }): TerminalSessionSummary | { status: number; error: string } {
    if (this.closed || !this.provider.available) {
      return { status: 501, error: 'terminal_pty_unavailable' }
    }
    if (this.activeCount() >= this.maxSessions) {
      return { status: 429, error: 'terminal_session_limit_reached' }
    }

    const home = homedir()
    let cwd = home
    const rawCwd = input.cwd?.trim()
    if (rawCwd) {
      if (rawCwd === '~' || rawCwd === '~/') {
        cwd = home
      } else if (rawCwd.startsWith('~/')) {
        cwd = join(home, rawCwd.slice(2))
      } else if (rawCwd.startsWith('~')) {
        return { status: 400, error: 'unsupported tilde path; use ~ or ~/...' }
      } else {
        cwd = resolve(rawCwd)
      }
    }
    try {
      if (!statSync(cwd).isDirectory()) {
        return { status: 400, error: 'cwd is not a directory' }
      }
    } catch {
      return { status: 400, error: 'cwd does not exist' }
    }

    const isWindows = process.platform === 'win32'
    let shell = input.shell?.trim() ?? ''
    let args: string[] = []
    if (!shell) {
      if (isWindows) {
        shell = 'powershell.exe'
      } else {
        const envShell = process.env.SHELL?.trim()
        if (envShell && existsSync(envShell)) {
          shell = envShell
        } else if (existsSync('/bin/zsh')) {
          shell = '/bin/zsh'
        } else {
          shell = '/bin/bash'
        }
        args = ['-l']
      }
    } else if (!isWindows) {
      args = ['-l']
    }

    const cols = clampInt(input.cols, 20, 500, 80)
    const rows = clampInt(input.rows, 5, 200, 24)
    const env = sanitizeTerminalEnv(process.env)
    env.TERM = 'xterm-256color'
    env.COLORTERM = 'truecolor'

    let pty: PtyProcess
    try {
      pty = this.provider.spawn({ shell, args, cwd, cols, rows, env })
    } catch (e) {
      return { status: 500, error: `failed to spawn shell: ${(e as Error).message}` }
    }

    const id = randomUUID()
    const session: ManagedSession = {
      id,
      pty,
      shell,
      cwd,
      cols,
      rows,
      peer: null,
      exited: false,
      exitCode: null,
      exitSignal: undefined,
      replay: [],
      replayBytes: 0,
      graceTimer: null,
      killTimer: null,
    }
    pty.onData((data) => {
      this.appendReplay(session, data)
      session.peer?.sendBinary(data)
    })
    pty.onExit((e) => {
      session.exited = true
      session.exitCode = e.exitCode
      session.exitSignal = e.signal
      session.peer?.sendText({ type: 'exit', code: e.exitCode, signal: e.signal })
      if (session.graceTimer) {
        clearTimeout(session.graceTimer)
        session.graceTimer = null
      }
      if (session.killTimer) {
        clearTimeout(session.killTimer)
        session.killTimer = null
      }
    })
    this.sessions.set(id, session)
    this.log('terminal.created', {
      sessionId: id,
      user: input.user.login,
      cwd,
      shell,
      pid: pty.pid,
    })
    return this.summary(session)
  }

  private appendReplay(session: ManagedSession, data: Uint8Array): void {
    const buf = Buffer.from(data.buffer, data.byteOffset, data.byteLength)
    session.replay.push(buf)
    session.replayBytes += buf.length
    while (session.replayBytes > this.replayBufferBytes && session.replay.length > 1) {
      const dropped = session.replay.shift()!
      session.replayBytes -= dropped.length
    }
    if (session.replayBytes > this.replayBufferBytes) {
      // Single chunk larger than the buffer: keep only its tail.
      const only = session.replay[session.replay.length - 1]
      const tail = only.subarray(only.length - this.replayBufferBytes)
      session.replay = [Buffer.from(tail)]
      session.replayBytes = tail.length
    }
  }

  private summary(session: ManagedSession): TerminalSessionSummary {
    return {
      sessionId: session.id,
      pid: session.pty.pid,
      shell: session.shell,
      cwd: session.cwd,
      cols: session.cols,
      rows: session.rows,
      attached: session.peer !== null,
      exited: session.exited,
      exitCode: session.exitCode,
    }
  }

  listSessions(): TerminalSessionSummary[] {
    return [...this.sessions.values()].map((s) => this.summary(s))
  }

  getSession(sessionId: string): TerminalSessionSummary | null {
    const s = this.sessions.get(sessionId)
    return s ? this.summary(s) : null
  }

  deleteSession(sessionId: string, reason: string): boolean {
    const session = this.sessions.get(sessionId)
    if (!session) return false
    this.sessions.delete(sessionId)
    if (session.graceTimer) clearTimeout(session.graceTimer)
    session.peer?.close()
    session.peer = null
    if (!session.exited) {
      // M0 spike: interactive zsh ignores SIGTERM; SIGHUP is the correct first
      // signal but fires asynchronously, so escalate to SIGKILL.
      try {
        session.pty.kill()
      } catch {
        // already gone
      }
      const escalation = setTimeout(() => {
        if (!session.exited) {
          try {
            session.pty.kill('SIGKILL')
          } catch {
            // already gone
          }
        }
      }, this.killEscalationMs)
      escalation.unref()
      session.killTimer = escalation
    }
    this.log('terminal.closed', {
      sessionId,
      reason,
      exitCode: session.exitCode,
    })
    return true
  }

  attachWs(sessionId: string, peer: RawWsPeer): boolean {
    const session = this.sessions.get(sessionId)
    if (!session) return false

    if (session.graceTimer) {
      clearTimeout(session.graceTimer)
      session.graceTimer = null
    }
    if (session.peer && session.peer !== peer) {
      try {
        session.peer.close()
      } catch {
        // best effort
      }
    }
    session.peer = peer

    if (session.replayBytes > 0) {
      const merged = Buffer.concat(session.replay)
      peer.sendBinary(new Uint8Array(merged.buffer, merged.byteOffset, merged.byteLength))
    }
    if (session.exited) {
      peer.sendText({ type: 'exit', code: session.exitCode, signal: session.exitSignal })
    }
    return true
  }

  handleBinary(sessionId: string, data: Uint8Array): void {
    const session = this.sessions.get(sessionId)
    if (!session || session.exited) return
    session.pty.write(data)
  }

  handleText(sessionId: string, msg: unknown): { type: 'pong' } | null {
    const session = this.sessions.get(sessionId)
    if (!session) return null
    const m = msg as { type?: string; cols?: number; rows?: number } | null
    if (!m || typeof m !== 'object') return null
    if (m.type === 'ping') return { type: 'pong' }
    if (m.type === 'resize') {
      const cols = clampInt(m.cols, 20, 500, session.cols)
      const rows = clampInt(m.rows, 5, 200, session.rows)
      if (!session.exited) {
        session.pty.resize(cols, rows)
        session.cols = cols
        session.rows = rows
      }
    }
    return null
  }

  detachWs(sessionId: string, peer: RawWsPeer): void {
    const session = this.sessions.get(sessionId)
    if (!session || session.peer !== peer) return
    session.peer = null
    if (!session.exited) {
      const timer = setTimeout(() => {
        if (this.sessions.has(sessionId) && session.peer === null) {
          this.deleteSession(sessionId, 'disconnect_grace_expired')
        }
      }, this.graceMs)
      timer.unref()
      session.graceTimer = timer
    }
  }

  close(): void {
    this.closed = true
    for (const id of [...this.sessions.keys()]) {
      this.deleteSession(id, 'hub_shutdown')
    }
  }
}

const TERMINAL_STRIPPED_ENV_VARS = new Set(['SUPERAGENT_CONFIG', 'GITHUB_WEBHOOK_SECRET'])

export function sanitizeTerminalEnv(
  source: NodeJS.ProcessEnv = process.env,
): Record<string, string> {
  const env: Record<string, string> = {}
  for (const [k, v] of Object.entries(source)) {
    if (typeof v !== 'string') continue
    if (k.startsWith('SA_') || TERMINAL_STRIPPED_ENV_VARS.has(k)) continue
    env[k] = v
  }
  return env
}

function clampInt(value: unknown, min: number, max: number, fallback: number): number {
  const n = typeof value === 'number' && Number.isFinite(value) ? Math.floor(value) : fallback
  return Math.min(max, Math.max(min, n))
}
