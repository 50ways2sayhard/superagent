// Hub-managed dev-server supervisor for `.superagent/launch.json`.
// Spawns child processes in isolated process groups, runs loopback readiness checks,
// streams stdout/stderr logs into ring buffers, and cleanly terminates process groups
// on stop, workspace switch, or Hub shutdown.
import { spawn, type ChildProcess } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { createConnection } from 'node:net'
import { dirname, join, relative, resolve } from 'node:path'
import {
  defaultServerUrl,
  isAllowedConfiguredPreviewUrl,
  parseLaunchJson,
  serializeLaunchJson,
  validateLaunchJson,
  type DevServerLogEntry,
  type DevServerRuntimeView,
  type DevServerStatus,
  type LaunchJsonConfig,
  type LaunchServerEntry,
  type PreviewChangeEvent,
  type PreviewConsoleLogEntry,
  type PreviewInteractInput,
  type PreviewInteractResult,
  type PreviewSupervisorPort,
  type PreviewVerificationResult,
  type PreviewWorkspaceSnapshot,
} from '../../protocol/preview.ts'
import { detectProjectServers } from './detect.ts'
import { runPreviewConsoleLogs, runPreviewInteract, runPreviewScreenshot } from './verify.ts'

const MAX_LOG_LINES = 500
const STOP_GRACE_MS = 1500

interface ManagedProcess {
  rootPath: string
  entry: LaunchServerEntry
  resolvedCwd: string
  child: ChildProcess | null
  status: DevServerStatus
  pid?: number
  startedAt?: number
  lastHealthAt?: number
  lastError?: string
  exitCode?: number | null
  logs: DevServerLogEntry[]
  nextSeq: number
  stopRequested: boolean
  healthAbort?: AbortController
}

function serverKey(rootPath: string, serverName: string): string {
  return `${resolve(rootPath)}\0${serverName}`
}

function launchJsonPath(rootPath: string): string {
  return join(resolve(rootPath), '.superagent', 'launch.json')
}

function isInsideRoot(rootPath: string, targetPath: string): boolean {
  const rel = relative(resolve(rootPath), resolve(targetPath))
  return rel === '' || (!rel.startsWith('..') && !rel.startsWith('/'))
}

function probeTcpPort(port: number, timeoutMs = 400): Promise<boolean> {
  return new Promise((resolveProbe) => {
    const socket = createConnection({ host: '127.0.0.1', port })
    let settled = false
    const done = (ok: boolean) => {
      if (settled) return
      settled = true
      socket.destroy()
      resolveProbe(ok)
    }
    socket.setTimeout(timeoutMs)
    socket.once('connect', () => done(true))
    socket.once('timeout', () => done(false))
    socket.once('error', () => done(false))
  })
}

async function probeHttpReadiness(entry: LaunchServerEntry, signal: AbortSignal): Promise<boolean> {
  const baseUrl = entry.url ?? defaultServerUrl(entry.port)
  const path = entry.readiness?.path ?? '/'
  const target = new URL(path, baseUrl).toString()
  const expected = entry.readiness?.expectStatus
  try {
    const res = await fetch(target, {
      method: 'GET',
      signal: AbortSignal.any([signal, AbortSignal.timeout(1500)]),
    })
    if (expected && expected.length > 0) {
      return expected.includes(res.status)
    }
    return res.status >= 200 && res.status < 400
  } catch {
    return false
  }
}

function killProcessGroup(pid: number, signal: NodeJS.Signals): void {
  try {
    if (process.platform !== 'win32') {
      process.kill(-pid, signal)
    } else {
      process.kill(pid, signal)
    }
  } catch {
    // Fallback to direct pid kill if process group no longer exists.
    try {
      process.kill(pid, signal)
    } catch {
      // Process already exited.
    }
  }
}

function isProcessAlive(pid: number): boolean {
  try {
    process.kill(pid, 0)
    return true
  } catch {
    return false
  }
}

function sleep(ms: number): Promise<void> {
  return new Promise((r) => setTimeout(r, ms))
}

export class DevServerSupervisor implements PreviewSupervisorPort {
  private readonly processes = new Map<string, ManagedProcess>()
  private readonly autoVerifyByRoot = new Map<string, boolean>()
  private readonly lastVerificationByRoot = new Map<string, PreviewVerificationResult>()
  private readonly approvedServers = new Set<string>()
  private readonly listeners = new Set<(ev: PreviewChangeEvent) => void>()

  private emit(ev: PreviewChangeEvent): void {
    for (const fn of this.listeners) {
      try {
        fn(ev)
      } catch {
        // Isolate subscriber errors.
      }
    }
  }

  subscribe(fn: (ev: PreviewChangeEvent) => void): () => void {
    this.listeners.add(fn)
    return () => {
      this.listeners.delete(fn)
    }
  }

  private readConfigSync(rootPath: string): {
    configPath: string
    hasLaunchJson: boolean
    config: LaunchJsonConfig | null
    error?: string
  } {
    const configPath = launchJsonPath(rootPath)
    if (!existsSync(configPath)) {
      return { configPath, hasLaunchJson: false, config: null }
    }
    try {
      const raw = readFileSync(configPath, 'utf8')
      const parsed = parseLaunchJson(raw)
      if (!parsed.ok) {
        return { configPath, hasLaunchJson: true, config: null, error: parsed.error }
      }
      return { configPath, hasLaunchJson: true, config: parsed.config }
    } catch (err) {
      return {
        configPath,
        hasLaunchJson: true,
        config: null,
        error: err instanceof Error ? err.message : String(err),
      }
    }
  }

  async detectServers(rootPath: string) {
    const normRoot = resolve(rootPath)
    const configPath = launchJsonPath(normRoot)
    const hasLaunchJson = existsSync(configPath)
    const { candidates, proposedConfig } = detectProjectServers(normRoot)
    return {
      rootPath: normRoot,
      configPath,
      hasLaunchJson,
      candidates,
      proposedConfig,
    }
  }

  async writeLaunchConfig(
    rootPath: string,
    config: LaunchJsonConfig,
  ): Promise<
    { ok: true; configPath: string; config: LaunchJsonConfig } | { ok: false; error: string }
  > {
    const normRoot = resolve(rootPath)
    const validated = validateLaunchJson(config)
    if (!validated.ok) return validated

    // Validate all server cwds stay inside workspace root.
    for (const s of validated.config.servers) {
      const cwd = s.cwd ? resolve(normRoot, s.cwd) : normRoot
      if (!isInsideRoot(normRoot, cwd)) {
        return { ok: false, error: `server "${s.name}" cwd escapes workspace root: ${s.cwd}` }
      }
    }

    const configPath = launchJsonPath(normRoot)
    mkdirSync(dirname(configPath), { recursive: true })
    writeFileSync(configPath, serializeLaunchJson(validated.config), 'utf8')
    // User explicitly approved writing these servers into launch.json.
    for (const s of validated.config.servers) {
      this.approvedServers.add(serverKey(normRoot, s.name))
    }
    this.emit({ rootPath: normRoot, reason: 'config' })
    return { ok: true, configPath, config: validated.config }
  }

  private toView(rootPath: string, entry: LaunchServerEntry): DevServerRuntimeView {
    const key = serverKey(rootPath, entry.name)
    const proc = this.processes.get(key)
    const resolvedCwd = entry.cwd ? resolve(rootPath, entry.cwd) : resolve(rootPath)
    return {
      name: entry.name,
      command: entry.command,
      cwd: resolvedCwd,
      port: entry.port,
      url: entry.url ?? defaultServerUrl(entry.port),
      ...(entry.framework ? { framework: entry.framework } : {}),
      status: proc?.status ?? 'stopped',
      ...(proc?.pid !== undefined ? { pid: proc.pid } : {}),
      ...(proc?.startedAt !== undefined ? { startedAt: proc.startedAt } : {}),
      ...(proc?.lastHealthAt !== undefined ? { lastHealthAt: proc.lastHealthAt } : {}),
      ...(proc?.lastError ? { lastError: proc.lastError } : {}),
      ...(proc?.exitCode !== undefined ? { exitCode: proc.exitCode } : {}),
    }
  }

  async getWorkspaceSnapshot(rootPath: string): Promise<PreviewWorkspaceSnapshot> {
    const normRoot = resolve(rootPath)
    const loaded = this.readConfigSync(normRoot)
    const servers = (loaded.config?.servers ?? []).map((entry) => this.toView(normRoot, entry))
    return {
      rootPath: normRoot,
      configPath: loaded.configPath,
      hasLaunchJson: loaded.hasLaunchJson,
      servers,
      autoVerify: this.getAutoVerify(normRoot),
      lastVerification: this.lastVerificationByRoot.get(normRoot) ?? null,
      ...(loaded.error ? { configError: loaded.error } : {}),
    }
  }

  private appendLog(
    proc: ManagedProcess,
    stream: DevServerLogEntry['stream'],
    chunk: string,
  ): void {
    const lines = chunk.replace(/\r\n/g, '\n').split('\n')
    let added = false
    for (const line of lines) {
      if (!line.length) continue
      proc.logs.push({
        seq: proc.nextSeq++,
        at: Date.now(),
        stream,
        text: line.slice(0, 2000),
      })
      added = true
    }
    if (proc.logs.length > MAX_LOG_LINES) {
      proc.logs.splice(0, proc.logs.length - MAX_LOG_LINES)
    }
    if (added) {
      this.emit({ rootPath: proc.rootPath, serverName: proc.entry.name, reason: 'logs' })
    }
  }

  async startServer(
    rootPath: string,
    serverName: string,
  ): Promise<{ ok: true; server: DevServerRuntimeView } | { ok: false; error: string }> {
    const normRoot = resolve(rootPath)
    const loaded = this.readConfigSync(normRoot)
    if (!loaded.config) {
      return {
        ok: false,
        error: loaded.error ?? 'missing .superagent/launch.json; run Detect Dev Servers first',
      }
    }
    const entry = loaded.config.servers.find((s) => s.name === serverName)
    if (!entry) {
      return { ok: false, error: `server "${serverName}" not found in .superagent/launch.json` }
    }
    const resolvedCwd = entry.cwd ? resolve(normRoot, entry.cwd) : normRoot
    if (!isInsideRoot(normRoot, resolvedCwd) || !existsSync(resolvedCwd)) {
      return { ok: false, error: `invalid server cwd: ${resolvedCwd}` }
    }

    const key = serverKey(normRoot, serverName)
    const existing = this.processes.get(key)
    if (
      existing &&
      (existing.status === 'running' || existing.status === 'starting') &&
      existing.child
    ) {
      return { ok: true, server: this.toView(normRoot, entry) }
    }

    const proc: ManagedProcess = {
      rootPath: normRoot,
      entry,
      resolvedCwd,
      child: null,
      status: 'starting',
      startedAt: Date.now(),
      logs: existing?.logs ?? [],
      nextSeq: existing?.nextSeq ?? 1,
      stopRequested: false,
    }
    this.processes.set(key, proc)
    this.approvedServers.add(key)

    const shell = process.platform === 'win32' ? (process.env.COMSPEC ?? 'cmd.exe') : '/bin/sh'
    const shellArgs = process.platform === 'win32' ? ['/c', entry.command] : ['-c', entry.command]

    const child = spawn(shell, shellArgs, {
      cwd: resolvedCwd,
      env: {
        ...process.env,
        PORT: String(entry.port),
        ...(entry.env ?? {}),
      },
      detached: process.platform !== 'win32',
      stdio: ['ignore', 'pipe', 'pipe'],
    })

    proc.child = child
    proc.pid = child.pid
    this.appendLog(
      proc,
      'system',
      `[superagent] starting "${entry.name}": ${entry.command} (port ${entry.port})`,
    )
    this.emit({ rootPath: normRoot, serverName, reason: 'status' })

    child.stdout?.on('data', (buf: Buffer) => {
      this.appendLog(proc, 'stdout', buf.toString('utf8'))
    })
    child.stderr?.on('data', (buf: Buffer) => {
      this.appendLog(proc, 'stderr', buf.toString('utf8'))
    })
    child.on('error', (err) => {
      proc.status = 'error'
      proc.lastError = err.message
      proc.child = null
      this.appendLog(proc, 'system', `[superagent] spawn error: ${err.message}`)
      this.emit({ rootPath: normRoot, serverName, reason: 'status' })
    })
    child.on('exit', (code, signal) => {
      proc.healthAbort?.abort()
      proc.child = null
      proc.exitCode = code
      if (proc.stopRequested) {
        proc.status = 'stopped'
      } else {
        proc.status = code === 0 ? 'stopped' : 'error'
        if (code !== 0) {
          proc.lastError = `exited with code ${code ?? 'null'}${signal ? ` (${signal})` : ''}`
        }
      }
      this.appendLog(
        proc,
        'system',
        `[superagent] "${entry.name}" exited (code=${code ?? 'null'}, signal=${signal ?? 'none'})`,
      )
      this.emit({ rootPath: normRoot, serverName, reason: 'status' })
    })

    // Readiness probe loop
    const abort = new AbortController()
    proc.healthAbort = abort
    const timeoutMs = entry.readiness?.timeoutMs ?? 15_000
    const intervalMs = entry.readiness?.intervalMs ?? 250
    const deadline = Date.now() + timeoutMs

    while (Date.now() < deadline && !abort.signal.aborted && proc.child) {
      const httpOk = await probeHttpReadiness(entry, abort.signal)
      if (httpOk) {
        proc.status = 'running'
        proc.lastHealthAt = Date.now()
        proc.lastError = undefined
        this.appendLog(
          proc,
          'system',
          `[superagent] "${entry.name}" ready at ${entry.url ?? defaultServerUrl(entry.port)}`,
        )
        this.emit({ rootPath: normRoot, serverName, reason: 'status' })
        return { ok: true, server: this.toView(normRoot, entry) }
      }
      const tcpOk = await probeTcpPort(entry.port)
      if (tcpOk && !entry.readiness?.path) {
        proc.status = 'running'
        proc.lastHealthAt = Date.now()
        proc.lastError = undefined
        this.appendLog(
          proc,
          'system',
          `[superagent] "${entry.name}" listening on port ${entry.port}`,
        )
        this.emit({ rootPath: normRoot, serverName, reason: 'status' })
        return { ok: true, server: this.toView(normRoot, entry) }
      }
      await sleep(intervalMs)
    }

    if (proc.child && !proc.stopRequested) {
      proc.status = 'unhealthy'
      proc.lastError = `readiness check timed out after ${timeoutMs}ms on port ${entry.port}`
      this.appendLog(proc, 'system', `[superagent] ${proc.lastError}`)
      this.emit({ rootPath: normRoot, serverName, reason: 'status' })
    }
    return { ok: true, server: this.toView(normRoot, entry) }
  }

  private async terminateProcess(proc: ManagedProcess): Promise<void> {
    proc.stopRequested = true
    proc.healthAbort?.abort()
    const pid = proc.child?.pid ?? proc.pid
    if (!pid) {
      proc.status = 'stopped'
      return
    }

    const exitPromise = proc.child
      ? new Promise<void>((r) => {
          proc.child?.once('exit', () => r())
        })
      : Promise.resolve()

    killProcessGroup(pid, 'SIGTERM')

    const deadline = Date.now() + STOP_GRACE_MS
    await Promise.race([
      exitPromise,
      (async () => {
        while (Date.now() < deadline && isProcessAlive(pid)) {
          await sleep(50)
        }
      })(),
    ])

    if (isProcessAlive(pid)) {
      killProcessGroup(pid, 'SIGKILL')
      await sleep(100)
    }
    proc.child = null
    proc.pid = undefined
    proc.status = 'stopped'
    this.emit({ rootPath: proc.rootPath, serverName: proc.entry.name, reason: 'status' })
  }

  async stopServer(
    rootPath: string,
    serverName: string,
  ): Promise<{ ok: true; server: DevServerRuntimeView } | { ok: false; error: string }> {
    const normRoot = resolve(rootPath)
    const key = serverKey(normRoot, serverName)
    const proc = this.processes.get(key)
    const loaded = this.readConfigSync(normRoot)
    const entry = loaded.config?.servers.find((s) => s.name === serverName) ?? proc?.entry
    if (!entry) {
      return { ok: false, error: `server "${serverName}" not found` }
    }
    if (proc) {
      await this.terminateProcess(proc)
    }
    return { ok: true, server: this.toView(normRoot, entry) }
  }

  async restartServer(
    rootPath: string,
    serverName: string,
  ): Promise<{ ok: true; server: DevServerRuntimeView } | { ok: false; error: string }> {
    await this.stopServer(rootPath, serverName)
    return this.startServer(rootPath, serverName)
  }

  async stopWorkspace(rootPath: string): Promise<void> {
    const normRoot = resolve(rootPath)
    const matching = [...this.processes.values()].filter((p) => p.rootPath === normRoot)
    await Promise.all(matching.map((p) => this.terminateProcess(p)))
  }

  async stopAll(): Promise<void> {
    const all = [...this.processes.values()]
    await Promise.all(all.map((p) => this.terminateProcess(p)))
  }

  getLogs(
    rootPath: string,
    serverName: string,
    opts?: { afterSeq?: number; limit?: number },
  ): DevServerLogEntry[] {
    const key = serverKey(rootPath, serverName)
    const proc = this.processes.get(key)
    if (!proc) return []
    const after = opts?.afterSeq ?? 0
    const filtered = after > 0 ? proc.logs.filter((l) => l.seq > after) : proc.logs
    const limit = opts?.limit ?? 200
    return filtered.slice(-Math.max(1, Math.min(limit, MAX_LOG_LINES)))
  }

  getAutoVerify(rootPath: string): boolean {
    const normRoot = resolve(rootPath)
    return this.autoVerifyByRoot.get(normRoot) ?? true
  }

  setAutoVerify(rootPath: string, enabled: boolean): boolean {
    const normRoot = resolve(rootPath)
    this.autoVerifyByRoot.set(normRoot, enabled)
    this.emit({ rootPath: normRoot, reason: 'auto_verify' })
    return enabled
  }

  isServerApproved(rootPath: string, serverName: string): boolean {
    return this.approvedServers.has(serverKey(rootPath, serverName))
  }

  approveServer(rootPath: string, serverName: string): void {
    this.approvedServers.add(serverKey(rootPath, serverName))
  }

  private resolveTargetUrl(
    rootPath: string,
    opts: { url?: string; serverName?: string },
  ): { ok: true; url: string; serverName?: string } | { ok: false; error: string } {
    const normRoot = resolve(rootPath)
    const loaded = this.readConfigSync(normRoot)
    const servers = loaded.config?.servers ?? []
    if (servers.length === 0) {
      return { ok: false, error: 'no preview servers configured in .superagent/launch.json' }
    }
    let candidateUrl = opts.url?.trim()
    let matchedServerName = opts.serverName?.trim()
    if (!candidateUrl) {
      const target = matchedServerName
        ? servers.find((s) => s.name === matchedServerName)
        : servers[0]
      if (!target) {
        return { ok: false, error: `server "${matchedServerName}" not found in launch.json` }
      }
      candidateUrl = target.url ?? defaultServerUrl(target.port)
      matchedServerName = target.name
    }
    const check = isAllowedConfiguredPreviewUrl(candidateUrl, servers)
    if (!check.ok) return check
    return { ok: true, url: check.url, serverName: matchedServerName }
  }

  async screenshot(opts: {
    rootPath: string
    url?: string
    serverName?: string
    fullPage?: boolean
  }): Promise<PreviewVerificationResult | { ok: false; error: string }> {
    const normRoot = resolve(opts.rootPath)
    const resolved = this.resolveTargetUrl(normRoot, opts)
    if (!resolved.ok) return resolved
    const result = await runPreviewScreenshot({
      url: resolved.url,
      fullPage: opts.fullPage,
    })
    this.lastVerificationByRoot.set(normRoot, result)
    if (resolved.serverName) {
      const proc = this.processes.get(serverKey(normRoot, resolved.serverName))
      if (proc) {
        this.appendLog(proc, 'system', `[verify] ${result.summary}`)
      }
    }
    this.emit({ rootPath: normRoot, serverName: resolved.serverName, reason: 'verification' })
    return result
  }

  async consoleLogs(opts: { rootPath: string; url?: string; serverName?: string }): Promise<
    | {
        ok: true
        url: string
        consoleErrors: number
        consoleWarnings: number
        logs: PreviewConsoleLogEntry[]
        engine: 'cdp' | 'http_fallback'
      }
    | { ok: false; error: string }
  > {
    const normRoot = resolve(opts.rootPath)
    const resolved = this.resolveTargetUrl(normRoot, opts)
    if (!resolved.ok) return resolved
    return runPreviewConsoleLogs({ url: resolved.url })
  }

  async interact(input: PreviewInteractInput): Promise<PreviewInteractResult> {
    const normRoot = resolve(input.rootPath)
    const resolved = this.resolveTargetUrl(normRoot, input)
    if (!resolved.ok) {
      return {
        ok: false,
        url: input.url ?? '',
        action: input.action,
        consoleErrors: 0,
        consoleLogs: [],
        engine: 'http_fallback',
        error: resolved.error,
      }
    }
    return runPreviewInteract({
      url: resolved.url,
      action: input.action,
      selector: input.selector,
      value: input.value,
      waitMs: input.waitMs,
    })
  }
}
