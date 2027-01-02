// `superagent init`: set up this machine in one go (non-interactive; flags override defaults).
//   <dir>/hub.yaml      how the Hub runs; holds only the hash of the admin token
//   <dir>/workers.yaml  the agent CLIs found on this machine, as profiles
//   client.json         the admin token, so `superagent` is already logged in
import { execFileSync } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import {
  accessSync,
  constants,
  copyFileSync,
  existsSync,
  mkdirSync,
  readFileSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { homedir, userInfo } from 'node:os'
import { basename, delimiter, join, resolve } from 'node:path'
import { parse, stringify } from 'yaml'
import { tokenHash } from '../../../src/protocol/auth.ts'
import type {
  ProfileInfo,
  RuntimeAuthStatus,
  RuntimeProbeResult,
} from '../../../src/protocol/assignment.ts'
import type { MainSessionStatus } from '../../../src/protocol/health.ts'
import { adapterFor, expandHome } from '../../../src/adapters/runner/runtime.ts'
import { discoverEnvProviders } from '../../../src/adapters/sessions/shared/models.ts'
import { loadProjects, saveProjects } from '../../../src/config/hub-files.ts'
import { UsageError, configPath, saveConfig } from '../client.ts'
import {
  isManagedHubPid,
  pidAlive,
  probeHealth,
  readPid,
  startDaemon,
  stopManaged,
  type StartResult,
} from './daemon.ts'
import { print } from '../format.ts'
import type { Opts } from '../options.ts'

const AGENTS = [
  {
    bin: 'claude',
    profile: {
      id: 'claude',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write', 'network:git'],
      permissionMode: 'acceptEdits' as const,
    },
  },
  {
    bin: 'codex',
    profile: {
      id: 'codex',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write', 'network:git'],
      sandboxPolicy: 'workspace-write' as const,
    },
  },
] as const

export interface PiDiscovery {
  provider: string
  model: string
  kind: 'local' | 'approved_saas' | 'private'
}

export interface DetectedAgent {
  profile: ProfileInfo
  version: string
  authStatus?: RuntimeAuthStatus
  authDetail?: string
}

export interface FailedAgentProbe {
  bin: string
  reason: string
}

export interface AgentProbeResult {
  found: DetectedAgent[]
  failedProbes: FailedAgentProbe[]
  piCfg?: PiDiscovery
}

function expandHomeWithEnv(p: string, env: Record<string, string | undefined>): string {
  const home = env.HOME?.trim() || homedir()
  if (p === '~') return home
  if (p.startsWith('~/') || p.startsWith('~\\')) return join(home, p.slice(2))
  return p
}

export function discoverPiDefault(
  env: Record<string, string | undefined> = process.env,
): PiDiscovery | undefined {
  const agentDir = env.SA_PI_AGENT_DIR?.trim()
    ? expandHomeWithEnv(env.SA_PI_AGENT_DIR.trim(), env)
    : join(env.HOME?.trim() || homedir(), '.pi', 'agent')
  const modelsPath = join(agentDir, 'models.json')
  if (!existsSync(modelsPath)) return undefined
  try {
    const modelsJson = JSON.parse(readFileSync(modelsPath, 'utf8')) as {
      providers?: Record<string, { baseUrl?: string; models?: { id?: string }[] }>
    }
    const settingsPath = join(agentDir, 'settings.json')
    const settings = existsSync(settingsPath)
      ? (JSON.parse(readFileSync(settingsPath, 'utf8')) as {
          defaultProvider?: string
          defaultModel?: string
        })
      : {}
    const providers = Object.entries(modelsJson.providers ?? {}).filter(([, cfg]) => !!cfg?.baseUrl)
    if (providers.length === 0) return undefined
    const chosen =
      (settings.defaultProvider && providers.find(([id]) => id === settings.defaultProvider)) ||
      providers[0]
    const [providerId, providerCfg] = chosen
    const modelId = settings.defaultModel || providerCfg.models?.[0]?.id
    if (!modelId) return undefined
    const isLocal = /^https?:\/\/(localhost|127\.0\.0\.1|\[::1\])(?::|\/|$)/i.test(
      providerCfg.baseUrl ?? '',
    )
    const kind: PiDiscovery['kind'] = isLocal
      ? 'local'
      : ['anthropic', 'openai', 'deepseek', 'google'].includes(providerId)
        ? 'approved_saas'
        : 'private'
    return { provider: providerId, model: modelId, kind }
  } catch {
    return undefined
  }
}

export function detectedAgentFromRuntimeProbe(
  probe: RuntimeProbeResult,
): DetectedAgent | undefined {
  if (!probe.available) return undefined
  const template = AGENTS.find((a) => a.profile.agent === probe.agent)
  if (!template) return undefined
  return {
    profile: {
      id: template.profile.id,
      agent: template.profile.agent,
      provider: { ...template.profile.provider },
      satisfies: [...template.profile.satisfies],
      capabilities: [...template.profile.capabilities],
      ...('permissionMode' in template.profile
        ? { permissionMode: template.profile.permissionMode }
        : {}),
      ...('sandboxPolicy' in template.profile
        ? { sandboxPolicy: template.profile.sandboxPolicy }
        : {}),
      bin: probe.bin,
    },
    version: probe.version ?? 'unknown',
    ...(probe.authStatus ? { authStatus: probe.authStatus } : {}),
    ...(probe.authDetail ? { authDetail: probe.authDetail } : {}),
  }
}

export async function probeLocalAgents(
  env: Record<string, string | undefined> = process.env,
): Promise<AgentProbeResult> {
  const found: DetectedAgent[] = []
  const failedProbes: FailedAgentProbe[] = []
  for (const a of AGENTS) {
    const bin = which(a.bin, env)
    if (!bin) continue
    const probe = await adapterFor({ agent: a.profile.agent, bin }).probe!(env)
    if (probe.ok) {
      found.push({
        profile: {
          id: a.profile.id,
          agent: a.profile.agent,
          provider: { ...a.profile.provider },
          satisfies: [...a.profile.satisfies],
          capabilities: [...a.profile.capabilities],
          ...('permissionMode' in a.profile ? { permissionMode: a.profile.permissionMode } : {}),
          ...('sandboxPolicy' in a.profile ? { sandboxPolicy: a.profile.sandboxPolicy } : {}),
          bin,
        },
        version: probe.version!,
        ...(probe.authStatus ? { authStatus: probe.authStatus } : {}),
        ...(probe.authDetail ? { authDetail: probe.authDetail } : {}),
      })
    } else {
      failedProbes.push({ bin: `${a.bin} (${bin})`, reason: probe.error ?? 'probe failed' })
    }
  }

  const piCfg = discoverPiDefault(env)
  const piBin = which('pi', env)
  if (piBin) {
    const probe = await adapterFor({ agent: 'pi', bin: piBin }).probe!(env)
    if (!probe.ok) {
      failedProbes.push({ bin: `pi (${piBin})`, reason: probe.error ?? 'probe failed' })
    } else if (piCfg) {
      found.push({
        profile: {
          id: 'pi',
          agent: 'pi',
          piProvider: piCfg.provider,
          provider: { name: piCfg.provider, kind: piCfg.kind },
          model: piCfg.model,
          satisfies: ['coder.high'],
          capabilities: ['tools:write', 'network:git'],
          bin: piBin,
        },
        version: probe.version!,
        ...(probe.authStatus ? { authStatus: probe.authStatus } : {}),
        ...(probe.authDetail ? { authDetail: probe.authDetail } : {}),
      })
    } else {
      failedProbes.push({
        bin: `pi (${piBin})`,
        reason: 'no configured provider/model in ~/.pi/agent/models.json',
      })
    }
  }

  return { found, failedProbes, ...(piCfg ? { piCfg } : {}) }
}

interface MainSessionSelection {
  model?: string
  status: MainSessionStatus
  degradedReasons: string[]
}

function selectMainSessionModel(
  piCfg: PiDiscovery | undefined,
  found: DetectedAgent[],
  env: Record<string, string | undefined> = process.env,
): MainSessionSelection {
  if (env.SA_INIT_NO_MAIN_SESSION) {
    return {
      model: undefined,
      status: 'degraded',
      degradedReasons: ['main_session_disabled_by_env'],
    }
  }
  if (piCfg) {
    return { model: `${piCfg.provider}/${piCfg.model}`, status: 'active', degradedReasons: [] }
  }
  const envProviders = discoverEnvProviders(env)
  if (envProviders.length > 0) {
    const workerProviderNames = found
      .map((f) => f.profile.provider.name)
      .filter((name): name is string => typeof name === 'string' && name.length > 0)
    const matched = workerProviderNames
      .map((name) => envProviders.find((p) => p.id === name))
      .find((p): p is (typeof envProviders)[number] => p !== undefined)
    const chosen = matched ?? envProviders[0]
    return { model: `${chosen.id}/${chosen.defaultModel}`, status: 'active', degradedReasons: [] }
  }
  return { model: undefined, status: 'degraded', degradedReasons: ['no_provider_credentials'] }
}

type ProjectRegistrationResult =
  | { ok: true; name: string; path: string; alreadyRegistered: boolean }
  | { ok: false; error: string }

function isEnoent(err: unknown): boolean {
  return (
    typeof err === 'object' &&
    err !== null &&
    'code' in err &&
    (err as { code?: unknown }).code === 'ENOENT'
  )
}

function registerCurrentGitProject(dir: string): ProjectRegistrationResult | undefined {
  let rawRoot = ''
  try {
    rawRoot = execFileSync('git', ['rev-parse', '--show-toplevel'], {
      cwd: process.cwd(),
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim()
  } catch {
    return undefined
  }
  if (!rawRoot) return undefined
  const repoRoot = resolve(rawRoot)
  const projectsPath = join(dir, 'projects.yaml')
  let existing: ReturnType<typeof loadProjects>
  try {
    existing = loadProjects(projectsPath)
  } catch (err) {
    if (isEnoent(err)) {
      existing = []
    } else {
      return { ok: false, error: err instanceof Error ? err.message : String(err) }
    }
  }
  const already = existing.find((p) => p.kind === 'local' && p.path && resolve(p.path) === repoRoot)
  if (already) {
    return { ok: true, name: already.name, path: repoRoot, alreadyRegistered: true }
  }
  const baseName =
    basename(repoRoot)
      .replace(/[\s@]+/g, '-')
      .replace(/^-+|-+$/g, '') || 'project'
  const usedNames = new Set(existing.map((p) => p.name))
  let name = baseName
  let suffix = 2
  while (usedNames.has(name)) {
    name = `${baseName}-${suffix++}`
  }
  saveProjects(projectsPath, [
    ...existing,
    { name, kind: 'local', path: repoRoot, isolation: 'worktree' },
  ])
  return { ok: true, name, path: repoRoot, alreadyRegistered: false }
}

export async function init(o: Opts): Promise<number> {
  const dir = expandHome(o.dir ?? '~/.superagent')
  const hubYaml = join(dir, 'hub.yaml')
  const workersYaml = join(dir, 'workers.yaml')
  if (existsSync(hubYaml) && !o.force) {
    throw new Error(
      `already initialized: ${hubYaml} exists. Run with --force to back up configs and generate a new admin token (the database is kept).`,
    )
  }
  const admin = typeof o.admin === 'string' && o.admin.trim() ? o.admin.trim() : userInfo().username
  const port = o.port !== undefined ? Number(o.port) : 8787
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new UsageError(`invalid --port ${String(o.port)} (must be 1-65535)`)
  }
  const hubUrl = `http://localhost:${port}`
  mkdirSync(dir, { recursive: true })

  // Read the previous port and back up existing configs before overwriting with --force.
  let previousPort: number | undefined
  const backups: string[] = []
  if (o.force) {
    if (existsSync(hubYaml)) {
      try {
        const parsed = parse(readFileSync(hubYaml, 'utf8')) as { port?: unknown } | null
        const p = Number(parsed?.port)
        if (Number.isInteger(p) && p >= 1 && p <= 65535) {
          previousPort = p
        }
      } catch {
        // Ignore malformed existing hub.yaml when overwriting with --force.
      }
    }
    const stamp = Date.now()
    for (const target of [hubYaml, workersYaml]) {
      if (existsSync(target)) {
        const bak = `${target}.bak.${stamp}`
        copyFileSync(target, bak)
        backups.push(bak)
      }
    }
  }

  // Probe local agent CLIs.
  const { found, failedProbes, piCfg } = await probeLocalAgents()

  const token = randomBytes(24).toString('base64url')
  const {
    model: mainSessionModel,
    status: mainSessionStatus,
    degradedReasons,
  } = selectMainSessionModel(piCfg, found)

  writeFileSync(
    hubYaml,
    `# Written by superagent init. Environment variables (SA_*) override these.\n` +
      stringify({
        port,
        public_url: hubUrl,
        db: 'hub.db',
        admin: { login: admin, token_sha256: tokenHash(token) },
        allowlist: [],
        runner_config: 'workers.yaml',
        ...(mainSessionModel ? { main_session: { model: mainSessionModel } } : {}),
      }),
  )
  writeFileSync(
    workersYaml,
    `# Written by superagent init: the agents found on this machine. See config/examples/workers.example.yaml.\n` +
      `# Tip: pair strong Router/Role models with fast worker tiers (e.g. coder.fast + coder.high);\n` +
      `# see config/examples/workers.example.yaml and config/examples/roles.example.yaml.\n` +
      stringify({
        workspace: { root: join(dir, 'work') },
        profiles: found.map(({ profile: p }) => ({
          id: p.id,
          agent: p.agent,
          ...(p.piProvider ? { pi_provider: p.piProvider } : {}),
          provider: { name: p.provider.name, kind: p.provider.kind },
          ...(p.model ? { model: p.model } : {}),
          ...(p.permissionMode ? { permission_mode: p.permissionMode } : {}),
          ...(p.sandboxPolicy ? { sandbox_policy: p.sandboxPolicy } : {}),
          satisfies: [...p.satisfies],
          ...(p.capabilities?.length ? { capabilities: [...p.capabilities] } : {}),
          ...(p.args?.length ? { args: [...p.args] } : {}),
          ...(p.bin ? { bin: p.bin } : {}),
        })),
      }),
  )

  const cfgFile = configPath()
  let savedLogin = true
  if (o.dir && !o.force && existsSync(cfgFile)) {
    try {
      const existing = JSON.parse(readFileSync(cfgFile, 'utf8')) as { hub?: string }
      if (existing.hub && existing.hub.replace(/\/$/, '') !== hubUrl) {
        savedLogin = false
      }
    } catch {
      // Overwrite corrupted client.json.
    }
  }
  if (savedLogin) saveConfig({ hub: hubUrl, token })

  const serveCmd = o.dir ? `superagent serve --dir ${dir}` : 'superagent serve'
  const projectResult = !o['no-project'] ? registerCurrentGitProject(dir) : undefined
  const registeredProject = projectResult?.ok ? projectResult : undefined
  const projectError = projectResult && !projectResult.ok ? projectResult.error : undefined

  const pidFile = join(dir, 'hub.pid')
  const logFile = join(dir, 'hub.log')
  const managedPort = previousPort ?? port
  let daemonStarted: StartResult | undefined
  let daemonRestarted = false
  let daemonError: string | undefined
  let restartRequired = false
  let activeManagedPid: number | undefined
  let activeExternalPid: number | undefined
  if (!o['no-start']) {
    try {
      const existingPid = readPid(pidFile)
      const hadManagedDaemon = existingPid !== undefined && pidAlive(existingPid)
      if (o.force && hadManagedDaemon) {
        const preProbe = await probeHealth(port, 1000)
        if (preProbe.ok && preProbe.pid !== existingPid) {
          daemonStarted = {
            running: true,
            ...(preProbe.pid !== undefined ? { pid: preProbe.pid } : {}),
            alreadyRunning: true,
            managed: false,
            external: true,
            port,
            hubUrl,
            dir,
            logFile,
            ...(preProbe.mainSessionStatus
              ? { mainSessionStatus: preProbe.mainSessionStatus }
              : {}),
            ...(preProbe.degradedReasons ? { degradedReasons: preProbe.degradedReasons } : {}),
          }
        } else if (!preProbe.ok && preProbe.occupiedByOther) {
          throw new Error(`port ${port} is already in use by another service (not SuperAgent)`)
        } else {
          await stopManaged(pidFile, dir, { port: managedPort })
          daemonStarted = await startDaemon({ port: String(port) }, dir, pidFile, logFile)
          daemonRestarted = !daemonStarted.external
        }
      } else {
        daemonStarted = await startDaemon({ port: String(port) }, dir, pidFile, logFile)
      }
      if (daemonStarted.external) {
        restartRequired = true
        activeExternalPid = daemonStarted.pid
      }
    } catch (err) {
      daemonError = err instanceof Error ? err.message : String(err)
      if (o.force) {
        const stillManaged = readPid(pidFile)
        if (
          stillManaged !== undefined &&
          pidAlive(stillManaged) &&
          (await isManagedHubPid(stillManaged, dir, managedPort))
        ) {
          restartRequired = true
          activeManagedPid = stillManaged
        } else {
          const health = await probeHealth(port)
          if (health.ok) {
            restartRequired = true
            activeExternalPid = health.pid
          }
        }
      }
    }
  } else if (o.force) {
    const existingPid = readPid(pidFile)
    if (
      existingPid !== undefined &&
      pidAlive(existingPid) &&
      (await isManagedHubPid(existingPid, dir, managedPort))
    ) {
      restartRequired = true
      activeManagedPid = existingPid
    } else {
      const health = await probeHealth(port)
      if (health.ok) {
        restartRequired = true
        activeExternalPid = health.pid
      }
    }
  }

  const restartDaemonCmd = o.dir
    ? `superagent daemon restart --dir ${dir}`
    : 'superagent daemon restart'
  const hasAgents = found.length > 0
  const hasProviderCredentials = mainSessionStatus === 'active'
  const ready = hasAgents && hasProviderCredentials
  const missing: string[] = [
    ...(!hasAgents ? ['agent_cli'] : []),
    ...(!hasProviderCredentials ? ['provider_credentials'] : []),
  ]
  const disabledByEnv = degradedReasons.includes('main_session_disabled_by_env')
  const remediation: string[] = []
  if (restartRequired) {
    if (activeManagedPid !== undefined) {
      remediation.push(`Run \`${restartDaemonCmd}\` to reload updated config and admin token.`)
    } else {
      remediation.push(
        `Restart the running external hub with \`${serveCmd}\` to reload updated config and admin token.`,
      )
    }
  }
  if (!hasAgents) {
    remediation.push('Install a local agent CLI (claude, codex, or pi).')
  }
  for (const f of found) {
    if (f.authStatus !== 'unauthenticated') continue
    if (f.profile.agent === 'claude_code') {
      remediation.push(
        'Run `claude auth login` (or set ANTHROPIC_API_KEY) to sign in to Claude Code.',
      )
    } else if (f.profile.agent === 'codex') {
      remediation.push('Run `codex login` (or set OPENAI_API_KEY) to sign in to Codex.')
    } else {
      remediation.push(
        'Configure ~/.pi/agent/models.json (or set ANTHROPIC_API_KEY / OPENAI_API_KEY) for pi.',
      )
    }
  }
  if (!hasProviderCredentials) {
    if (disabledByEnv) {
      remediation.push(
        'Unset SA_INIT_NO_MAIN_SESSION and run `superagent setup` to enable conversational routing, role sessions, and /plan.',
      )
    } else {
      remediation.push(
        'Set ANTHROPIC_API_KEY or OPENAI_API_KEY (or configure ~/.pi/agent/models.json), then run `superagent setup`.',
      )
    }
  } else if (!hasAgents) {
    remediation.push('Run `superagent setup` to detect and register installed agent CLIs.')
  }
  const readiness = {
    ready,
    status: ready ? ('ready' as const) : ('degraded' as const),
    hasAgents,
    hasProviderCredentials,
    missing,
  }

  const hasFailure = Boolean(daemonError || projectError || restartRequired)

  if (o.json) {
    print({
      dir,
      hubUrl,
      admin,
      ...(savedLogin ? { clientConfig: cfgFile } : { token }),
      agents: found.map((f) => ({
        id: f.profile.id,
        agent: f.profile.agent,
        version: f.version,
        bin: f.profile.bin,
        ...(f.authStatus ? { authStatus: f.authStatus } : {}),
        ...(f.authDetail ? { authDetail: f.authDetail } : {}),
      })),
      failedProbes,
      backups,
      mainSession: mainSessionModel ?? null,
      mainSessionStatus,
      degradedReasons,
      ready,
      readiness,
      remediation,
      project: registeredProject
        ? {
            name: registeredProject.name,
            path: registeredProject.path,
            alreadyRegistered: registeredProject.alreadyRegistered,
          }
        : null,
      projectError: projectError ?? null,
      daemon: daemonStarted
        ? { ...daemonStarted, ...(daemonRestarted ? { restarted: true } : {}) }
        : null,
      daemonError: daemonError ?? null,
      restartRequired,
    })
    return hasFailure ? 1 : 0
  }

  console.log(`initialized ${dir} (admin ${admin})`)
  for (const b of backups) console.log(`  backup: ${b}`)
  if (!hasAgents) {
    console.log(
      `  warning: no agent CLI found (claude, codex, or pi) — tasks cannot run until one is installed.`,
    )
    console.log(`  hint: install claude, codex, or pi, then run \`superagent setup\`.`)
  }
  for (const f of found) {
    const authTag =
      f.authStatus === 'authenticated'
        ? ' [authenticated]'
        : f.authStatus === 'unauthenticated'
          ? ' [unauthenticated]'
          : f.authStatus === 'unknown'
            ? ' [auth: unknown]'
            : ''
    const detailSuffix =
      f.authDetail && f.authStatus === 'authenticated' ? ` - ${f.authDetail}` : ''
    console.log(
      `  agent: ${f.profile.agent} ${f.version}${authTag}${detailSuffix}  (${f.profile.bin})`,
    )
    if (f.authStatus === 'unauthenticated') {
      const loginHint =
        f.profile.agent === 'claude_code'
          ? 'run `claude auth login` (or set ANTHROPIC_API_KEY)'
          : f.profile.agent === 'codex'
            ? 'run `codex login` (or set OPENAI_API_KEY)'
            : 'configure ~/.pi/agent/models.json (or set ANTHROPIC_API_KEY / OPENAI_API_KEY)'
      console.log(
        `  warning: ${f.profile.agent} CLI is not authenticated — ${loginHint}. Profile was still written to workers.yaml.`,
      )
    }
  }
  for (const fp of failedProbes) console.log(`  skipped ${fp.bin}: ${fp.reason}`)
  if (mainSessionModel) {
    console.log(`  main_session: ${mainSessionModel}`)
  } else if (disabledByEnv) {
    console.log(
      `  warning: conversational assistant is disabled by SA_INIT_NO_MAIN_SESSION — conversational routing, role sessions, and /plan are unavailable.`,
    )
    console.log(`  hint: unset SA_INIT_NO_MAIN_SESSION, then run \`superagent setup\`.`)
  } else {
    console.log(
      `  warning: no AI provider credentials configured — OAuth worker CLIs still run tasks, while conversational routing, role sessions, and /plan need an API key or ~/.pi/agent/models.json.`,
    )
    console.log(
      `  hint: set ANTHROPIC_API_KEY or OPENAI_API_KEY (or configure ~/.pi/agent/models.json), then run \`superagent setup\`.`,
    )
  }
  if (registeredProject) {
    console.log(
      `  project: ${registeredProject.name} (${registeredProject.path})${registeredProject.alreadyRegistered ? ' [existing]' : ''}`,
    )
  } else if (projectError) {
    console.log(`  warning: could not register current project in projects.yaml: ${projectError}`)
  }
  if (daemonStarted) {
    if (daemonRestarted) {
      console.log(
        `  daemon: restarted on ${daemonStarted.hubUrl} (pid ${daemonStarted.pid}, log: ${daemonStarted.logFile})`,
      )
    } else if (daemonStarted.external) {
      console.log(
        `  daemon: external hub is already running on ${daemonStarted.hubUrl}${daemonStarted.pid ? ` (pid ${daemonStarted.pid})` : ''}`,
      )
    } else if (daemonStarted.alreadyRunning) {
      console.log(
        `  daemon: already running on ${daemonStarted.hubUrl}${daemonStarted.pid ? ` (pid ${daemonStarted.pid})` : ''}`,
      )
    } else {
      console.log(
        `  daemon: started on ${daemonStarted.hubUrl} (pid ${daemonStarted.pid}, log: ${daemonStarted.logFile})`,
      )
    }
  } else if (daemonError) {
    console.log(`  warning: could not start daemon automatically: ${daemonError}`)
  }
  if (restartRequired) {
    if (activeManagedPid !== undefined) {
      console.log(
        `  warning: hub daemon (pid ${activeManagedPid}) is still running with the previous admin token and config; restart it with \`${restartDaemonCmd}\` before running CLI commands.`,
      )
    } else {
      const targetUrl = daemonStarted?.hubUrl ?? hubUrl
      console.log(
        `  warning: an external hub is running on ${targetUrl}${activeExternalPid !== undefined ? ` (pid ${activeExternalPid})` : ''} and still uses the previous admin token and config; restart it manually before running CLI commands.`,
      )
    }
  }
  if (savedLogin) {
    console.log(`  logged in: ${cfgFile}`)
  } else {
    console.log(`  kept existing login at ${cfgFile}; to switch to this hub, run:`)
    console.log(`  superagent login --hub ${hubUrl} --token ${token}`)
  }
  console.log(`\nnext:`)
  if (restartRequired) {
    if (activeManagedPid !== undefined) {
      console.log(`  ${restartDaemonCmd.padEnd(50)}# reload updated config and admin token`)
    } else {
      console.log(`  # stop the running external hub in its terminal, then start it again:`)
      console.log(`  ${serveCmd.padEnd(50)}# start the hub with updated config`)
    }
    console.log(
      `  superagent status                                 # verify authentication after restart`,
    )
  } else if (!ready) {
    if (!daemonStarted) {
      console.log(`  ${serveCmd.padEnd(50)}# start the hub; keep it running`)
    }
    if (!hasAgents) {
      console.log(`  # install a local agent CLI (claude, codex, or pi)`)
    }
    if (!hasProviderCredentials && !disabledByEnv) {
      console.log(
        `  # export ANTHROPIC_API_KEY or OPENAI_API_KEY (or enter a key interactively below)`,
      )
    } else if (disabledByEnv) {
      console.log(`  # unset SA_INIT_NO_MAIN_SESSION`)
    }
    const setupComment =
      !hasAgents && !hasProviderCredentials
        ? '# configure provider credentials and register agent CLIs'
        : !hasAgents
          ? '# detect and register newly installed agent CLIs'
          : '# activate AI provider credentials without rotating tokens'
    console.log(`  ${'superagent setup'.padEnd(50)}${setupComment}`)
    if (daemonStarted) {
      console.log(
        `  superagent daemon status                          # check background hub status`,
      )
    }
  } else if (daemonStarted) {
    if (!registeredProject) {
      console.log(`  superagent projects add <path>                    # register a project`)
    }
    const scopeHint = registeredProject ? ` --scope ${registeredProject.name}` : ''
    console.log(`  superagent ask "write hello.py"${scopeHint} --wait`)
    console.log(`  superagent daemon status                          # check background hub status`)
  } else {
    console.log(`  ${serveCmd.padEnd(50)}# start the hub; keep it running`)
    if (!registeredProject) {
      console.log(`  superagent projects add <path>                    # register a project`)
    }
    console.log(`  superagent ask "write hello.py" --wait            # in another terminal`)
  }
  return hasFailure ? 1 : 0
}

function which(
  bin: string,
  env: Record<string, string | undefined> = process.env,
): string | undefined {
  for (const d of (env.PATH ?? '').split(delimiter)) {
    if (!d) continue
    const p = join(d, bin)
    try {
      if (!existsSync(p) || !statSync(p).isFile()) continue
      accessSync(p, constants.X_OK)
      return p
    } catch {
      continue
    }
  }
  return undefined
}
