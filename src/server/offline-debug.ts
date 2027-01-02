// Offline read-only diagnostic client for `superagent doctor --offline`, `superagent debug --offline`,
// and `superagent mcp --offline`. Opens SQLite strictly in read-only mode (`PRAGMA query_only = ON`)
// and never runs schema migrations or writes to disk.
import { existsSync, readFileSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'
import { expandHome } from '../config/path.ts'
import { loadHubConfig, type HubConfig } from '../config/hub.ts'
import { loadRunnerConfigFile, toProfileInfo } from '../config/workers.ts'
import { probeLocalRuntimes } from '../adapters/runner/runtime.ts'
import { discoverEnvProviders } from '../adapters/sessions/shared/models.ts'
import { openInspector } from '../hub/inspect/index.ts'
import {
  appendDoctorRuntimeChecks,
  sanitizeConfigError,
  type DoctorCheck,
  type DoctorView,
} from '../hub/inspect/doctor.ts'
import type { ProfileInfo } from '../protocol/assignment.ts'
import {
  parseDebugArchiveParams,
  parseDebugAssignmentParams,
  parseDebugBundleParams,
  parseDebugJournalParams,
  parseDebugQueuesParams,
  parseDebugStateParams,
  parseDebugTicketParams,
  parseDebugTriggersParams,
} from '../hub/inspect/debug-params.ts'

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

function resolveHome(env: NodeJS.ProcessEnv): string {
  return env.HOME?.trim() || homedir()
}

export function resolveOfflineHubConfigPath(opts: OfflineDebugOptions = {}): string {
  const env = opts.env ?? process.env
  const home = resolveHome(env)
  if (opts.dir?.trim()) {
    return join(expandHome(opts.dir.trim(), home), 'hub.yaml')
  }
  if (env.SA_HUB_CONFIG?.trim()) {
    return expandHome(env.SA_HUB_CONFIG.trim(), home)
  }
  if (opts.db?.trim()) {
    return join(dirname(expandHome(opts.db.trim(), home)), 'hub.yaml')
  }
  return join(expandHome('~/.superagent', home), 'hub.yaml')
}

export function resolveOfflineDbPath(opts: OfflineDebugOptions = {}): string {
  const env = opts.env ?? process.env
  const home = resolveHome(env)
  if (opts.db?.trim()) {
    return expandHome(opts.db.trim(), home)
  }
  if (opts.dir?.trim()) {
    const dir = expandHome(opts.dir.trim(), home)
    const cfgPath = resolveOfflineHubConfigPath(opts)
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
    return expandHome(env.SA_DB.trim(), home)
  }
  const cfgPath = resolveOfflineHubConfigPath(opts)
  if (existsSync(cfgPath)) {
    try {
      const cfg = loadHubConfig(cfgPath, env, { requireFile: true })
      if (cfg.db) return cfg.db
    } catch {
      // Fall back to default hub.db when config cannot be parsed.
    }
  }
  return join(dirname(cfgPath), 'hub.db')
}

function appendDoctorChecks(base: DoctorView, extra: DoctorCheck[]): DoctorView {
  if (extra.length === 0) return base
  const checks = [...base.checks, ...extra]
  const summary = {
    ok: checks.filter((x) => x.severity === 'ok').length,
    warn: checks.filter((x) => x.severity === 'warn').length,
    fail: checks.filter((x) => x.severity === 'fail').length,
  }
  const ok = summary.fail === 0
  return {
    ...base,
    ok,
    code: ok ? 0 : 1,
    summary,
    checks,
  }
}

function hasPiModelsConfigured(env: NodeJS.ProcessEnv): boolean {
  const home = resolveHome(env)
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
  const home = resolveHome(env)
  const explicitDir = opts.dir?.trim() ? expandHome(opts.dir.trim(), home) : undefined
  if (explicitDir) {
    let isDir = false
    try {
      isDir = statSync(explicitDir).isDirectory()
    } catch {
      isDir = false
    }
    if (!isDir) {
      throw new Error(
        `hub directory not found: ${explicitDir} (pass an existing --dir <hub-dir> or run \`superagent init\`)`,
      )
    }
  }
  const dbPath = resolveOfflineDbPath(opts)
  const missingDbError = () =>
    new Error(`database file not found: ${dbPath} (pass --dir <hub-dir> or --db <path>)`)
  const hasExplicitDb = Boolean(opts.db?.trim())
  const dbExists = existsSync(dbPath)
  if (hasExplicitDb && !dbExists) {
    throw missingDbError()
  }
  const hubCfgPath = resolveOfflineHubConfigPath(opts)
  const configDir = dirname(hubCfgPath)
  const inspect = dbExists ? openInspector(dbPath, Date.now, { readOnly: true }) : undefined
  const requireInspector = () => {
    if (!inspect) throw missingDbError()
    return inspect
  }

  return {
    dbPath,
    close: () => inspect?.close(),
    async call(op: string, body: Record<string, unknown> = {}) {
      switch (op) {
        case 'debug/doctor': {
          const base: DoctorView = inspect
            ? inspect.debugDoctor()
            : {
                ok: true,
                code: 0,
                checkedAt: Date.now(),
                summary: { ok: 0, warn: 1, fail: 0 },
                checks: [
                  {
                    id: 'database_file',
                    severity: 'warn',
                    summary: `Database file not found: ${dbPath} (database state checks skipped)`,
                    hint: 'Start the Hub with `superagent serve` (or initialize with `superagent init`) to create hub.db, or pass `--db <path>` / `--dir <hub-dir>`.',
                    details: { dbPath },
                  },
                ],
              }
          let hubCfg: HubConfig | undefined
          let hubConfigError: string | undefined
          const extraChecks: DoctorCheck[] = []
          const shouldLoadHubConfig =
            existsSync(hubCfgPath) || (!opts.dir?.trim() && Boolean(env.SA_HUB_CONFIG?.trim()))
          if (shouldLoadHubConfig) {
            try {
              hubCfg = loadHubConfig(hubCfgPath, env, { requireFile: true })
              extraChecks.push({
                id: 'hub_config',
                severity: 'ok',
                summary: `hub.yaml loaded (${hubCfgPath})`,
                details: { path: hubCfgPath },
              })
            } catch (err) {
              hubCfg = undefined
              hubConfigError = sanitizeConfigError(err)
              extraChecks.push({
                id: 'hub_config',
                severity: 'fail',
                summary: `hub.yaml failed to load: ${hubConfigError}`,
                hint: `Fix ${hubCfgPath} or regenerate it with \`superagent init --force\`.`,
                details: { path: hubCfgPath, error: hubConfigError },
              })
            }
          } else if (explicitDir && !dbExists) {
            const quotedDir = explicitDir.replace(/(["\\$`])/g, '\\$1')
            extraChecks.push({
              id: 'hub_config',
              severity: 'fail',
              summary: `hub.yaml not found in ${explicitDir} (and hub.db is missing)`,
              hint: `Pass an initialized --dir <hub-dir> or run \`superagent init --dir "${quotedDir}"\`.`,
              details: { path: hubCfgPath },
            })
          }
          const withHubConfig = appendDoctorChecks(base, extraChecks)
          const workersPath = hubCfg?.runnerConfig ?? join(configDir, 'workers.yaml')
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
              workersConfigError = sanitizeConfigError(err)
            }
          } else {
            profiles = []
          }
          const runtimes = await probeLocalRuntimes(bins, env)
          const mainSessionChecks = hubConfigError
            ? {}
            : (() => {
                const mainSessionModel = hubCfg?.mainSession?.model ?? null
                const hasProviderCredentials =
                  discoverEnvProviders(env).length > 0 || hasPiModelsConfigured(env)
                const mainSessionConfigured = Boolean(mainSessionModel) && hasProviderCredentials
                return {
                  mainSessionModel,
                  mainSessionConfigured,
                  mainSessionStatus: (mainSessionConfigured ? 'active' : 'degraded') as
                    | 'active'
                    | 'degraded',
                  hasProviderCredentials,
                }
              })()
          return appendDoctorRuntimeChecks(withHubConfig, {
            runtimes,
            ...(profiles !== undefined ? { profiles } : {}),
            ...(workersConfigError ? { workersConfigError } : {}),
            ...mainSessionChecks,
          })
        }
        case 'debug/journal': {
          const parsed = parseDebugJournalParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          return requireInspector().debugJournal(parsed.value)
        }
        case 'debug/triggers': {
          const parsed = parseDebugTriggersParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          return requireInspector().debugTriggers(parsed.value)
        }
        case 'debug/queues': {
          const parsed = parseDebugQueuesParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          return requireInspector().debugQueues(parsed.value)
        }
        case 'debug/ticket': {
          const parsed = parseDebugTicketParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          const view = requireInspector().debugTicket(parsed.value.ticketId, parsed.value.opts)
          if (!view) throw new Error(`no such ticket ${parsed.value.ticketId}`)
          return view
        }
        case 'debug/assignment': {
          const parsed = parseDebugAssignmentParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          const view = requireInspector().debugAssignment(parsed.value.assignmentId)
          if (!view) throw new Error(`no such assignment ${parsed.value.assignmentId}`)
          return view
        }
        case 'debug/archive': {
          const parsed = parseDebugArchiveParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          const res = await requireInspector().debugArchive(
            parsed.value.assignmentId,
            parsed.value.opts,
          )
          if (!res.ok) throw new Error(res.error)
          return res
        }
        case 'debug/state': {
          const parsed = parseDebugStateParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          return requireInspector().debugState(parsed.value)
        }
        case 'debug/bundle': {
          const parsed = parseDebugBundleParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          return await requireInspector().debugBundle(parsed.value)
        }
        default:
          throw new Error(`offline debug mode does not support operation "${op}"`)
      }
    },
  }
}
