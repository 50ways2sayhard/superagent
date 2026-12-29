// Offline read-only diagnostic client for `superagent doctor --offline`, `superagent debug --offline`,
// and `superagent mcp --offline`. Opens SQLite strictly in read-only mode (`PRAGMA query_only = ON`)
// and never runs schema migrations or writes to disk.
import { existsSync, readFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'
import { expandHome } from '../config/path.ts'
import { loadHubConfig, type HubConfig } from '../config/hub.ts'
import { loadRunnerConfigFile, toProfileInfo } from '../config/workers.ts'
import { probeLocalRuntimes } from '../adapters/runner/runtime.ts'
import { discoverEnvProviders } from '../adapters/sessions/shared/models.ts'
import { openInspector } from '../hub/inspect/index.ts'
import { appendDoctorRuntimeChecks } from '../hub/inspect/doctor.ts'
import type { ProfileInfo } from '../protocol/assignment.ts'
import {
  DEBUG_ARCHIVE_FILES,
  DEBUG_STATE_SECTIONS,
  type DebugArchiveFileName,
  type DebugStateSection,
} from '../hub/inspect/debug.ts'

export interface OfflineDebugOptions {
  dir?: string
  db?: string
  env?: NodeJS.ProcessEnv
}

export interface OfflineDebugClient {
  dbPath: string
  call(op: string, body?: Record<string, unknown>): Promise<any>
  close(): void
}

function parseOptionalInt(raw: unknown): number | undefined {
  if (raw === undefined || raw === null || raw === '') return undefined
  const n = Number(raw)
  return Number.isFinite(n) ? Math.floor(n) : undefined
}

function requireNonEmpty(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined
  const t = raw.trim()
  return t || undefined
}

export function resolveOfflineDbPath(opts: OfflineDebugOptions = {}): string {
  const env = opts.env ?? process.env
  if (opts.db?.trim()) {
    return expandHome(opts.db.trim())
  }
  if (opts.dir?.trim()) {
    const dir = expandHome(opts.dir.trim())
    const cfgPath = join(dir, 'hub.yaml')
    if (existsSync(cfgPath)) {
      try {
        const cfg = loadHubConfig(cfgPath, env, { requireFile: true })
        if (cfg.db) return cfg.db
      } catch {
        // Fall back to `<dir>/hub.db` if hub.yaml is broken (a common reason to run offline debug!).
      }
    }
    return join(dir, 'hub.db')
  }
  if (env.SA_DB?.trim()) {
    return expandHome(env.SA_DB.trim())
  }
  const defaultDir = expandHome('~/.superagent')
  const cfgPath = env.SA_HUB_CONFIG ? expandHome(env.SA_HUB_CONFIG) : join(defaultDir, 'hub.yaml')
  if (existsSync(cfgPath)) {
    try {
      const cfg = loadHubConfig(cfgPath, env, { requireFile: true })
      if (cfg.db) return cfg.db
    } catch {
      // Fall back to default hub.db when config cannot be parsed.
    }
  }
  return join(defaultDir, 'hub.db')
}

function hasPiModelsConfigured(env: NodeJS.ProcessEnv): boolean {
  const home = env.HOME?.trim() || homedir()
  const rawAgentDir = env.SA_PI_AGENT_DIR?.trim()
  const agentDir = rawAgentDir
    ? rawAgentDir === '~'
      ? home
      : rawAgentDir.startsWith('~/') || rawAgentDir.startsWith('~\\')
        ? join(home, rawAgentDir.slice(2))
        : rawAgentDir
    : join(home, '.pi', 'agent')
  const modelsPath = join(agentDir, 'models.json')
  if (!existsSync(modelsPath)) return false
  try {
    const parsed = JSON.parse(readFileSync(modelsPath, 'utf8')) as {
      providers?: Record<string, { baseUrl?: string }>
    }
    return Object.values(parsed.providers ?? {}).some((cfg) => Boolean(cfg?.baseUrl))
  } catch {
    return false
  }
}

export function createOfflineDebugClient(opts: OfflineDebugOptions = {}): OfflineDebugClient {
  const env = opts.env ?? process.env
  const dbPath = resolveOfflineDbPath(opts)
  if (!existsSync(dbPath)) {
    throw new Error(`database file not found: ${dbPath} (pass --dir <hub-dir> or --db <path>)`)
  }
  const hubDir = opts.dir?.trim() ? expandHome(opts.dir.trim()) : dirname(dbPath)
  const inspect = openInspector(dbPath, Date.now, { readOnly: true })

  return {
    dbPath,
    close: () => inspect.close(),
    async call(op: string, body: Record<string, unknown> = {}) {
      switch (op) {
        case 'debug/doctor': {
          const base = inspect.debugDoctor()
          let hubCfg: HubConfig | undefined
          const hubCfgPath = join(hubDir, 'hub.yaml')
          if (existsSync(hubCfgPath)) {
            try {
              hubCfg = loadHubConfig(hubCfgPath, env, { requireFile: true })
            } catch {
              hubCfg = undefined
            }
          }
          const workersPath = hubCfg?.runnerConfig ?? join(hubDir, 'workers.yaml')
          let profiles: ProfileInfo[] | undefined
          let workersConfigError: string | undefined
          const bins: Partial<Record<'claude_code' | 'codex' | 'pi', string>> = {}
          if (existsSync(workersPath)) {
            try {
              const loaded = loadRunnerConfigFile(workersPath, { allowEmpty: true })
              profiles = loaded.profiles.map(toProfileInfo)
              for (const p of profiles) {
                if (!p.bin?.trim()) continue
                if (p.agent === 'claude_code' && !bins.claude_code) bins.claude_code = p.bin.trim()
                else if (p.agent === 'codex' && !bins.codex) bins.codex = p.bin.trim()
                else if (p.agent === 'pi' && !bins.pi) bins.pi = p.bin.trim()
              }
            } catch (err) {
              workersConfigError = err instanceof Error ? err.message : String(err)
            }
          } else {
            profiles = []
          }
          const runtimes = await probeLocalRuntimes(bins, env)
          const mainSessionModel = hubCfg?.mainSession?.model ?? null
          const hasProviderCredentials =
            discoverEnvProviders(env).length > 0 || hasPiModelsConfigured(env)
          const mainSessionConfigured = Boolean(mainSessionModel) && hasProviderCredentials
          return appendDoctorRuntimeChecks(base, {
            runtimes,
            ...(profiles !== undefined ? { profiles } : {}),
            ...(workersConfigError ? { workersConfigError } : {}),
            mainSessionModel,
            mainSessionConfigured,
            mainSessionStatus: mainSessionConfigured ? 'active' : 'degraded',
            hasProviderCredentials,
          })
        }
        case 'debug/journal':
          return inspect.debugJournal({
            ...(requireNonEmpty(body.kind) ? { kind: requireNonEmpty(body.kind) } : {}),
            ...(requireNonEmpty(body.kindPrefix)
              ? { kindPrefix: requireNonEmpty(body.kindPrefix) }
              : {}),
            ...(requireNonEmpty(body.ticketId) ? { ticketId: requireNonEmpty(body.ticketId) } : {}),
            ...(requireNonEmpty(body.triggerId)
              ? { triggerId: requireNonEmpty(body.triggerId) }
              : {}),
            ...(requireNonEmpty(body.assignmentId)
              ? { assignmentId: requireNonEmpty(body.assignmentId) }
              : {}),
            ...(parseOptionalInt(body.sinceMs ?? body.since) !== undefined
              ? { sinceMs: parseOptionalInt(body.sinceMs ?? body.since) }
              : {}),
            ...(parseOptionalInt(body.untilMs ?? body.until) !== undefined
              ? { untilMs: parseOptionalInt(body.untilMs ?? body.until) }
              : {}),
            ...(parseOptionalInt(body.afterSeq ?? body.after) !== undefined
              ? { afterSeq: parseOptionalInt(body.afterSeq ?? body.after) }
              : {}),
            ...(parseOptionalInt(body.limit) !== undefined
              ? { limit: parseOptionalInt(body.limit) }
              : {}),
          })
        case 'debug/triggers':
          return inspect.debugTriggers({
            ...(requireNonEmpty(body.disposition)
              ? { disposition: requireNonEmpty(body.disposition) }
              : {}),
            ...(requireNonEmpty(body.source) ? { source: requireNonEmpty(body.source) } : {}),
            ...(requireNonEmpty(body.threadId) ? { threadId: requireNonEmpty(body.threadId) } : {}),
            ...(parseOptionalInt(body.sinceMs ?? body.since) !== undefined
              ? { sinceMs: parseOptionalInt(body.sinceMs ?? body.since) }
              : {}),
            ...(parseOptionalInt(body.untilMs ?? body.until) !== undefined
              ? { untilMs: parseOptionalInt(body.untilMs ?? body.until) }
              : {}),
            ...(parseOptionalInt(body.limit) !== undefined
              ? { limit: parseOptionalInt(body.limit) }
              : {}),
          })
        case 'debug/queues': {
          const queue = (requireNonEmpty(body.queue) ?? 'all') as 'effect' | 'outbox' | 'all'
          const state = (requireNonEmpty(body.state) ?? 'all') as
            | 'pending'
            | 'retrying'
            | 'dead'
            | 'all'
          if (queue !== 'effect' && queue !== 'outbox' && queue !== 'all') {
            throw new Error('queue must be one of: effect, outbox, all')
          }
          if (state !== 'pending' && state !== 'retrying' && state !== 'dead' && state !== 'all') {
            throw new Error('state must be one of: pending, retrying, dead, all')
          }
          return inspect.debugQueues({
            queue,
            state,
            ...(requireNonEmpty(body.kind) ? { kind: requireNonEmpty(body.kind) } : {}),
            ...(requireNonEmpty(body.ticketId) ? { ticketId: requireNonEmpty(body.ticketId) } : {}),
            ...(parseOptionalInt(body.limit) !== undefined
              ? { limit: parseOptionalInt(body.limit) }
              : {}),
          })
        }
        case 'debug/ticket': {
          const ticketId = requireNonEmpty(body.ticketId ?? body.id)
          if (!ticketId) throw new Error('ticketId is required')
          const view = inspect.debugTicket(ticketId, {
            ...(parseOptionalInt(body.activityLimit) !== undefined
              ? { activityLimit: parseOptionalInt(body.activityLimit) }
              : {}),
            ...(parseOptionalInt(body.reportLimit) !== undefined
              ? { reportLimit: parseOptionalInt(body.reportLimit) }
              : {}),
            ...(parseOptionalInt(body.inputLimit) !== undefined
              ? { inputLimit: parseOptionalInt(body.inputLimit) }
              : {}),
          })
          if (!view) throw new Error(`no such ticket ${ticketId}`)
          return view
        }
        case 'debug/assignment': {
          const assignmentId = requireNonEmpty(body.assignmentId ?? body.id)
          if (!assignmentId) throw new Error('assignmentId is required')
          const view = inspect.debugAssignment(assignmentId)
          if (!view) throw new Error(`no such assignment ${assignmentId}`)
          return view
        }
        case 'debug/archive': {
          const assignmentId = requireNonEmpty(body.assignmentId ?? body.id)
          if (!assignmentId) throw new Error('assignmentId is required')
          const file = (requireNonEmpty(body.file) ?? 'stderr.log') as DebugArchiveFileName
          if (!DEBUG_ARCHIVE_FILES.includes(file)) {
            throw new Error(`file must be one of: ${DEBUG_ARCHIVE_FILES.join(', ')}`)
          }
          const res = await inspect.debugArchive(assignmentId, {
            file,
            ...(parseOptionalInt(body.tailLines ?? body.tail) !== undefined
              ? { tailLines: parseOptionalInt(body.tailLines ?? body.tail) }
              : {}),
            ...(parseOptionalInt(body.offset) !== undefined
              ? { offset: parseOptionalInt(body.offset) }
              : {}),
            ...(parseOptionalInt(body.limitBytes) !== undefined
              ? { limitBytes: parseOptionalInt(body.limitBytes) }
              : {}),
          })
          if (!res.ok) throw new Error(res.error)
          return res
        }
        case 'debug/state': {
          const section = requireNonEmpty(body.section) as DebugStateSection | undefined
          if (!section || !DEBUG_STATE_SECTIONS.includes(section)) {
            throw new Error(`section must be one of: ${DEBUG_STATE_SECTIONS.join(', ')}`)
          }
          return inspect.debugState({
            section,
            ...(requireNonEmpty(body.status) ? { status: requireNonEmpty(body.status) } : {}),
            ...(parseOptionalInt(body.limit) !== undefined
              ? { limit: parseOptionalInt(body.limit) }
              : {}),
          })
        }
        case 'debug/bundle': {
          const rawScope = requireNonEmpty(body.scope)
          const ref = requireNonEmpty(body.ref ?? body.ticketId)
          const scope = (rawScope ?? (ref ? 'ticket' : 'hub')) as 'hub' | 'ticket' | 'plan'
          const format = (requireNonEmpty(body.format) ?? 'json') as 'json' | 'markdown'
          if (scope !== 'hub' && scope !== 'ticket' && scope !== 'plan') {
            throw new Error('scope must be one of: hub, ticket, plan')
          }
          if (format !== 'json' && format !== 'markdown') {
            throw new Error('format must be one of: json, markdown')
          }
          return await inspect.debugBundle({
            scope,
            ...(ref ? { ref } : {}),
            ...(parseOptionalInt(body.sinceMs ?? body.since) !== undefined
              ? { sinceMs: parseOptionalInt(body.sinceMs ?? body.since) }
              : {}),
            format,
          })
        }
        default:
          throw new Error(`offline debug mode does not support operation "${op}"`)
      }
    },
  }
}
