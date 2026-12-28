// hub.yaml (written by `superagent init`): how this Hub runs. Environment variables override it, so the
// pre-init SA_* setup keeps working.
import { randomBytes } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { parse, stringify } from 'yaml'
import { expandHome } from './path.ts'
import { DEFAULT_TIMING, type ThinkingLevel, type Timing } from './defaults.ts'
import { parseThinkingLevel } from '../protocol/assignment.ts'
import { validateCronJob, type CronJob } from './cron.ts'

export interface HubConfig {
  configPath?: string
  port: number
  publicUrl: string
  db: string
  admin: { login: string; tokenSha256?: string }
  allowlist: string[]
  // The in-process Runner's config file (workers.yaml). Without it, SA_CLAUDE_* env vars.
  runnerConfig?: string
  // roles.yaml (§8.3): role templates for the role layer.
  roles?: string
  // projects.yaml: local directories or remote git repos with optional ownerRole.
  projects?: string
  // hooks.yaml: global and project-scoped deterministic lifecycle hooks.
  hooks?: string
  settings?: string
  // rules.yaml (§6.2): Policy rules for work nobody asked for in person.
  rules?: string
  cron?: CronJob[]
  timing?: Partial<Timing>
  github?: { token: string; webhookSecret: string; botLogin: string; repos: string[] }
  // §16.4: a real main session (pi-durable). Without it, ExplicitAcceptSession accepts
  // every explicit candidate — the previous behavior.
  mainSession?: {
    model: string
    thinkingLevel?: ThinkingLevel
    agentDir?: string
    dir?: string
    compactionWatermark?: number
  }
}

interface HubYaml {
  port?: number
  public_url?: string
  db?: string
  admin?: { login?: string; token_sha256?: string }
  allowlist?: string[]
  runner_config?: string
  roles?: string
  projects?: string
  hooks?: string
  settings?: string
  rules?: string
  cron?: CronJob[]
  // Timing fields in snake_case with an _ms suffix, e.g. retry_base_ms.
  timing?: Record<string, unknown>
  github?: { token?: string; webhook_secret?: string; bot_login?: string; repos?: string[] }
  main_session?: {
    model?: string
    thinking_level?: string
    agent_dir?: string
    dir?: string
    compaction_watermark?: number
  }
}

// Keys of the remote-Node era, with what to do instead.
const REMOVED: Record<string, string> = {
  mode: 'was removed in v0.6: the Hub always runs work on this machine; delete it',
  bootstrap_node: 'was removed in v0.6 with remote Nodes; delete it',
  skills: 'is not supported on a single node yet; delete it',
}

const VALID_HUB_KEYS = new Set([
  'port',
  'public_url',
  'db',
  'admin',
  'allowlist',
  'runner_config',
  'roles',
  'projects',
  'hooks',
  'settings',
  'rules',
  'cron',
  'timing',
  'github',
  'main_session',
])

const KEY_SUGGESTIONS: Record<string, string> = {
  roles_config: 'roles',
  projects_config: 'projects',
  hooks_config: 'hooks',
  workers: 'runner_config',
  workers_config: 'runner_config',
  runner: 'runner_config',
  capabilities: 'settings',
  capabilites: 'settings',
  rules_config: 'rules',
}

export function loadHubConfig(
  path: string | undefined,
  env: NodeJS.ProcessEnv = process.env,
  opts: { requireFile?: boolean } = {},
): HubConfig {
  if ((opts.requireFile || env.SA_HUB_CONFIG) && path && !existsSync(path) && !env.SA_ADMIN) {
    throw new Error(`${path} not found — run \`superagent init\` first`)
  }
  if (env.SA_HUB_CONFIG && path === env.SA_HUB_CONFIG && !existsSync(path)) {
    throw new Error(`SA_HUB_CONFIG file not found: ${path}`)
  }
  const file = path && existsSync(path) ? path : undefined
  const y: HubYaml = file ? ((parse(readFileSync(file, 'utf8')) as HubYaml) ?? {}) : {}
  // v0.6 is single-node: settings for remote Nodes or the Node skill registry would be
  // silently ignored, so a hub.yaml that still has them is refused.
  const removed = Object.keys(REMOVED).filter((key) => key in y)
  if (removed.length)
    throw new Error(`hub.yaml: ${removed.map((k) => `${k} ${REMOVED[k]}`).join('; ')}`)
  if (env.SA_EXECUTOR === 'remote')
    throw new Error(
      'SA_EXECUTOR=remote: remote Nodes were removed in v0.6; the Hub always runs work locally',
    )
  if (env.SA_SKILLS) throw new Error('SA_SKILLS: skills.yaml is not supported on a single node yet')
  const unknownKeys = Object.keys(y).filter((key) => !VALID_HUB_KEYS.has(key))
  if (unknownKeys.length) {
    const details = unknownKeys.map((k) =>
      KEY_SUGGESTIONS[k] ? `${k} (did you mean '${KEY_SUGGESTIONS[k]}'?)` : k,
    )
    throw new Error(`hub.yaml: unknown key(s): ${details.join(', ')}`)
  }
  // Relative paths in hub.yaml are relative to the file; in env vars, to the working directory.
  const relYaml = (p: string | undefined) =>
    p === undefined
      ? undefined
      : file
        ? resolve(dirname(file), expandHome(p))
        : resolve(expandHome(p))
  const relEnv = (p: string | undefined) => (p === undefined ? undefined : resolve(expandHome(p)))
  const pickPath = (envVal: string | undefined, yamlVal: string | undefined) =>
    envVal !== undefined && envVal !== '' ? relEnv(envVal) : relYaml(yamlVal)
  const list = (s: string | undefined) =>
    (s ?? '')
      .split(',')
      .map((x) => x.trim())
      .filter(Boolean)

  const rawPort = env.PORT ?? y.port ?? 8787
  const port = Number(rawPort)
  if (!Number.isInteger(port) || port < 1 || port > 65535)
    throw new Error(`hub.yaml: invalid port ${String(rawPort)} (must be 1-65535)`)
  const admin = env.SA_ADMIN ?? y.admin?.login
  if (!admin) throw new Error(`no admin: run \`superagent init\`, or set SA_ADMIN`)
  const githubToken = env.SA_GITHUB_TOKEN ?? env.GITHUB_TOKEN ?? y.github?.token
  const webhookSecret = env.SA_WEBHOOK_SECRET ?? y.github?.webhook_secret
  if (Boolean(githubToken) !== Boolean(webhookSecret)) {
    throw new Error(
      'github config is incomplete: both token (SA_GITHUB_TOKEN / github.token) and webhook_secret (SA_WEBHOOK_SECRET / github.webhook_secret) are required',
    )
  }
  const keepTokenHash = !!y.admin?.token_sha256 && (!env.SA_ADMIN || env.SA_ADMIN === y.admin.login)
  return {
    ...(path ? { configPath: resolve(expandHome(path)) } : {}),
    port,
    publicUrl: env.SA_PUBLIC_URL ?? y.public_url ?? `http://localhost:${port}`,
    db: pickPath(env.SA_DB, y.db ?? '~/.superagent/hub.db')!,
    admin: { login: admin, ...(keepTokenHash ? { tokenSha256: y.admin!.token_sha256 } : {}) },
    allowlist: [...(y.allowlist ?? []), ...list(env.SA_ALLOWLIST)],
    runnerConfig: pickPath(env.SA_RUNNER_CONFIG, y.runner_config),
    roles: pickPath(env.SA_ROLES, y.roles),
    projects: pickPath(env.SA_PROJECTS, y.projects),
    hooks: pickPath(env.SA_HOOKS, y.hooks),
    settings: pickPath(env.SA_SETTINGS, y.settings),
    rules: pickPath(env.SA_RULES, y.rules),
    ...(y.cron ? { cron: parseCron(y.cron) } : {}),
    ...(y.timing ? { timing: parseTiming(y.timing) } : {}),
    ...(githubToken && webhookSecret
      ? {
          github: {
            token: githubToken,
            webhookSecret,
            botLogin: env.SA_BOT_LOGIN ?? y.github?.bot_login ?? 'superagent',
            repos: env.SA_REPOS ? list(env.SA_REPOS) : (y.github?.repos ?? []),
          },
        }
      : {}),
    ...(() => {
      const thinkingLevel = parseThinkingLevel(
        y.main_session?.thinking_level,
        'hub.yaml: main_session.thinking_level',
      )
      const rawWatermark = y.main_session?.compaction_watermark
      let compactionWatermark: number | undefined
      if (rawWatermark !== undefined) {
        if (
          typeof rawWatermark !== 'number' ||
          !Number.isFinite(rawWatermark) ||
          rawWatermark < 0.4 ||
          rawWatermark > 0.95
        ) {
          throw new Error(
            'hub.yaml: main_session.compaction_watermark must be a number between 0.4 and 0.95',
          )
        }
        compactionWatermark = rawWatermark
      }
      return (env.SA_MAIN_SESSION ?? y.main_session?.model)
        ? {
            mainSession: {
              model: env.SA_MAIN_SESSION ?? y.main_session!.model!,
              ...(thinkingLevel ? { thinkingLevel } : {}),
              ...(compactionWatermark !== undefined ? { compactionWatermark } : {}),
              ...(y.main_session?.agent_dir || env.SA_PI_AGENT_DIR
                ? { agentDir: pickPath(env.SA_PI_AGENT_DIR, y.main_session?.agent_dir) }
                : {}),
              ...(y.main_session?.dir || env.SA_MAIN_SESSION_DIR
                ? { dir: pickPath(env.SA_MAIN_SESSION_DIR, y.main_session?.dir) }
                : {}),
            },
          }
        : {}
    })(),
  }
}

function writeFileAtomic(filePath: string, content: string): void {
  mkdirSync(dirname(filePath), { recursive: true })
  const tmpPath = `${filePath}.tmp.${process.pid}.${randomBytes(6).toString('hex')}`
  try {
    writeFileSync(tmpPath, content)
    renameSync(tmpPath, filePath)
  } catch (err) {
    try {
      unlinkSync(tmpPath)
    } catch {
      // Ignore cleanup errors.
    }
    throw err
  }
}

export interface HubConfigFileSnapshot {
  existed: boolean
  content: string | null
}

export function snapshotHubConfigFile(rawPath: string): HubConfigFileSnapshot {
  const path = resolve(expandHome(rawPath))
  const existed = existsSync(path)
  return {
    existed,
    content: existed ? readFileSync(path, 'utf8') : null,
  }
}

export function restoreHubConfigFile(rawPath: string, snapshot: HubConfigFileSnapshot): void {
  const path = resolve(expandHome(rawPath))
  if (snapshot.existed && snapshot.content !== null) {
    writeFileAtomic(path, snapshot.content)
  } else if (!snapshot.existed && existsSync(path)) {
    try {
      unlinkSync(path)
    } catch {
      // Best-effort rollback.
    }
  }
}

export function saveMainSessionModel(
  rawPath: string,
  model: { provider: string; modelId: string; thinkingLevel?: ThinkingLevel },
): void {
  const path = resolve(expandHome(rawPath))
  mkdirSync(dirname(path), { recursive: true })
  const existing = existsSync(path)
    ? ((parse(readFileSync(path, 'utf8')) ?? {}) as Record<string, unknown>)
    : {}
  const prevMain =
    existing.main_session &&
    typeof existing.main_session === 'object' &&
    !Array.isArray(existing.main_session)
      ? { ...(existing.main_session as Record<string, unknown>) }
      : {}
  if (model.thinkingLevel) {
    prevMain.thinking_level = model.thinkingLevel
  } else {
    delete prevMain.thinking_level
  }
  const doc: Record<string, unknown> = {
    ...existing,
    main_session: {
      ...prevMain,
      model: `${model.provider}/${model.modelId}`,
    },
  }
  writeFileAtomic(path, stringify(doc))
}

export function saveAutoArchiveDays(rawPath: string, days: number): void {
  const path = resolve(expandHome(rawPath))
  mkdirSync(dirname(path), { recursive: true })
  const existing = existsSync(path)
    ? ((parse(readFileSync(path, 'utf8')) ?? {}) as Record<string, unknown>)
    : {}
  const prevTiming =
    existing.timing && typeof existing.timing === 'object' && !Array.isArray(existing.timing)
      ? { ...(existing.timing as Record<string, unknown>) }
      : {}
  delete prevTiming.auto_archive_after_ms
  prevTiming.auto_archive_days = days
  const doc: Record<string, unknown> = {
    ...existing,
    timing: prevTiming,
  }
  writeFileSync(path, stringify(doc))
}

function parseTiming(y: Record<string, unknown>): Partial<Timing> {
  const out: Partial<Timing> = {}
  for (const [key, value] of Object.entries(y)) {
    if (key === 'auto_archive_days') {
      if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
        throw new Error('hub.yaml: timing.auto_archive_days must be a non-negative number of days')
      }
      out.autoArchiveAfterMs = Math.round(value * 24 * 60 * 60_000)
      continue
    }
    if (key === 'max_retries') {
      if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
        throw new Error('hub.yaml: timing.max_retries must be a non-negative integer')
      }
      out.maxRetries = value
      continue
    }
    if (key === 'relay_rate_limit_max') {
      if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
        throw new Error('hub.yaml: timing.relay_rate_limit_max must be a non-negative integer')
      }
      out.relayRateLimitMax = value
      continue
    }
    if (key === 'max_concurrent_workers') {
      if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
        throw new Error('hub.yaml: timing.max_concurrent_workers must be a non-negative integer')
      }
      out.maxConcurrentWorkers = value
      continue
    }
    if (key === 'stall_repeat_error_count') {
      if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
        throw new Error('hub.yaml: timing.stall_repeat_error_count must be a non-negative integer')
      }
      out.stallRepeatErrorCount = value
      continue
    }
    if (key === 'effect_concurrency') {
      if (typeof value !== 'number' || !Number.isInteger(value) || value < 1) {
        throw new Error('hub.yaml: timing.effect_concurrency must be a positive integer')
      }
      out.effectConcurrency = value
      continue
    }
    if (key === 'watch_concurrency') {
      if (typeof value !== 'number' || !Number.isInteger(value) || value < 1) {
        throw new Error('hub.yaml: timing.watch_concurrency must be a positive integer')
      }
      out.watchConcurrency = value
      continue
    }
    if (key === 'outbox_concurrency') {
      if (typeof value !== 'number' || !Number.isInteger(value) || value < 1) {
        throw new Error('hub.yaml: timing.outbox_concurrency must be a positive integer')
      }
      out.outboxConcurrency = value
      continue
    }
    const field = key
      .replace(/_ms$/, 'Ms')
      .replace(/_([a-z])/g, (_, c: string) => c.toUpperCase()) as keyof Timing
    if (!key.endsWith('_ms') || !(field in DEFAULT_TIMING))
      throw new Error(`hub.yaml: unknown timing.${key}`)
    if (
      field === 'autoArchiveAfterMs' ||
      field === 'relayBatchWindowMs' ||
      field === 'relayRateLimitWindowMs' ||
      field === 'relayMaxDeferMs' ||
      field === 'backstopIntervalMs' ||
      field === 'memoryConsolidationIdleMs' ||
      field === 'memoryShortStaleMs'
    ) {
      if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
        throw new Error(`hub.yaml: timing.${key} must be a non-negative number of milliseconds`)
      }
      out[field] = value
      continue
    }
    if (typeof value !== 'number' || !(value > 0))
      throw new Error(`hub.yaml: timing.${key} must be a positive number of milliseconds`)
    out[field] = value
  }
  return out
}

function parseCron(jobs: unknown): CronJob[] {
  if (!Array.isArray(jobs)) throw new Error('hub.yaml: cron must be a list')
  return jobs.map((raw) => {
    const r = (raw ?? {}) as Record<string, unknown>
    return validateCronJob(
      {
        job: typeof r.job === 'string' ? r.job : String(r.job ?? ''),
        ...(r.enabled !== undefined ? { enabled: r.enabled as boolean } : {}),
        ...(r.prompt !== undefined ? { prompt: r.prompt as string } : {}),
        ...(r.role !== undefined ? { role: r.role as string } : {}),
        ...(r.project !== undefined ? { project: r.project as string } : {}),
        ...((r.ticketMode ?? r.ticket_mode) !== undefined
          ? { ticketMode: (r.ticketMode ?? r.ticket_mode) as CronJob['ticketMode'] }
          : {}),
        ...(r.at !== undefined ? { at: r.at as string[] } : {}),
        ...((r.every_ms ?? r.everyMs) !== undefined
          ? { every_ms: (r.every_ms ?? r.everyMs) as number }
          : {}),
        ...(r.weekdays !== undefined ? { weekdays: r.weekdays as number[] } : {}),
        ...(r.timezone !== undefined ? { timezone: r.timezone as string } : {}),
        ...(r.cron !== undefined ? { cron: r.cron as string } : {}),
      },
      'hub.yaml: cron',
    )
  })
}
