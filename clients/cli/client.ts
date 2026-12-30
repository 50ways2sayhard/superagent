// The `superagent` side of the client API: where the Hub is, who we are, and how to call it.
import { mkdirSync, readFileSync, rmSync, writeFileSync, existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { homedir } from 'node:os'

export class UsageError extends Error {}
export class HubUnreachable extends Error {}
export class RequestAborted extends Error {
  constructor(message = 'request aborted', options?: ErrorOptions) {
    super(message, options)
    this.name = 'RequestAborted'
  }
}
export type TokenSource =
  | { kind: 'flag'; label: '--token' }
  | { kind: 'env'; name: 'SA_TOKEN' | 'SA_DEBUG_MCP_TOKEN'; overridesSavedLogin?: boolean }
  | { kind: 'config'; path: string }
  | { kind: 'stdin' }
  | { kind: 'prompt' }

export interface ApiErrorContext {
  hub?: string
  path?: string
  tokenSource?: TokenSource
}

export class ApiError extends Error {
  status: number
  hub?: string
  path?: string
  tokenSource?: TokenSource
  constructor(status: number, message: string, ctx: ApiErrorContext = {}) {
    super(message)
    this.name = 'ApiError'
    this.status = status
    this.hub = ctx.hub
    this.path = ctx.path
    this.tokenSource = ctx.tokenSource
  }
}

const RESOURCE_BY_ENDPOINT: Record<string, string> = {
  'projects/save': 'projects',
  'roles/save': 'roles',
  'plugins/preview': 'plugins',
  'plugins/install': 'plugins',
  'plugins/setup': 'plugins',
  'plugins/update': 'plugins',
  'plugins/remove': 'plugins',
  'plugins/reload': 'plugins',
  'plugins/logs': 'plugins',
  integrations: 'integrations',
  'integrations/save': 'integrations',
  'integrations/delete': 'integrations',
  'integrations/test': 'integrations',
  'integrations/sync': 'integrations',
  'integrations/auth/begin': 'integrations',
  'integrations/auth/poll': 'integrations',
  'integrations/auth/complete': 'integrations',
  'integrations/auth/logout': 'integrations',
  cron: 'cron jobs',
  'cron/save': 'cron jobs',
  'cron/delete': 'cron jobs',
  'cron/run-now': 'cron jobs',
  hooks: 'hooks',
  'hooks/save': 'hooks',
  'hooks/delete': 'hooks',
  'hooks/runs': 'hooks',
  'hooks/run-log': 'hooks',
  'hooks/retry': 'hooks',
  'hooks/test': 'hooks',
}

const READ_ONLY_ENDPOINTS = new Set([
  'plugins/preview',
  'plugins/logs',
  'integrations',
  'cron',
  'hooks',
  'hooks/runs',
  'hooks/run-log',
])

export function formatTokenSource(source?: TokenSource): string {
  if (!source) return 'configured credentials'
  switch (source.kind) {
    case 'flag':
      return source.label
    case 'env':
      return source.name
    case 'config':
      return source.path
    case 'stdin':
      return 'stdin'
    case 'prompt':
      return 'interactive prompt'
  }
}

type AuthRecoveryMode = 'auth' | 'admin' | 'debug' | 'full' | 'forbidden'

function formatAuthRecovery(
  hub: string | undefined,
  source: TokenSource | undefined,
  mode: AuthRecoveryMode,
): string {
  const loginCmd = hub ? `superagent login --hub ${hub}` : 'superagent login --hub <url>'
  if (source?.kind === 'env') {
    const envName = source.name
    if (source.overridesSavedLogin) {
      const lead = `${envName} overrides your saved login file.`
      const byMode: Record<AuthRecoveryMode, string> = {
        auth: `${lead} Run \`unset ${envName}\` to use your saved login, update ${envName}, or run \`${loginCmd}\`.`,
        admin: `${lead} Run \`unset ${envName}\` if your saved login is an admin, set ${envName} to an admin token, or run \`${loginCmd}\` with an admin token.`,
        debug: `${lead} Run \`unset ${envName}\` if your saved login has admin or readonly_debug access, set ${envName} to an admin or readonly_debug token, or run \`${loginCmd}\`.`,
        full: `${lead} Run \`unset ${envName}\` to use a full-scope saved login, update ${envName}, or run \`${loginCmd}\` with a full-scope token.`,
        forbidden: `${lead} If you intended to use a different account, run \`unset ${envName}\` or switch accounts with \`${loginCmd}\`.`,
      }
      return byMode[mode]
    }
    const lead =
      envName === 'SA_DEBUG_MCP_TOKEN' && mode === 'full'
        ? `${envName} is a read-only diagnostic token.`
        : `${envName} is set.`
    const byMode: Record<AuthRecoveryMode, string> = {
      auth: `${lead} Update ${envName}, or run \`unset ${envName}\` and \`${loginCmd}\`.`,
      admin: `${lead} Set ${envName} to an admin token, or run \`unset ${envName}\` and \`${loginCmd}\` with an admin token.`,
      debug: `${lead} Set ${envName} to an admin or readonly_debug token, or run \`unset ${envName}\` and \`${loginCmd}\`.`,
      full: `${lead} Set ${envName} to a full-scope token, or run \`unset ${envName}\` and \`${loginCmd}\` with a full-scope token.`,
      forbidden: `${lead} If you intended to use a different account, update ${envName} or run \`unset ${envName}\` and \`${loginCmd}\`.`,
    }
    return byMode[mode]
  }
  if (source?.kind === 'flag') {
    const byMode: Record<AuthRecoveryMode, string> = {
      auth: `Check the token passed to --token, or omit --token and run \`${loginCmd}\`.`,
      admin: `Pass an admin token via --token, or log in as an admin with \`${loginCmd}\`.`,
      debug: `Pass an admin or readonly_debug token via --token, or log in with \`${loginCmd}\`.`,
      full: `Pass a full-scope token via --token, or switch credentials with \`${loginCmd}\`.`,
      forbidden: `Verify that the account for --token has access to this resource, or switch accounts with \`${loginCmd}\`.`,
    }
    return byMode[mode]
  }
  if ((source?.kind === 'stdin' || source?.kind === 'prompt') && mode === 'auth') {
    return `Verify the token and try \`${loginCmd}\` again.`
  }
  const byMode: Record<AuthRecoveryMode, string> = {
    auth: `Re-authenticate with \`${loginCmd}\`.`,
    admin: `Log in as an admin with \`${loginCmd}\`.`,
    debug: `Log in with an admin or readonly_debug token using \`${loginCmd}\`.`,
    full: `Switch to a full-scope token with \`${loginCmd}\`.`,
    forbidden: `Verify your account has access to this resource, or switch accounts with \`${loginCmd}\`.`,
  }
  return byMode[mode]
}

export function formatApiError(err: ApiError): string {
  if (err.status !== 401 && err.status !== 403) return err.message

  const hubLabel = err.hub ?? 'the hub'
  const sourceLabel = formatTokenSource(err.tokenSource)
  const resource = err.path ? RESOURCE_BY_ENDPOINT[err.path] : undefined
  const isReadOnly = err.path ? READ_ONLY_ENDPOINTS.has(err.path) : false
  const ingVerb = isReadOnly ? 'accessing' : 'modifying'
  const baseVerb = isReadOnly ? 'access' : 'modify'

  if (err.status === 401) {
    const headline = resource
      ? `authentication failed while ${ingVerb} ${resource} on ${hubLabel} (credentials from ${sourceLabel}): ${err.message}.`
      : `authentication failed on ${hubLabel} (credentials from ${sourceLabel}): ${err.message}.`
    return `${headline} ${formatAuthRecovery(err.hub, err.tokenSource, 'auth')}`
  }

  if (/readonly_debug token is restricted/i.test(err.message)) {
    const headline = resource
      ? `read-only debug token cannot ${baseVerb} ${resource} on ${hubLabel} (credentials from ${sourceLabel}): ${err.message}.`
      : `read-only debug scope restricted on ${hubLabel} (credentials from ${sourceLabel}): ${err.message}.`
    return `${headline} ${formatAuthRecovery(err.hub, err.tokenSource, 'full')}`
  }

  if (/requires admin or readonly_debug token/i.test(err.message)) {
    const headline = `diagnostic access requires an admin or readonly_debug token on ${hubLabel} (credentials from ${sourceLabel}): ${err.message}.`
    return `${headline} ${formatAuthRecovery(err.hub, err.tokenSource, 'debug')}`
  }

  if (/admin only/i.test(err.message)) {
    const headline = resource
      ? `admin privileges required to ${baseVerb} ${resource} on ${hubLabel} (credentials from ${sourceLabel}): ${err.message}.`
      : `admin privileges required on ${hubLabel} (credentials from ${sourceLabel}): ${err.message}.`
    return `${headline} ${formatAuthRecovery(err.hub, err.tokenSource, 'admin')}`
  }

  const headline = resource
    ? `access denied while ${ingVerb} ${resource} on ${hubLabel} (credentials from ${sourceLabel}): ${err.message}.`
    : `access denied on ${hubLabel} (credentials from ${sourceLabel}): ${err.message}.`
  return `${headline} ${formatAuthRecovery(err.hub, err.tokenSource, 'forbidden')}`
}

export const DEFAULT_REQUEST_TIMEOUT_MS = 30_000
export const LONG_POLL_GRACE_MS = 10_000

export interface CallOptions {
  signal?: AbortSignal
  timeoutMs?: number
}

function defaultRequestTimeoutMs(): number {
  const raw = process.env.SA_RPC_TIMEOUT_MS
  if (raw !== undefined && raw.trim() !== '') {
    const parsed = Number(raw)
    if (Number.isFinite(parsed) && parsed > 0) return Math.floor(parsed)
  }
  return DEFAULT_REQUEST_TIMEOUT_MS
}

function resolveCallTimeoutMs(body: unknown, opts: CallOptions, fallbackMs: number): number {
  if (opts.timeoutMs !== undefined && Number.isFinite(opts.timeoutMs) && opts.timeoutMs > 0) {
    return Math.floor(opts.timeoutMs)
  }
  if (body && typeof body === 'object' && 'waitMs' in body) {
    const waitMs = (body as { waitMs?: unknown }).waitMs
    if (typeof waitMs === 'number' && Number.isFinite(waitMs) && waitMs >= 0) {
      return Math.floor(waitMs) + Math.min(LONG_POLL_GRACE_MS, fallbackMs)
    }
  }
  return fallbackMs
}

export interface ClientConfig {
  hub: string
  token: string
  tokenSource?: TokenSource
}

export interface ResolveConfigOptions {
  allowDebugMcpToken?: boolean
}

export function configPath(): string {
  return process.env.SA_CLIENT_CONFIG ?? join(homedir(), '.superagent', 'client.json')
}

export function saveConfig(c: ClientConfig) {
  const path = configPath()
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, JSON.stringify({ hub: c.hub, token: c.token }, null, 2), { mode: 0o600 })
}

export function removeConfig(): boolean {
  const path = configPath()
  if (!existsSync(path)) return false
  rmSync(path, { force: true })
  return true
}

function readSavedConfig(): { path: string; saved: Partial<ClientConfig> } {
  const path = configPath()
  let saved: Partial<ClientConfig> = {}
  if (existsSync(path)) {
    try {
      saved = JSON.parse(readFileSync(path, 'utf8')) as Partial<ClientConfig>
    } catch {
      throw new UsageError(
        `invalid client config at ${path}; run \`superagent login\` or \`superagent init --force\``,
      )
    }
  }
  return { path, saved }
}

// Returns true when --hub, SA_HUB, or a saved login specifies a Hub URL.
export function hasConfiguredHub(flags: { hub?: string }): boolean {
  if (flags.hub?.trim() || process.env.SA_HUB?.trim()) return true
  const { saved } = readSavedConfig()
  return Boolean(saved.hub?.trim())
}

// Flags win over environment, environment over the saved login.
export function resolveConfig(
  flags: { hub?: string; token?: string },
  opts: ResolveConfigOptions = {},
): ClientConfig {
  const { path, saved } = readSavedConfig()
  // Empty values (e.g. `SA_HUB=` left in a shell profile) count as unset.
  const hub = flags.hub || process.env.SA_HUB || saved.hub
  let token: string | undefined
  let tokenSource: TokenSource | undefined
  if (flags.token) {
    token = flags.token
    tokenSource = { kind: 'flag', label: '--token' }
  } else if (process.env.SA_TOKEN) {
    token = process.env.SA_TOKEN
    tokenSource = {
      kind: 'env',
      name: 'SA_TOKEN',
      ...(saved.token ? { overridesSavedLogin: true } : {}),
    }
  } else if (opts.allowDebugMcpToken && process.env.SA_DEBUG_MCP_TOKEN) {
    token = process.env.SA_DEBUG_MCP_TOKEN
    tokenSource = {
      kind: 'env',
      name: 'SA_DEBUG_MCP_TOKEN',
      ...(saved.token ? { overridesSavedLogin: true } : {}),
    }
  } else if (saved.token) {
    token = saved.token
    tokenSource = { kind: 'config', path }
  }
  if (!hub || !token) {
    const hasLocalHub = existsSync(join(homedir(), '.superagent', 'hub.yaml'))
    throw new UsageError(
      hasLocalHub
        ? 'not logged in: run `superagent login --hub <url> --token <token>`'
        : 'not initialized: run `superagent init` (or `superagent login --hub <url> --token <token>`)',
    )
  }
  return { hub: hub.replace(/\/$/, ''), token, tokenSource }
}

export class Client {
  c: ClientConfig
  defaultTimeoutMs: number
  constructor(c: ClientConfig, opts: { defaultTimeoutMs?: number } = {}) {
    this.c = c
    this.defaultTimeoutMs =
      opts.defaultTimeoutMs !== undefined &&
      Number.isFinite(opts.defaultTimeoutMs) &&
      opts.defaultTimeoutMs > 0
        ? Math.floor(opts.defaultTimeoutMs)
        : defaultRequestTimeoutMs()
  }

  async call<T = any>(path: string, body: unknown = {}, opts: CallOptions = {}): Promise<T> {
    const timeoutMs = resolveCallTimeoutMs(body, opts, this.defaultTimeoutMs)
    const timeoutSignal = AbortSignal.timeout(timeoutMs)
    const signal = opts.signal ? AbortSignal.any([opts.signal, timeoutSignal]) : timeoutSignal

    let res: Response
    let text: string
    try {
      res = await fetch(`${this.c.hub}/api/v1/${path}`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', authorization: `Bearer ${this.c.token}` },
        body: JSON.stringify(body),
        signal,
      })
      text = await res.text()
    } catch (e) {
      if (opts.signal?.aborted) {
        throw new RequestAborted('request aborted', { cause: opts.signal.reason ?? e })
      }
      if (timeoutSignal.aborted || (e instanceof Error && e.name === 'TimeoutError')) {
        throw new HubUnreachable(
          `cannot reach the hub at ${this.c.hub} (request timed out after ${timeoutMs}ms)`,
        )
      }
      const cause = (e as Error & { cause?: { code?: string; errors?: { code?: string }[] } }).cause
      const why = cause?.code ?? cause?.errors?.[0]?.code ?? (e as Error).message
      const isLocal = /^https?:\/\/(localhost|127\.0\.0\.1|\[::1\])(?::|\/|$)/i.test(this.c.hub)
      const hint =
        why === 'ECONNREFUSED' && isLocal
          ? " — is the hub running? Start it with 'superagent serve' or 'superagent daemon start'"
          : ''
      throw new HubUnreachable(`cannot reach the hub at ${this.c.hub} (${why})${hint}`)
    }
    let data: any = {}
    if (text) {
      try {
        data = JSON.parse(text)
      } catch {
        const snippet = text.replace(/\s+/g, ' ').trim().slice(0, 120)
        throw new ApiError(
          res.status,
          `HTTP ${res.status} non-JSON response from ${this.c.hub}: ${snippet}`,
          { hub: this.c.hub, path, tokenSource: this.c.tokenSource },
        )
      }
    }
    if (!res.ok) {
      throw new ApiError(res.status, data.error ?? `HTTP ${res.status}`, {
        hub: this.c.hub,
        path,
        tokenSource: this.c.tokenSource,
      })
    }
    return data as T
  }
}
