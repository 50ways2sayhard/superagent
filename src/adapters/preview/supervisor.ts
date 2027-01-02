// Hub-managed `.superagent/launch.json` dev-server supervisor.
// Spawns child processes in isolated process groups, runs loopback health checks,
// buffers stdout/stderr/verify logs, and terminates all process groups cleanly on stop/close.
import { spawn, type ChildProcess } from 'node:child_process'
import { constants, lstat, open, type FileHandle } from 'node:fs/promises'
import { createConnection } from 'node:net'
import { resolve } from 'node:path'
import {
  assertSafeLaunchConfigPath,
  detectLaunchServers,
  formatLaunchFsError,
  launchConfigPathFor,
  parseLaunchConfigText,
  resolveConfinedCwd,
  validateReadyPath,
  writeLaunchConfig,
} from '../../config/launch.ts'
import {
  isAllowedConfiguredPreviewUrl,
  previewCommandSignature,
  type DetectedLaunchServer,
  type LaunchConfigFile,
  type LaunchServerConfig,
  type PreviewConsoleLogsResult,
  type PreviewInteractInput,
  type PreviewInteractResult,
  type PreviewLogEntry,
  type PreviewLogStream,
  type PreviewManagerPort,
  type PreviewScreenshotResult,
  type PreviewServerState,
  type PreviewVerificationState,
  type PreviewWorkspaceSnapshot,
} from '../../protocol/preview.ts'
import { createChromePreviewVerifier, type PreviewVerifierPort } from './verifier.ts'

const MAX_LOG_ENTRIES_PER_WORKSPACE = 1000
const STOP_GRACE_MS = 3000
const DETECT_CACHE_TTL_MS = 5000

interface ReadConfigResult {
  hasLaunchConfig: boolean
  configPath: string
  config: LaunchConfigFile | null
  error?: string
}

interface CachedLaunchConfig {
  ino: bigint
  size: bigint
  mtimeNs: bigint
  ctimeNs: bigint
  result: ReadConfigResult
}

interface CachedDetection {
  detected: DetectedLaunchServer[]
  expiresAt: number
}

interface ManagedServerRuntime {
  server: LaunchServerConfig
  child: ChildProcess | null
  status: PreviewServerState['status']
  pid?: number
  startedAt?: number
  readyAt?: number
  exitCode?: number | null
  signal?: string | null
  lastError?: string
  stopping: boolean
  stopPromise?: Promise<void>
}

interface WorkspaceRuntime {
  root: string
  servers: Map<string, ManagedServerRuntime>
  approvedCommands: Set<string>
  logs: PreviewLogEntry[]
  nextSeq: number
  verification: PreviewVerificationState
  configCache?: CachedLaunchConfig
  configGeneration: number
  detectCache?: CachedDetection
  detectInFlight?: Promise<DetectedLaunchServer[]>
  detectGeneration: number
}

export interface DevServerSupervisorOptions {
  verifier?: PreviewVerifierPort
  onChange?: (workspaceRoot: string) => void
  now?: () => number
  stopGraceMs?: number
}

function envRecordsEqual(a?: Record<string, string>, b?: Record<string, string>): boolean {
  const keysA = a ? Object.keys(a) : []
  const keysB = b ? Object.keys(b) : []
  if (keysA.length !== keysB.length) return false
  for (const k of keysA) {
    if (!b || !Object.prototype.hasOwnProperty.call(b, k) || a![k] !== b[k]) {
      return false
    }
  }
  return true
}

function serverRuntimeConfigChanged(prev: LaunchServerConfig, next: LaunchServerConfig): boolean {
  return (
    prev.command !== next.command ||
    prev.cwd !== next.cwd ||
    prev.port !== next.port ||
    prev.url !== next.url ||
    !envRecordsEqual(prev.env, next.env)
  )
}
async function probeTcpPort(port: number, host = '127.0.0.1', timeoutMs = 400): Promise<boolean> {
  return new Promise((resolveOk) => {
    const sock = createConnection({ port, host })
    let settled = false
    const finish = (ok: boolean) => {
      if (settled) return
      settled = true
      sock.destroy()
      resolveOk(ok)
    }
    sock.setTimeout(timeoutMs)
    sock.on('connect', () => finish(true))
    sock.on('timeout', () => finish(false))
    sock.on('error', () => finish(false))
  })
}

export async function probeHttpReady(
  url: string,
  readyPath: string,
  port: number,
): Promise<boolean> {
  const checked = validateReadyPath(readyPath, url)
  if (!checked.ok) return false
  const target = checked.resolvedUrl
  const tcpUp = (await probeTcpPort(port, '127.0.0.1')) || (await probeTcpPort(port, '::1'))
  if (!tcpUp) return false
  try {
    const ctrl = new AbortController()
    const timer = setTimeout(() => ctrl.abort(), 1500)
    try {
      const res = await fetch(target, { signal: ctrl.signal, redirect: 'manual' })
      return res.status >= 100 && res.status < 600
    } finally {
      clearTimeout(timer)
    }
  } catch {
    // If TCP is already bound and HTTP probe failed transiently, keep polling until timeout.
    return false
  }
}

function isProcessGroupAlive(pid: number): boolean {
  try {
    process.kill(-pid, 0)
    return true
  } catch (err) {
    return (err as NodeJS.ErrnoException)?.code === 'EPERM'
  }
}

async function terminateProcessGroup(child: ChildProcess, graceMs: number): Promise<void> {
  const pid = child.pid
  if (!pid) return
  const posix = process.platform !== 'win32'
  if (
    (child.exitCode !== null || child.signalCode !== null) &&
    (!posix || !isProcessGroupAlive(pid))
  ) {
    return
  }

  const sendSignal = (sig: NodeJS.Signals) => {
    try {
      if (posix) {
        process.kill(-pid, sig)
      } else {
        child.kill(sig)
      }
    } catch {
      try {
        child.kill(sig)
      } catch {
        // already dead
      }
    }
  }

  sendSignal('SIGTERM')

  const deadline = Date.now() + graceMs
  while (Date.now() < deadline) {
    const childDone = child.exitCode !== null || child.signalCode !== null
    if (childDone && (!posix || !isProcessGroupAlive(pid))) {
      return
    }
    await new Promise((r) => setTimeout(r, 40))
  }

  sendSignal('SIGKILL')
  const killDeadline = Date.now() + 1500
  while (Date.now() < killDeadline) {
    const childDone = child.exitCode !== null || child.signalCode !== null
    if (childDone && (!posix || !isProcessGroupAlive(pid))) {
      return
    }
    await new Promise((r) => setTimeout(r, 40))
  }
}

export class DevServerSupervisor implements PreviewManagerPort {
  readonly #workspaces = new Map<string, WorkspaceRuntime>()
  readonly #logSubscribers = new Map<string, Set<(entry: PreviewLogEntry) => void>>()
  readonly #pendingStops = new Set<Promise<void>>()
  readonly #verifier: PreviewVerifierPort
  readonly #onChange?: (workspaceRoot: string) => void
  readonly #now: () => number
  readonly #stopGraceMs: number
  #closed = false

  constructor(opts?: DevServerSupervisorOptions) {
    this.#verifier = opts?.verifier ?? createChromePreviewVerifier()
    this.#onChange = opts?.onChange
    this.#now = opts?.now ?? (() => Date.now())
    this.#stopGraceMs = opts?.stopGraceMs ?? STOP_GRACE_MS
  }

  #getWorkspace(workspaceRoot: string): WorkspaceRuntime {
    const root = resolve(workspaceRoot)
    let ws = this.#workspaces.get(root)
    if (!ws) {
      ws = {
        root,
        servers: new Map(),
        approvedCommands: new Set(),
        logs: [],
        nextSeq: 1,
        verification: {
          status: 'idle',
          consoleErrorCount: 0,
          consoleWarningCount: 0,
        },
        configGeneration: 0,
        detectGeneration: 0,
      }
      this.#workspaces.set(root, ws)
    }
    return ws
  }

  #appendLog(
    ws: WorkspaceRuntime,
    server: string,
    stream: PreviewLogStream,
    rawChunk: string,
  ): void {
    const lines = rawChunk.replace(/\r\n/g, '\n').split('\n')
    const addedEntries: PreviewLogEntry[] = []
    for (const line of lines) {
      if (!line.length) continue
      const entry: PreviewLogEntry = {
        seq: ws.nextSeq++,
        ts: this.#now(),
        server,
        stream,
        line: line.slice(0, 4000),
      }
      ws.logs.push(entry)
      addedEntries.push(entry)
    }
    if (ws.logs.length > MAX_LOG_ENTRIES_PER_WORKSPACE) {
      ws.logs.splice(0, ws.logs.length - MAX_LOG_ENTRIES_PER_WORKSPACE)
    }
    if (addedEntries.length > 0) {
      const subs = this.#logSubscribers.get(ws.root)
      if (subs && subs.size > 0) {
        for (const entry of addedEntries) {
          for (const fn of [...subs]) {
            try {
              fn(entry)
            } catch {
              // ignore individual subscriber errors
            }
          }
        }
      }
    }
  }

  subscribeLogs(workspaceRoot: string, fn: (entry: PreviewLogEntry) => void): () => void {
    const root = resolve(workspaceRoot)
    let subs = this.#logSubscribers.get(root)
    if (!subs) {
      subs = new Set()
      this.#logSubscribers.set(root, subs)
    }
    subs.add(fn)
    return () => {
      const cur = this.#logSubscribers.get(root)
      if (!cur) return
      cur.delete(fn)
      if (cur.size === 0) {
        this.#logSubscribers.delete(root)
      }
    }
  }

  #emitChange(root: string): void {
    this.#onChange?.(root)
  }

  #invalidateWorkspaceCache(ws: WorkspaceRuntime): void {
    ws.configCache = undefined
    ws.configGeneration++
    ws.detectCache = undefined
    ws.detectInFlight = undefined
    ws.detectGeneration++
  }

  #stopRuntime(
    ws: WorkspaceRuntime,
    name: string,
    rt: ManagedServerRuntime,
    logMessage?: string,
  ): Promise<void> | null {
    if (rt.stopPromise) {
      return rt.stopPromise
    }
    if (!rt.child) {
      rt.status = 'stopped'
      rt.pid = undefined
      return null
    }
    const child = rt.child
    rt.stopping = true
    if (logMessage) {
      this.#appendLog(ws, name, 'system', logMessage)
    }
    const stopPromise: Promise<void> = terminateProcessGroup(child, this.#stopGraceMs).finally(
      () => {
        rt.child = null
        rt.pid = undefined
        rt.status = 'stopped'
        rt.stopping = false
        if (rt.stopPromise === stopPromise) {
          rt.stopPromise = undefined
        }
        this.#pendingStops.delete(stopPromise)
      },
    )
    rt.stopPromise = stopPromise
    this.#pendingStops.add(stopPromise)
    return stopPromise
  }

  async #readConfigOrDefault(root: string): Promise<ReadConfigResult> {
    const ws = this.#getWorkspace(root)
    const configPath = launchConfigPathFor(root)
    const gen = ws.configGeneration

    const safeCheck = await assertSafeLaunchConfigPath(root)
    if (!safeCheck.ok) {
      if (ws.configGeneration === gen) {
        ws.configCache = undefined
      }
      return {
        hasLaunchConfig: true,
        configPath: safeCheck.configPath,
        config: null,
        error: safeCheck.error,
      }
    }
    if (!safeCheck.fileExists) {
      if (ws.configGeneration === gen) {
        ws.configCache = undefined
      }
      return { hasLaunchConfig: false, configPath, config: null }
    }

    try {
      const st = await lstat(configPath, { bigint: true })
      if (st.isSymbolicLink()) {
        if (ws.configGeneration === gen) {
          ws.configCache = undefined
        }
        return {
          hasLaunchConfig: true,
          configPath,
          config: null,
          error: '.superagent/launch.json must not be a symbolic link',
        }
      }
      if (
        ws.configGeneration === gen &&
        ws.configCache &&
        ws.configCache.ino === st.ino &&
        ws.configCache.size === st.size &&
        ws.configCache.mtimeNs === st.mtimeNs &&
        ws.configCache.ctimeNs === st.ctimeNs
      ) {
        return ws.configCache.result
      }
    } catch (err) {
      const code = (err as NodeJS.ErrnoException)?.code
      if (ws.configGeneration === gen) {
        ws.configCache = undefined
      }
      if (code === 'ENOENT' || code === 'ENOTDIR') {
        return { hasLaunchConfig: false, configPath, config: null }
      }
      return {
        hasLaunchConfig: true,
        configPath,
        config: null,
        error: formatLaunchFsError(err, '.superagent/launch.json'),
      }
    }

    let fh: FileHandle | undefined
    try {
      fh = await open(configPath, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0))
      const before = await fh.stat({ bigint: true })
      const rawText = await fh.readFile('utf8')
      const after = await fh.stat({ bigint: true })
      const parsed = await parseLaunchConfigText(rawText, root, configPath)
      if ('error' in parsed) {
        if (ws.configGeneration === gen) {
          ws.configCache = undefined
        }
        return {
          hasLaunchConfig: true,
          configPath: parsed.configPath,
          config: null,
          error: parsed.error,
        }
      }
      const result: ReadConfigResult = {
        hasLaunchConfig: true,
        configPath: parsed.configPath,
        config: parsed.config,
      }
      const stable =
        before.ino === after.ino &&
        before.size === after.size &&
        before.mtimeNs === after.mtimeNs &&
        before.ctimeNs === after.ctimeNs
      if (!this.#closed && ws.configGeneration === gen && stable) {
        ws.configCache = {
          ino: after.ino,
          size: after.size,
          mtimeNs: after.mtimeNs,
          ctimeNs: after.ctimeNs,
          result,
        }
      } else if (ws.configGeneration === gen && !stable) {
        ws.configCache = undefined
      }
      return result
    } catch (err) {
      const code = (err as NodeJS.ErrnoException)?.code
      if (ws.configGeneration === gen) {
        ws.configCache = undefined
      }
      if (code === 'ENOENT' || code === 'ENOTDIR') {
        return { hasLaunchConfig: false, configPath, config: null }
      }
      if (code === 'ELOOP') {
        return {
          hasLaunchConfig: true,
          configPath,
          config: null,
          error: '.superagent/launch.json must not be a symbolic link',
        }
      }
      return {
        hasLaunchConfig: true,
        configPath,
        config: null,
        error: formatLaunchFsError(err, '.superagent/launch.json'),
      }
    } finally {
      if (fh) {
        await fh.close().catch(() => {})
      }
    }
  }

  #runDetectScan(ws: WorkspaceRuntime): Promise<DetectedLaunchServer[]> {
    const gen = ++ws.detectGeneration
    const promise = detectLaunchServers(ws.root)
      .then((detected) => {
        if (!this.#closed && ws.detectGeneration === gen) {
          ws.detectCache = {
            detected,
            expiresAt: this.#now() + DETECT_CACHE_TTL_MS,
          }
        }
        return detected
      })
      .finally(() => {
        if (ws.detectInFlight === promise) {
          ws.detectInFlight = undefined
        }
      })
    ws.detectInFlight = promise
    return promise
  }

  async #getDetectedServers(ws: WorkspaceRuntime): Promise<DetectedLaunchServer[]> {
    const now = this.#now()
    if (ws.detectCache && now < ws.detectCache.expiresAt) {
      return ws.detectCache.detected
    }
    if (ws.detectInFlight) {
      return ws.detectInFlight
    }
    return this.#runDetectScan(ws)
  }

  #toServerState(ws: WorkspaceRuntime, cfg: LaunchServerConfig): PreviewServerState {
    const rt = ws.servers.get(cfg.name)
    return {
      name: cfg.name,
      framework: cfg.framework ?? 'custom',
      command: cfg.command,
      cwd: cfg.cwd,
      port: cfg.port,
      url: cfg.url,
      ...(cfg.env && Object.keys(cfg.env).length > 0 ? { env: { ...cfg.env } } : {}),
      readyPath: cfg.readyPath ?? '/',
      readyTimeoutMs: cfg.readyTimeoutMs ?? 30_000,
      status: rt?.status ?? 'stopped',
      ...(rt?.pid !== undefined ? { pid: rt.pid } : {}),
      ...(rt?.startedAt !== undefined ? { startedAt: rt.startedAt } : {}),
      ...(rt?.readyAt !== undefined ? { readyAt: rt.readyAt } : {}),
      ...(rt?.exitCode !== undefined ? { exitCode: rt.exitCode } : {}),
      ...(rt?.signal !== undefined ? { signal: rt.signal } : {}),
      ...(rt?.lastError ? { lastError: rt.lastError } : {}),
      approved: ws.approvedCommands.has(previewCommandSignature(cfg)),
    }
  }

  async getSnapshot(workspaceRoot: string): Promise<PreviewWorkspaceSnapshot> {
    const root = resolve(workspaceRoot)
    const ws = this.#getWorkspace(root)
    const read = await this.#readConfigOrDefault(root)
    const servers = read.config
      ? read.config.servers.map((cfg) => this.#toServerState(ws, cfg))
      : []
    const detected = read.hasLaunchConfig ? [] : await this.#getDetectedServers(ws)
    return {
      workspaceRoot: root,
      configPath: read.configPath,
      hasLaunchConfig: read.hasLaunchConfig,
      ...(read.error ? { configError: read.error } : {}),
      autoVerify: read.config?.autoVerify ?? true,
      servers,
      detected,
      verification: ws.verification,
    }
  }

  async detectServers(workspaceRoot: string): Promise<DetectedLaunchServer[]> {
    const root = resolve(workspaceRoot)
    const ws = this.#getWorkspace(root)
    return this.#runDetectScan(ws)
  }

  async saveConfig(
    workspaceRoot: string,
    config: LaunchConfigFile,
    opts?: { approveCommands?: boolean },
  ): Promise<PreviewWorkspaceSnapshot> {
    const root = resolve(workspaceRoot)
    const ws = this.#getWorkspace(root)
    const written = await writeLaunchConfig(root, config)
    if (!written.ok) {
      throw new Error(written.error)
    }
    this.#invalidateWorkspaceCache(ws)
    const nextByName = new Map(written.config.servers.map((s) => [s.name, s]))
    const stops: Promise<void>[] = []
    for (const [name, rt] of [...ws.servers.entries()]) {
      const nextCfg = nextByName.get(name)
      if (!nextCfg) {
        const stopPromise = this.#stopRuntime(
          ws,
          name,
          rt,
          `Stopping "${name}" (removed from launch.json)`,
        )
        if (stopPromise) {
          stops.push(
            stopPromise.then(() => {
              if (ws.servers.get(name) === rt && !rt.child && !rt.stopPromise) {
                ws.servers.delete(name)
              }
            }),
          )
        } else if (ws.servers.get(name) === rt) {
          ws.servers.delete(name)
        }
      } else if (serverRuntimeConfigChanged(rt.server, nextCfg)) {
        const stopPromise = this.#stopRuntime(
          ws,
          name,
          rt,
          `Stopping "${name}" (config changed in launch.json)`,
        )
        if (stopPromise) {
          stops.push(stopPromise)
        }
        rt.server = nextCfg
      } else {
        rt.server = nextCfg
        if (rt.stopPromise) {
          stops.push(rt.stopPromise)
        }
      }
    }
    if (stops.length > 0) {
      await Promise.all(stops)
    }
    if (opts?.approveCommands) {
      for (const s of written.config.servers) {
        ws.approvedCommands.add(previewCommandSignature(s))
      }
    }
    this.#appendLog(
      ws,
      'system',
      'system',
      `Saved ${launchConfigPathFor(root)} (${written.config.servers.length} server(s))`,
    )
    this.#emitChange(root)
    return this.getSnapshot(root)
  }

  async setAutoVerify(workspaceRoot: string, enabled: boolean): Promise<PreviewWorkspaceSnapshot> {
    const root = resolve(workspaceRoot)
    const ws = this.#getWorkspace(root)
    const read = await this.#readConfigOrDefault(root)
    if (!read.config) {
      throw new Error(
        read.error ?? 'A valid .superagent/launch.json config is required to change autoVerify',
      )
    }
    const written = await writeLaunchConfig(root, { ...read.config, autoVerify: enabled })
    if (!written.ok) {
      throw new Error(written.error)
    }
    this.#invalidateWorkspaceCache(ws)
    this.#emitChange(root)
    return this.getSnapshot(root)
  }

  async isServerCommandApproved(workspaceRoot: string, serverName: string): Promise<boolean> {
    const root = resolve(workspaceRoot)
    const ws = this.#getWorkspace(root)
    const read = await this.#readConfigOrDefault(root)
    const cfg = read.config?.servers.find((s) => s.name === serverName)
    if (!cfg) return false
    return ws.approvedCommands.has(previewCommandSignature(cfg))
  }

  async startServer(
    workspaceRoot: string,
    serverName: string,
    opts?: { approve?: boolean; expectedSignature?: string },
  ): Promise<
    | { ok: true; server: PreviewServerState; snapshot: PreviewWorkspaceSnapshot }
    | { ok: false; status: number; code: string; error: string }
  > {
    if (this.#closed) {
      return {
        ok: false,
        status: 503,
        code: 'CLOSED',
        error: 'Preview supervisor is shutting down',
      }
    }
    const root = resolve(workspaceRoot)
    const ws = this.#getWorkspace(root)
    const read = await this.#readConfigOrDefault(root)
    if (!read.config) {
      return {
        ok: false,
        status: read.hasLaunchConfig ? 400 : 404,
        code: read.hasLaunchConfig ? 'INVALID_LAUNCH_CONFIG' : 'NO_LAUNCH_CONFIG',
        error: read.error ?? 'No .superagent/launch.json found in workspace',
      }
    }
    const cfg = read.config.servers.find((s) => s.name === serverName)
    if (!cfg) {
      return {
        ok: false,
        status: 404,
        code: 'NOT_FOUND',
        error: `Unknown server "${serverName}" in .superagent/launch.json`,
      }
    }

    const sig = previewCommandSignature(cfg)
    if (opts?.expectedSignature !== undefined && sig !== opts.expectedSignature) {
      return {
        ok: false,
        status: 409,
        code: 'CONFIG_CHANGED',
        error:
          'Server configuration changed after approval proposal was created; please re-review and confirm the updated configuration',
      }
    }
    if (opts?.approve) {
      ws.approvedCommands.add(sig)
    } else if (!ws.approvedCommands.has(sig)) {
      return {
        ok: false,
        status: 400,
        code: 'CONFIRMATION_REQUIRED',
        error:
          'explicit user confirmation (confirmed: true) is required before running a server command for the first time',
      }
    }

    const existingFast = ws.servers.get(cfg.name)
    if (
      existingFast?.child &&
      !existingFast.stopping &&
      !existingFast.stopPromise &&
      (existingFast.status === 'running' || existingFast.status === 'starting')
    ) {
      return {
        ok: true,
        server: this.#toServerState(ws, cfg),
        snapshot: await this.getSnapshot(root),
      }
    }

    const confinedCwd = await resolveConfinedCwd(root, cfg.cwd, { requireExisting: true })
    if (!confinedCwd.ok) {
      return {
        ok: false,
        status: 400,
        code: 'INVALID_CWD',
        error: `Server "${cfg.name}" cwd ${confinedCwd.error}`,
      }
    }

    while (true) {
      if (this.#closed) {
        return {
          ok: false,
          status: 503,
          code: 'CLOSED',
          error: 'Preview supervisor is shutting down',
        }
      }
      const existing = ws.servers.get(cfg.name)
      if (existing?.stopPromise) {
        await existing.stopPromise
        continue
      }
      if (
        existing?.child &&
        !existing.stopping &&
        (existing.status === 'running' || existing.status === 'starting')
      ) {
        return {
          ok: true,
          server: this.#toServerState(ws, cfg),
          snapshot: await this.getSnapshot(root),
        }
      }
      break
    }

    const cwd = confinedCwd.realCwd
    const env: NodeJS.ProcessEnv = {
      ...process.env,
      PORT: String(cfg.port),
      ...(cfg.env ?? {}),
    }
    const child = spawn(cfg.command, {
      cwd,
      env,
      shell: true,
      detached: process.platform !== 'win32',
      stdio: ['ignore', 'pipe', 'pipe'],
    })

    const rt: ManagedServerRuntime = {
      server: cfg,
      child,
      status: 'starting',
      pid: child.pid,
      startedAt: this.#now(),
      stopping: false,
    }
    ws.servers.set(cfg.name, rt)
    this.#appendLog(
      ws,
      cfg.name,
      'system',
      `Starting "${cfg.name}" (${cfg.command}) on :${cfg.port}`,
    )
    this.#emitChange(root)

    child.stdout?.setEncoding('utf8')
    child.stdout?.on('data', (chunk: string) => this.#appendLog(ws, cfg.name, 'stdout', chunk))
    child.stderr?.setEncoding('utf8')
    child.stderr?.on('data', (chunk: string) => this.#appendLog(ws, cfg.name, 'stderr', chunk))

    child.on('error', (err) => {
      rt.status = 'error'
      rt.lastError = err.message
      rt.child = null
      this.#appendLog(ws, cfg.name, 'stderr', `Process error: ${err.message}`)
      this.#emitChange(root)
    })

    child.on('exit', (code, signal) => {
      rt.exitCode = code
      rt.signal = signal
      rt.child = null
      rt.pid = undefined
      if (rt.stopping) {
        rt.status = 'stopped'
      } else if (code !== 0 && code !== null) {
        rt.status = 'error'
        rt.lastError = `Exited with code ${code}`
      } else {
        rt.status = 'stopped'
      }
      this.#appendLog(
        ws,
        cfg.name,
        'system',
        `Process exited (code=${code ?? 'null'}, signal=${signal ?? 'none'})`,
      )
      this.#emitChange(root)
    })

    // Wait for loopback readiness check up to readyTimeoutMs (capped at 15s for interactive API responsiveness)
    const timeoutMs = Math.min(cfg.readyTimeoutMs ?? 30_000, 15_000)
    const deadline = Date.now() + timeoutMs
    const isStartAborted = () => rt.child === null || rt.status === 'error' || rt.stopping
    while (Date.now() < deadline) {
      if (isStartAborted()) break
      const ready = await probeHttpReady(cfg.url, cfg.readyPath ?? '/', cfg.port)
      if (isStartAborted()) break
      if (ready) {
        rt.status = 'running'
        rt.readyAt = this.#now()
        this.#appendLog(ws, cfg.name, 'system', `Ready at ${cfg.url}${cfg.readyPath ?? '/'}`)
        this.#emitChange(root)
        break
      }
      await new Promise((r) => setTimeout(r, 150))
    }

    if (rt.status === 'starting' && rt.child !== null && !rt.stopping) {
      // Process is still alive; mark running if TCP is open, otherwise leave starting with note.
      const tcpUp =
        (await probeTcpPort(cfg.port, '127.0.0.1')) || (await probeTcpPort(cfg.port, '::1'))
      if (tcpUp && rt.status === 'starting' && rt.child !== null && !rt.stopping) {
        rt.status = 'running'
        rt.readyAt = this.#now()
        this.#emitChange(root)
      }
    }

    return {
      ok: true,
      server: this.#toServerState(ws, cfg),
      snapshot: await this.getSnapshot(root),
    }
  }

  async stopServer(
    workspaceRoot: string,
    serverName: string,
  ): Promise<
    | { ok: true; server: PreviewServerState; snapshot: PreviewWorkspaceSnapshot }
    | { ok: false; status: number; code: string; error: string }
  > {
    const root = resolve(workspaceRoot)
    const ws = this.#getWorkspace(root)
    const read = await this.#readConfigOrDefault(root)
    const cfg = read.config?.servers.find((s) => s.name === serverName)
    const rt = ws.servers.get(serverName)
    if (!cfg && !rt) {
      return {
        ok: false,
        status: 404,
        code: 'NOT_FOUND',
        error: `Unknown server "${serverName}"`,
      }
    }
    if (rt) {
      const stopPromise = this.#stopRuntime(ws, serverName, rt, `Stopping "${serverName}"`)
      if (stopPromise) {
        await stopPromise
        this.#emitChange(root)
      }
    }
    const snapshot = await this.getSnapshot(root)
    const serverState =
      snapshot.servers.find((s) => s.name === serverName) ??
      this.#toServerState(ws, cfg ?? rt!.server)
    return { ok: true, server: serverState, snapshot }
  }

  async restartServer(
    workspaceRoot: string,
    serverName: string,
    opts?: { approve?: boolean; expectedSignature?: string },
  ): Promise<
    | { ok: true; server: PreviewServerState; snapshot: PreviewWorkspaceSnapshot }
    | { ok: false; status: number; code: string; error: string }
  > {
    if (this.#closed) {
      return {
        ok: false,
        status: 503,
        code: 'CLOSED',
        error: 'Preview supervisor is shutting down',
      }
    }
    const root = resolve(workspaceRoot)
    const ws = this.#getWorkspace(root)
    const read = await this.#readConfigOrDefault(root)
    if (!read.config) {
      return {
        ok: false,
        status: read.hasLaunchConfig ? 400 : 404,
        code: read.hasLaunchConfig ? 'INVALID_LAUNCH_CONFIG' : 'NO_LAUNCH_CONFIG',
        error: read.error ?? 'No .superagent/launch.json found in workspace',
      }
    }
    const cfg = read.config.servers.find((s) => s.name === serverName)
    if (!cfg) {
      return {
        ok: false,
        status: 404,
        code: 'NOT_FOUND',
        error: `Unknown server "${serverName}" in .superagent/launch.json`,
      }
    }
    const sig = previewCommandSignature(cfg)
    if (opts?.expectedSignature !== undefined && sig !== opts.expectedSignature) {
      return {
        ok: false,
        status: 409,
        code: 'CONFIG_CHANGED',
        error:
          'Server configuration changed after approval proposal was created; please re-review and confirm the updated configuration',
      }
    }
    if (!opts?.approve && !ws.approvedCommands.has(sig)) {
      return {
        ok: false,
        status: 400,
        code: 'CONFIRMATION_REQUIRED',
        error:
          'explicit user confirmation (confirmed: true) is required before running a server command for the first time',
      }
    }
    await this.stopServer(workspaceRoot, serverName)
    return this.startServer(workspaceRoot, serverName, opts)
  }

  getLogs(
    workspaceRoot: string,
    opts?: { server?: string; afterSeq?: number; limit?: number },
  ): { entries: PreviewLogEntry[]; nextSeq: number } {
    const root = resolve(workspaceRoot)
    const ws = this.#getWorkspace(root)
    const afterSeq = opts?.afterSeq ?? 0
    const limit = Math.min(Math.max(opts?.limit ?? 200, 1), MAX_LOG_ENTRIES_PER_WORKSPACE)
    let filtered = ws.logs.filter((e) => e.seq > afterSeq)
    if (opts?.server && opts.server.trim()) {
      const target = opts.server.trim()
      filtered = filtered.filter((e) => e.server === target)
    }
    const entries = filtered.slice(-limit)
    const nextSeq = entries.length > 0 ? entries[entries.length - 1]!.seq : afterSeq
    return { entries, nextSeq }
  }

  async #resolveAllowedTargetUrl(
    workspaceRoot: string,
    requestedUrl?: string,
    serverName?: string,
  ): Promise<{ ok: true; url: string; server: LaunchServerConfig } | { ok: false; error: string }> {
    const root = resolve(workspaceRoot)
    const read = await this.#readConfigOrDefault(root)
    if (!read.config || read.config.servers.length === 0) {
      return { ok: false, error: 'No configured servers in .superagent/launch.json' }
    }
    const server = serverName
      ? read.config.servers.find((s) => s.name === serverName)
      : read.config.servers[0]
    if (!server) {
      return { ok: false, error: `Unknown server "${serverName}" in .superagent/launch.json` }
    }
    const targetUrl = requestedUrl?.trim() || server.url
    if (!isAllowedConfiguredPreviewUrl(targetUrl, read.config.servers)) {
      return {
        ok: false,
        error: `Preview URL "${targetUrl}" is not an allowed loopback origin configured in .superagent/launch.json`,
      }
    }
    return { ok: true, url: targetUrl, server }
  }

  async screenshot(input: {
    workspaceRoot: string
    url?: string
    server?: string
    viewportWidth?: number
    viewportHeight?: number
  }): Promise<PreviewScreenshotResult> {
    const root = resolve(input.workspaceRoot)
    const ws = this.#getWorkspace(root)
    const target = await this.#resolveAllowedTargetUrl(root, input.url, input.server)
    if (!target.ok) {
      return {
        ok: false,
        url: input.url ?? '',
        width: input.viewportWidth ?? 1280,
        height: input.viewportHeight ?? 800,
        consoleErrorCount: 1,
        consoleWarningCount: 0,
        consoleLogs: [],
        summary: target.error,
        error: target.error,
      }
    }
    ws.verification = {
      ...ws.verification,
      status: 'verifying',
      url: target.url,
      server: target.server.name,
    }
    this.#emitChange(root)

    const result = await this.#verifier.screenshot({
      url: target.url,
      viewportWidth: input.viewportWidth ?? 1280,
      viewportHeight: input.viewportHeight ?? 800,
    })

    ws.verification = {
      status: result.ok ? 'verified' : 'failed',
      url: result.url,
      server: target.server.name,
      consoleErrorCount: result.consoleErrorCount,
      consoleWarningCount: result.consoleWarningCount,
      ...(result.httpStatus !== undefined ? { httpStatus: result.httpStatus } : {}),
      verifiedAt: this.#now(),
      summary: result.summary,
      ...(result.screenshotDataUrl ? { screenshotDataUrl: result.screenshotDataUrl } : {}),
      consoleLogs: result.consoleLogs.slice(-50),
    }
    this.#appendLog(
      ws,
      target.server.name,
      'verify',
      result.ok
        ? `Auto-verify passed · ${result.consoleErrorCount} console errors${result.httpStatus ? ` · ${result.httpStatus} OK` : ''}`
        : `Auto-verify failed · ${result.consoleErrorCount} console errors${result.error ? ` · ${result.error}` : ''}`,
    )
    this.#emitChange(root)
    return result
  }

  async consoleLogs(input: {
    workspaceRoot: string
    url?: string
    server?: string
  }): Promise<PreviewConsoleLogsResult> {
    const root = resolve(input.workspaceRoot)
    const ws = this.#getWorkspace(root)
    const target = await this.#resolveAllowedTargetUrl(root, input.url, input.server)
    if (!target.ok) {
      return {
        ok: false,
        url: input.url ?? '',
        consoleErrorCount: 1,
        consoleWarningCount: 0,
        logs: [],
        error: target.error,
      }
    }
    const result = await this.#verifier.consoleLogs({ url: target.url })
    ws.verification = {
      ...ws.verification,
      status: result.ok ? 'verified' : 'failed',
      url: result.url,
      server: target.server.name,
      consoleErrorCount: result.consoleErrorCount,
      consoleWarningCount: result.consoleWarningCount,
      ...(result.httpStatus !== undefined ? { httpStatus: result.httpStatus } : {}),
      verifiedAt: this.#now(),
      consoleLogs: result.logs.slice(-50),
    }
    this.#appendLog(
      ws,
      target.server.name,
      'verify',
      `Console check on ${result.url} · ${result.consoleErrorCount} errors, ${result.consoleWarningCount} warnings`,
    )
    this.#emitChange(root)
    return result
  }

  async interact(input: PreviewInteractInput): Promise<PreviewInteractResult> {
    const root = resolve(input.workspaceRoot)
    const ws = this.#getWorkspace(root)
    const target = await this.#resolveAllowedTargetUrl(root, input.url)
    if (!target.ok) {
      return {
        ok: false,
        url: input.url,
        action: input.action,
        consoleErrorCount: 1,
        consoleLogs: [],
        error: target.error,
      }
    }
    const result = await this.#verifier.interact({
      url: target.url,
      action: input.action,
      ...(input.selector !== undefined ? { selector: input.selector } : {}),
      ...(input.value !== undefined ? { value: input.value } : {}),
      ...(input.expression !== undefined ? { expression: input.expression } : {}),
      ...(input.viewportWidth !== undefined ? { viewportWidth: input.viewportWidth } : {}),
      ...(input.viewportHeight !== undefined ? { viewportHeight: input.viewportHeight } : {}),
    })
    this.#appendLog(
      ws,
      target.server.name,
      'verify',
      `Interact (${input.action}${input.selector ? ` ${input.selector}` : ''}) on ${target.url} · ${result.ok ? 'ok' : (result.error ?? 'failed')}`,
    )
    this.#emitChange(root)
    return result
  }

  async close(): Promise<void> {
    this.#closed = true
    this.#logSubscribers.clear()
    for (const ws of this.#workspaces.values()) {
      this.#invalidateWorkspaceCache(ws)
      for (const [name, rt] of ws.servers.entries()) {
        this.#stopRuntime(ws, name, rt)
      }
    }
    while (this.#pendingStops.size > 0) {
      await Promise.all([...this.#pendingStops])
    }
  }
}
