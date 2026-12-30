// Pure contracts, `.superagent/launch.json` schema validation, and loopback URL guards
// shared between Hub control plane, Preview supervisor adapter, API routes, and CLI/GUI.

export type DevServerStatus = 'stopped' | 'starting' | 'running' | 'unhealthy' | 'error'

export interface LaunchReadinessConfig {
  /** HTTP path to probe on loopback (defaults to `/`). */
  path?: string
  /** Expected HTTP status codes (defaults to 2xx/3xx). */
  expectStatus?: number[]
  /** Readiness timeout in milliseconds (defaults to 15000). */
  timeoutMs?: number
  /** Probe interval in milliseconds (defaults to 250). */
  intervalMs?: number
}

export interface LaunchServerEntry {
  name: string
  command: string
  cwd?: string
  port: number
  url?: string
  framework?: string
  env?: Record<string, string>
  readiness?: LaunchReadinessConfig
}

export interface LaunchJsonConfig {
  version: 1
  servers: LaunchServerEntry[]
}

export interface DetectedServerCandidate extends LaunchServerEntry {
  source: string
  reason: string
}

export interface DevServerRuntimeView {
  name: string
  command: string
  cwd: string
  port: number
  url: string
  framework?: string
  status: DevServerStatus
  pid?: number
  startedAt?: number
  lastHealthAt?: number
  lastError?: string
  exitCode?: number | null
}

export interface DevServerLogEntry {
  seq: number
  at: number
  stream: 'stdout' | 'stderr' | 'system'
  text: string
}

export interface PreviewConsoleLogEntry {
  level: 'log' | 'info' | 'warn' | 'error'
  text: string
  at: number
  source?: string
}

export interface PreviewVerificationResult {
  verified: boolean
  url: string
  title?: string
  statusCode?: number
  consoleErrors: number
  consoleWarnings: number
  consoleLogs: PreviewConsoleLogEntry[]
  screenshotBase64?: string
  screenshotMimeType?: 'image/png'
  verifiedAt: number
  engine: 'cdp' | 'http_fallback'
  summary: string
}

export interface PreviewInteractInput {
  rootPath: string
  url?: string
  serverName?: string
  action: 'click' | 'fill' | 'type' | 'wait' | 'dom_snapshot' | 'evaluate_text'
  selector?: string
  value?: string
  waitMs?: number
}

export interface PreviewInteractResult {
  ok: boolean
  url: string
  action: PreviewInteractInput['action']
  matched?: boolean
  text?: string
  title?: string
  htmlSnippet?: string
  consoleErrors: number
  consoleLogs: PreviewConsoleLogEntry[]
  engine: 'cdp' | 'http_fallback'
  error?: string
}

export interface PreviewWorkspaceSnapshot {
  rootPath: string
  configPath: string
  hasLaunchJson: boolean
  servers: DevServerRuntimeView[]
  autoVerify: boolean
  lastVerification: PreviewVerificationResult | null
  configError?: string
}

export interface PreviewChangeEvent {
  rootPath: string
  serverName?: string
  reason: 'status' | 'logs' | 'config' | 'auto_verify' | 'verification'
}

export interface PreviewSupervisorPort {
  detectServers(rootPath: string): Promise<{
    rootPath: string
    configPath: string
    hasLaunchJson: boolean
    candidates: DetectedServerCandidate[]
    proposedConfig: LaunchJsonConfig
  }>
  getWorkspaceSnapshot(rootPath: string): Promise<PreviewWorkspaceSnapshot>
  writeLaunchConfig(
    rootPath: string,
    config: LaunchJsonConfig,
  ): Promise<
    { ok: true; configPath: string; config: LaunchJsonConfig } | { ok: false; error: string }
  >
  startServer(
    rootPath: string,
    serverName: string,
  ): Promise<{ ok: true; server: DevServerRuntimeView } | { ok: false; error: string }>
  stopServer(
    rootPath: string,
    serverName: string,
  ): Promise<{ ok: true; server: DevServerRuntimeView } | { ok: false; error: string }>
  restartServer(
    rootPath: string,
    serverName: string,
  ): Promise<{ ok: true; server: DevServerRuntimeView } | { ok: false; error: string }>
  stopWorkspace(rootPath: string): Promise<void>
  stopAll(): Promise<void>
  getLogs(
    rootPath: string,
    serverName: string,
    opts?: { afterSeq?: number; limit?: number },
  ): DevServerLogEntry[]
  getAutoVerify(rootPath: string): boolean
  setAutoVerify(rootPath: string, enabled: boolean): boolean
  isServerApproved(rootPath: string, serverName: string): boolean
  approveServer(rootPath: string, serverName: string): void
  screenshot(opts: {
    rootPath: string
    url?: string
    serverName?: string
    fullPage?: boolean
  }): Promise<PreviewVerificationResult | { ok: false; error: string }>
  consoleLogs(opts: { rootPath: string; url?: string; serverName?: string }): Promise<
    | {
        ok: true
        url: string
        consoleErrors: number
        consoleWarnings: number
        logs: PreviewConsoleLogEntry[]
        engine: 'cdp' | 'http_fallback'
      }
    | { ok: false; error: string }
  >
  interact(input: PreviewInteractInput): Promise<PreviewInteractResult>
  subscribe(fn: (ev: PreviewChangeEvent) => void): () => void
}

const LOOPBACK_HOSTS = new Set(['localhost', '127.0.0.1', '[::1]', '::1'])
const SERVER_NAME_RE = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$/

export function isLoopbackHostname(hostname: string): boolean {
  return LOOPBACK_HOSTS.has(hostname.trim().toLowerCase())
}

export function normalizeLoopbackUrl(
  raw: string,
): { ok: true; url: string; parsed: URL } | { ok: false; error: string } {
  const trimmed = raw.trim()
  if (!trimmed) return { ok: false, error: 'preview URL is required' }
  let parsed: URL
  try {
    parsed = new URL(trimmed)
  } catch {
    return { ok: false, error: `invalid preview URL: ${trimmed}` }
  }
  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
    return { ok: false, error: `unsupported preview URL scheme: ${parsed.protocol}` }
  }
  if (!isLoopbackHostname(parsed.hostname)) {
    return {
      ok: false,
      error: `preview URL must target a loopback host (localhost, 127.0.0.1, or [::1]), got: ${parsed.hostname}`,
    }
  }
  return { ok: true, url: parsed.toString(), parsed }
}

export function defaultServerUrl(port: number): string {
  return `http://localhost:${port}`
}

export function effectivePortOfUrl(parsed: URL): number {
  if (parsed.port) return Number(parsed.port)
  return parsed.protocol === 'https:' ? 443 : 80
}

/**
 * Validates that [rawUrl] is a loopback URL and matches one of the configured
 * `.superagent/launch.json` server ports/origins.
 */
export function isAllowedConfiguredPreviewUrl(
  rawUrl: string,
  servers: readonly Pick<LaunchServerEntry, 'port' | 'url'>[],
): { ok: true; url: string; parsed: URL } | { ok: false; error: string } {
  const norm = normalizeLoopbackUrl(rawUrl)
  if (!norm.ok) return norm
  if (servers.length === 0) {
    return { ok: false, error: 'no preview servers configured in .superagent/launch.json' }
  }
  const targetPort = effectivePortOfUrl(norm.parsed)
  const allowedPorts = new Set<number>()
  for (const s of servers) {
    allowedPorts.add(s.port)
    if (s.url) {
      const sNorm = normalizeLoopbackUrl(s.url)
      if (sNorm.ok) allowedPorts.add(effectivePortOfUrl(sNorm.parsed))
    }
  }
  if (!allowedPorts.has(targetPort)) {
    return {
      ok: false,
      error: `preview URL port ${targetPort} is not configured in .superagent/launch.json (allowed: ${[...allowedPorts].sort((a, b) => a - b).join(', ')})`,
    }
  }
  return norm
}

export function validateLaunchJson(
  raw: unknown,
): { ok: true; config: LaunchJsonConfig } | { ok: false; error: string } {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return { ok: false, error: 'launch.json must be a JSON object' }
  }
  const obj = raw as Record<string, unknown>
  if (obj.version !== undefined && obj.version !== 1) {
    return { ok: false, error: `unsupported launch.json version: ${String(obj.version)}` }
  }
  if (!Array.isArray(obj.servers)) {
    return { ok: false, error: 'launch.json must contain a "servers" array' }
  }
  const servers: LaunchServerEntry[] = []
  const seenNames = new Set<string>()
  for (let i = 0; i < obj.servers.length; i++) {
    const item = obj.servers[i]
    if (!item || typeof item !== 'object' || Array.isArray(item)) {
      return { ok: false, error: `servers[${i}] must be an object` }
    }
    const rec = item as Record<string, unknown>
    const name = typeof rec.name === 'string' ? rec.name.trim() : ''
    if (!name || !SERVER_NAME_RE.test(name)) {
      return {
        ok: false,
        error: `servers[${i}].name must match ${SERVER_NAME_RE.source}`,
      }
    }
    if (seenNames.has(name)) {
      return { ok: false, error: `duplicate server name in launch.json: ${name}` }
    }
    seenNames.add(name)

    const command = typeof rec.command === 'string' ? rec.command.trim() : ''
    if (!command) {
      return { ok: false, error: `servers[${i}].command is required` }
    }

    const port = typeof rec.port === 'number' ? rec.port : Number.NaN
    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      return { ok: false, error: `servers[${i}].port must be an integer between 1 and 65535` }
    }

    let url = defaultServerUrl(port)
    if (rec.url !== undefined) {
      if (typeof rec.url !== 'string') {
        return { ok: false, error: `servers[${i}].url must be a string` }
      }
      const norm = normalizeLoopbackUrl(rec.url)
      if (!norm.ok) return { ok: false, error: `servers[${i}].url: ${norm.error}` }
      url = norm.url
    }

    let cwd: string | undefined
    if (rec.cwd !== undefined) {
      if (typeof rec.cwd !== 'string' || !rec.cwd.trim()) {
        return { ok: false, error: `servers[${i}].cwd must be a non-empty string` }
      }
      cwd = rec.cwd.trim()
    }

    let framework: string | undefined
    if (rec.framework !== undefined) {
      if (typeof rec.framework !== 'string') {
        return { ok: false, error: `servers[${i}].framework must be a string` }
      }
      framework = rec.framework.trim() || undefined
    }

    let env: Record<string, string> | undefined
    if (rec.env !== undefined) {
      if (!rec.env || typeof rec.env !== 'object' || Array.isArray(rec.env)) {
        return { ok: false, error: `servers[${i}].env must be a string map` }
      }
      env = {}
      for (const [k, v] of Object.entries(rec.env as Record<string, unknown>)) {
        if (typeof v !== 'string') {
          return { ok: false, error: `servers[${i}].env.${k} must be a string` }
        }
        env[k] = v
      }
    }

    let readiness: LaunchReadinessConfig | undefined
    if (rec.readiness !== undefined) {
      if (!rec.readiness || typeof rec.readiness !== 'object' || Array.isArray(rec.readiness)) {
        return { ok: false, error: `servers[${i}].readiness must be an object` }
      }
      const r = rec.readiness as Record<string, unknown>
      readiness = {}
      if (r.path !== undefined) {
        if (typeof r.path !== 'string' || !r.path.startsWith('/')) {
          return { ok: false, error: `servers[${i}].readiness.path must start with "/"` }
        }
        readiness.path = r.path
      }
      if (r.expectStatus !== undefined) {
        if (
          !Array.isArray(r.expectStatus) ||
          !r.expectStatus.every(
            (n) => typeof n === 'number' && Number.isInteger(n) && n >= 100 && n < 600,
          )
        ) {
          return {
            ok: false,
            error: `servers[${i}].readiness.expectStatus must be HTTP status codes`,
          }
        }
        readiness.expectStatus = [...r.expectStatus]
      }
      if (r.timeoutMs !== undefined) {
        if (typeof r.timeoutMs !== 'number' || r.timeoutMs < 500 || r.timeoutMs > 120_000) {
          return { ok: false, error: `servers[${i}].readiness.timeoutMs must be 500..120000` }
        }
        readiness.timeoutMs = Math.round(r.timeoutMs)
      }
      if (r.intervalMs !== undefined) {
        if (typeof r.intervalMs !== 'number' || r.intervalMs < 50 || r.intervalMs > 10_000) {
          return { ok: false, error: `servers[${i}].readiness.intervalMs must be 50..10000` }
        }
        readiness.intervalMs = Math.round(r.intervalMs)
      }
    }

    servers.push({
      name,
      command,
      ...(cwd ? { cwd } : {}),
      port,
      url,
      ...(framework ? { framework } : {}),
      ...(env ? { env } : {}),
      ...(readiness ? { readiness } : {}),
    })
  }

  return { ok: true, config: { version: 1, servers } }
}

export function parseLaunchJson(
  rawText: string,
): { ok: true; config: LaunchJsonConfig } | { ok: false; error: string } {
  try {
    return validateLaunchJson(JSON.parse(rawText))
  } catch (err) {
    return {
      ok: false,
      error: `invalid launch.json syntax: ${err instanceof Error ? err.message : String(err)}`,
    }
  }
}

export function serializeLaunchJson(config: LaunchJsonConfig): string {
  return `${JSON.stringify(config, null, 2)}\n`
}
