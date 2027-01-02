// Pure contracts and loopback URL guardrails for Hub-managed `.superagent/launch.json`
// dev servers, embedded Preview panes, and agent auto-verification tools.

export type LaunchFramework =
  | 'vite'
  | 'nextjs'
  | 'flutter'
  | 'node'
  | 'astro'
  | 'nuxt'
  | 'svelte'
  | 'cra'
  | 'custom'

export interface LaunchServerConfig {
  name: string
  framework?: LaunchFramework
  command: string
  cwd: string
  port: number
  url: string
  env?: Record<string, string>
  readyPath?: string
  readyTimeoutMs?: number
}

export interface LaunchConfigFile {
  version: 1
  autoVerify: boolean
  servers: LaunchServerConfig[]
}

export interface DetectedLaunchServer {
  name: string
  framework: LaunchFramework
  command: string
  cwd: string
  port: number
  url: string
  readyPath: string
  reason: string
}

export type PreviewServerStatus = 'stopped' | 'starting' | 'running' | 'error'

export interface PreviewServerState {
  name: string
  framework: LaunchFramework
  command: string
  cwd: string
  port: number
  url: string
  env?: Record<string, string>
  readyPath: string
  readyTimeoutMs: number
  status: PreviewServerStatus
  pid?: number
  startedAt?: number
  readyAt?: number
  exitCode?: number | null
  signal?: string | null
  lastError?: string
  approved: boolean
}

export type PreviewLogStream = 'stdout' | 'stderr' | 'verify' | 'system'

export interface PreviewLogEntry {
  seq: number
  ts: number
  server: string
  stream: PreviewLogStream
  line: string
}

export type PreviewVerificationStatus = 'idle' | 'verifying' | 'verified' | 'failed'

export interface PreviewConsoleEntry {
  level: 'log' | 'info' | 'warn' | 'error'
  text: string
  ts: number
  source?: string
}

export interface PreviewVerificationState {
  status: PreviewVerificationStatus
  url?: string
  server?: string
  consoleErrorCount: number
  consoleWarningCount: number
  httpStatus?: number
  verifiedAt?: number
  summary?: string
  screenshotDataUrl?: string
  consoleLogs?: PreviewConsoleEntry[]
}

export interface PreviewWorkspaceSnapshot {
  workspaceRoot: string
  configPath: string
  hasLaunchConfig: boolean
  configError?: string
  autoVerify: boolean
  servers: PreviewServerState[]
  detected: DetectedLaunchServer[]
  verification: PreviewVerificationState
}

export interface PreviewScreenshotResult {
  ok: boolean
  url: string
  width: number
  height: number
  httpStatus?: number
  title?: string
  consoleErrorCount: number
  consoleWarningCount: number
  consoleLogs: PreviewConsoleEntry[]
  screenshotBase64?: string
  screenshotDataUrl?: string
  summary: string
  error?: string
}

export interface PreviewConsoleLogsResult {
  ok: boolean
  url: string
  httpStatus?: number
  consoleErrorCount: number
  consoleWarningCount: number
  logs: PreviewConsoleEntry[]
  error?: string
}

export type PreviewInteractAction = 'click' | 'fill' | 'type' | 'inspect_dom' | 'evaluate'

export interface PreviewInteractInput {
  workspaceRoot: string
  url: string
  action: PreviewInteractAction
  selector?: string
  value?: string
  expression?: string
  viewportWidth?: number
  viewportHeight?: number
}

export interface PreviewInteractResult {
  ok: boolean
  url: string
  action: PreviewInteractAction
  title?: string
  domSummary?: string
  result?: unknown
  consoleErrorCount: number
  consoleLogs: PreviewConsoleEntry[]
  error?: string
}

export interface PreviewManagerPort {
  getSnapshot(workspaceRoot: string): Promise<PreviewWorkspaceSnapshot>
  detectServers(workspaceRoot: string): Promise<DetectedLaunchServer[]>
  saveConfig(
    workspaceRoot: string,
    config: LaunchConfigFile,
    opts?: { approveCommands?: boolean },
  ): Promise<PreviewWorkspaceSnapshot>
  setAutoVerify(workspaceRoot: string, enabled: boolean): Promise<PreviewWorkspaceSnapshot>
  isServerCommandApproved(workspaceRoot: string, serverName: string): Promise<boolean>
  startServer(
    workspaceRoot: string,
    serverName: string,
    opts?: { approve?: boolean; expectedSignature?: string },
  ): Promise<
    | { ok: true; server: PreviewServerState; snapshot: PreviewWorkspaceSnapshot }
    | { ok: false; status: number; code: string; error: string }
  >
  stopServer(
    workspaceRoot: string,
    serverName: string,
  ): Promise<
    | { ok: true; server: PreviewServerState; snapshot: PreviewWorkspaceSnapshot }
    | { ok: false; status: number; code: string; error: string }
  >
  restartServer(
    workspaceRoot: string,
    serverName: string,
    opts?: { approve?: boolean; expectedSignature?: string },
  ): Promise<
    | { ok: true; server: PreviewServerState; snapshot: PreviewWorkspaceSnapshot }
    | { ok: false; status: number; code: string; error: string }
  >
  getLogs(
    workspaceRoot: string,
    opts?: { server?: string; afterSeq?: number; limit?: number },
  ): { entries: PreviewLogEntry[]; nextSeq: number }
  subscribeLogs?(workspaceRoot: string, fn: (entry: PreviewLogEntry) => void): () => void
  screenshot(input: {
    workspaceRoot: string
    url?: string
    server?: string
    viewportWidth?: number
    viewportHeight?: number
  }): Promise<PreviewScreenshotResult>
  consoleLogs(input: {
    workspaceRoot: string
    url?: string
    server?: string
  }): Promise<PreviewConsoleLogsResult>
  interact(input: PreviewInteractInput): Promise<PreviewInteractResult>
  close(): Promise<void>
}

const LOOPBACK_HOSTS = new Set(['localhost', '127.0.0.1', '[::1]', '::1'])

/**
 * Canonical approval signature for a configured dev server command.
 * Covers all execution-affecting fields (`name`, `cwd`, `command`, `port`, and
 * sorted `env` entries) so any mutation invalidates prior approval.
 */
export function previewCommandSignature(
  server: Pick<LaunchServerConfig, 'name' | 'cwd' | 'command' | 'port' | 'env'>,
): string {
  const canonicalEnv = JSON.stringify(
    Object.entries(server.env ?? {}).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)),
  )
  return `${server.name}\0${server.cwd}\0${server.command}\0${server.port}\0${canonicalEnv}`
}

/**
 * Returns true if and only if `rawUrl` is an http/https URL pointing strictly
 * at a loopback origin (`localhost`, `127.0.0.1`, `[::1]`).
 */
export function isLoopbackUrl(rawUrl: string): boolean {
  const trimmed = rawUrl.trim()
  if (!trimmed) return false
  let parsed: URL
  try {
    parsed = new URL(trimmed)
  } catch {
    return false
  }
  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return false
  const host = parsed.hostname.toLowerCase()
  return LOOPBACK_HOSTS.has(host)
}

function normalizedPort(url: URL): number {
  if (url.port) return Number(url.port)
  return url.protocol === 'https:' ? 443 : 80
}

/**
 * Verifies that `rawUrl` is a loopback URL AND matches the port of one of the
 * configured `.superagent/launch.json` servers.
 */
export function isAllowedConfiguredPreviewUrl(
  rawUrl: string,
  servers: readonly Pick<LaunchServerConfig, 'port' | 'url'>[],
): boolean {
  if (!isLoopbackUrl(rawUrl)) return false
  let parsed: URL
  try {
    parsed = new URL(rawUrl.trim())
  } catch {
    return false
  }
  const targetPort = normalizedPort(parsed)
  for (const s of servers) {
    if (s.port === targetPort) return true
    try {
      const serverUrl = new URL(s.url)
      if (normalizedPort(serverUrl) === targetPort) return true
    } catch {
      // ignore malformed server url
    }
  }
  return false
}
