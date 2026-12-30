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
        case 'debug/journal': {
          const parsed = parseDebugJournalParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          return inspect.debugJournal(parsed.value)
        }
        case 'debug/triggers': {
          const parsed = parseDebugTriggersParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          return inspect.debugTriggers(parsed.value)
        }
        case 'debug/queues': {
          const parsed = parseDebugQueuesParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          return inspect.debugQueues(parsed.value)
        }
        case 'debug/ticket': {
          const parsed = parseDebugTicketParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          const view = inspect.debugTicket(parsed.value.ticketId, parsed.value.opts)
          if (!view) throw new Error(`no such ticket ${parsed.value.ticketId}`)
          return view
        }
        case 'debug/assignment': {
          const parsed = parseDebugAssignmentParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          const view = inspect.debugAssignment(parsed.value.assignmentId)
          if (!view) throw new Error(`no such assignment ${parsed.value.assignmentId}`)
          return view
        }
        case 'debug/archive': {
          const parsed = parseDebugArchiveParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          const res = await inspect.debugArchive(parsed.value.assignmentId, parsed.value.opts)
          if (!res.ok) throw new Error(res.error)
          return res
        }
        case 'debug/state': {
          const parsed = parseDebugStateParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          return inspect.debugState(parsed.value)
        }
        case 'debug/bundle': {
          const parsed = parseDebugBundleParams(body)
          if (!parsed.ok) throw new Error(parsed.error)
          return await inspect.debugBundle(parsed.value)
        }
        default:
          throw new Error(`offline debug mode does not support operation "${op}"`)
      }
    },
  }
}
