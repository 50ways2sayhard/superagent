// Runs a Hub from its HubConfig: wiring only.
//   /api/v1/*         client API for `superagent`
//   /webhooks/github  GitHub Source, when configured
import { existsSync, renameSync, watch, type FSWatcher } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { homedir } from 'node:os'
import { basename, dirname, join, resolve } from 'node:path'
import type { Duplex } from 'node:stream'
import { createServer, type Server } from 'node:http'
import {
  openHub,
  type Hub,
  type PlanSessions,
  type RoleConfig,
  type RoleSessions,
} from '../hub/hub.ts'
import { resolvePluginEventImages } from '../hub/shared/images.ts'
import { createClientApi, type HubBuildInfo } from '../api/http.ts'
import type { MainSessionStatus } from '../protocol/health.ts'
import { TerminalManager } from '../adapters/terminal/manager.ts'
import { loadNodePtyProvider } from '../adapters/terminal/node-pty.ts'
import { DevServerSupervisor } from '../adapters/preview/supervisor.ts'
import { ExplicitAcceptSession, type MainSession } from '../hub/session/main-session.ts'
import { PiMainSession } from '../adapters/sessions/main/pi.ts'
import { PiPlanSessions } from '../adapters/sessions/plan/plan-pi.ts'
import { PiRoleSessions } from '../adapters/sessions/role/role-pi.ts'
import { orchestratorPromptSections } from '../adapters/sessions/main/tools.ts'
import { planPromptSections } from '../adapters/sessions/plan/plan-tools.ts'
import { rolePromptSections } from '../adapters/sessions/role/role-tools.ts'
import {
  loadPiModels,
  restoreProviderCredentialFiles,
  saveProviderCredentials,
  snapshotProviderCredentialFiles,
} from '../adapters/sessions/shared/models.ts'
import { buildLowWatermarkCompactionSettings } from '../adapters/sessions/shared/pi-host.ts'
import {
  defaultScratchWorkspacesRoot,
  Runner,
  UNCONFIGURED_AGENT,
} from '../adapters/runner/runner.ts'
import { ClaudeCodeAdapter } from '../adapters/runner/agents/claude-code.ts'
import {
  loadRunnerConfig,
  expandHome,
  saveRunnerProfiles,
  toProfileInfo,
} from '../adapters/runner/runtime.ts'
import { githubSource } from '../adapters/sources/github/index.ts'
import { GitHubRestClient } from '../adapters/sources/github/client.ts'
import { githubWebhook } from '../adapters/sources/github/webhook.ts'
import {
  MAX_WEBHOOK_BODY,
  readRawBody,
  sendPayloadTooLarge,
} from '../adapters/sources/webhook-body.ts'
import { IntegrationRegistry } from '../adapters/sources/registry.ts'
import type { PluginIntegrationSettings } from '../domain/integration.ts'
import { loadSplitIntegrations, saveSplitIntegrations } from '../config/integrations.ts'
import {
  loadCronJobs,
  loadProjectsWithMeta,
  loadRolesWithMeta,
  loadRules,
  loadSettings,
  saveCronJobs,
  saveProjects,
  saveRoles,
} from '../config/hub-files.ts'
import { loadHooksFile, saveHooksFile } from '../config/hooks.ts'
import { ShellHookRunner } from '../adapters/hooks/runner.ts'
import {
  restoreHubConfigFile,
  saveAutoArchiveDays,
  saveMainSessionModel,
  snapshotHubConfigFile,
  type HubConfig,
} from '../config/hub.ts'

export interface ServeSessionFactories {
  makeMainSession?: typeof makeMainSession
  makeRoleSessions?: typeof makeRoleSessions
  makePlanSessions?: typeof makePlanSessions
}

export interface Served {
  hub: Hub
  server: Server
  mainSessionStatus: MainSessionStatus
  degradedReasons: string[]
  close(): Promise<void>
}

export async function serve(
  cfg: HubConfig,
  log: (entry: Record<string, unknown>) => void = (e) => console.log(JSON.stringify(e)),
  factories?: ServeSessionFactories,
): Promise<Served> {
  const createMainSession = factories?.makeMainSession ?? makeMainSession
  const createRoleSessions = factories?.makeRoleSessions ?? makeRoleSessions
  const createPlanSessions = factories?.makePlanSessions ?? makePlanSessions
  const hubDir = dirname(cfg.db)
  const rolesPath = cfg.roles ?? resolve(hubDir, 'roles.yaml')
  const loadedRoles = loadRolesWithMeta(
    cfg.roles ?? (existsSync(rolesPath) ? rolesPath : undefined),
  )
  const roles = loadedRoles.roles
  if (loadedRoles.migrated && roles.length > 0) {
    saveRoles(rolesPath, roles)
  }
  const projectsPath = cfg.projects ?? resolve(hubDir, 'projects.yaml')
  const loadedProjects = loadProjectsWithMeta(
    cfg.projects ?? (existsSync(projectsPath) ? projectsPath : undefined),
  )
  const projects = loadedProjects.projects
  if (loadedProjects.migrated && projects.length > 0) {
    saveProjects(projectsPath, projects)
  }
  const hooksPath = cfg.hooks ?? resolve(hubDir, 'hooks.yaml')
  const loadedHooks = loadHooksFile(
    cfg.hooks ?? (existsSync(hooksPath) ? hooksPath : undefined),
    projects,
  )
  const hooks = loadedHooks.hooks
  if (loadedHooks.migrated && hooks.length > 0) {
    saveHooksFile(hooksPath, hooks)
  }
  const hookRunner = new ShellHookRunner({ hooksDir: resolve(hubDir, '.hooks') })
  const settingsPath =
    cfg.settings ??
    (existsSync(resolve(hubDir, 'capabilities.yaml'))
      ? resolve(hubDir, 'capabilities.yaml')
      : undefined)
  const rulesPath =
    cfg.rules ??
    (existsSync(resolve(hubDir, 'rules.yaml')) ? resolve(hubDir, 'rules.yaml') : undefined)
  const runnerPath =
    cfg.runnerConfig ??
    (existsSync(resolve(hubDir, 'workers.yaml')) ? resolve(hubDir, 'workers.yaml') : undefined)
  const saveRunnerPath = cfg.runnerConfig ?? resolve(hubDir, 'workers.yaml')
  const hubConfigPath = cfg.configPath ?? resolve(hubDir, 'hub.yaml')
  const cronPath = resolve(hubDir, 'cron.yaml')
  const fileCronJobs = existsSync(cronPath) ? loadCronJobs(cronPath) : []
  const fileCronNames = new Set(fileCronJobs.map((j) => j.job))
  const mergedCronJobs = [
    ...fileCronJobs,
    ...(cfg.cron ?? []).filter((j) => !fileCronNames.has(j.job)),
  ]
  const mcpsPath = resolve(hubDir, 'mcps.yaml')
  const pluginsPath = resolve(hubDir, 'plugins.yaml')
  const legacyIntegrationsPath = resolve(hubDir, 'integrations.yaml')
  const loadedIntegrations = loadSplitIntegrations({
    mcpsPath,
    pluginsPath,
    legacyIntegrationsPath,
  })
  const initialIntegrations = loadedIntegrations.items
  if (loadedIntegrations.migratedFromLegacy) {
    saveSplitIntegrations({ mcpsPath, pluginsPath }, initialIntegrations)
    try {
      renameSync(legacyIntegrationsPath, `${legacyIntegrationsPath}.migrated`)
    } catch {
      // Leave legacy file intact if rename fails on restricted FS.
    }
    log({
      kind: 'integrations.migrated',
      mcps: initialIntegrations.filter((i) => i.kind === 'mcp').length,
      plugins: initialIntegrations.filter((i) => i.kind === 'plugin').length,
    })
  }
  let modelCatalog: ReturnType<typeof loadPiModels>['catalog'] | undefined
  try {
    modelCatalog = loadPiModels(cfg.mainSession?.agentDir).catalog
  } catch {
    modelCatalog = undefined
  }
  const settings = loadSettings(settingsPath)
  const executor = await localRunner(runnerPath)
  const mainSession = await createMainSession(cfg, log)
  const roleSessions = await createRoleSessions(cfg, roles, log, {
    workRoot: executor.workRoot,
    reviewRole: settings.review?.role,
  })
  const planSessions = await createPlanSessions(cfg, roles, log, {
    workRoot: executor.workRoot,
  })
  const terminalProvider = await loadNodePtyProvider()
  // Which code this process loaded. The Hub runs straight from source, so an uncommitted edit is live
  // code: snapshot the commit plus whether tracked files were dirty, once, before anything can change.
  // SA_COMMIT overrides the commit where there is no checkout to ask.
  const repoRoot = resolve(import.meta.dirname, '..', '..')
  const git = (args: string[]): string => {
    try {
      return execFileSync(
        'git',
        [
          '--no-optional-locks',
          '-c',
          'core.fsmonitor=false',
          '-c',
          'core.hooksPath=/dev/null',
          '-c',
          'protocol.ext.allow=never',
          ...args,
        ],
        {
          cwd: repoRoot,
          encoding: 'utf8',
          stdio: ['ignore', 'pipe', 'ignore'],
        },
      ).trim()
    } catch {
      return ''
    }
  }
  const mainSessionStatus: MainSessionStatus = cfg.mainSession ? 'active' : 'degraded'
  const degradedReasons: string[] = cfg.mainSession ? [] : ['main_session_not_configured']
  const buildInfo: HubBuildInfo = {
    commit: process.env.SA_COMMIT?.trim() || git(['rev-parse', 'HEAD']) || null,
    dirty: git(['status', '--porcelain', '--untracked-files=no']).length > 0,
    startedAt: Date.now(),
    mainSessionStatus,
    degradedReasons,
  }
  const terminal = new TerminalManager({
    ptyProvider: terminalProvider,
    log: (event, fields) => log({ event, ...fields }),
  })
  const preview = new DevServerSupervisor({
    onChange: () => {
      hubRef?.notifyPreviewChanged()
    },
  })
  if (!terminalProvider.available) {
    console.error('node-pty unavailable: terminal tabs will be disabled on this hub')
  }
  let cachedWorkerDebugToken: string | undefined
  let hubRef: Hub | undefined
  let closing = false
  const pluginDataRoot = resolve(hubDir, 'plugin-data')
  const attachmentsDir = cfg.db === ':memory:' ? undefined : join(dirname(cfg.db), 'attachments')
  const integrations = new IntegrationRegistry({
    initial: initialIntegrations,
    publicUrl: cfg.publicUrl,
    dataRoot: pluginDataRoot,
    pluginsDir: resolve(hubDir, 'plugins'),
    vaultDir: cfg.db === ':memory:' ? undefined : resolve(hubDir, 'vault'),
    onChanged: (next) => saveSplitIntegrations({ mcpsPath, pluginsPath }, next),
    onWebhookEvent: (intgCfg, ev) =>
      hubRef
        ? hubRef.receiveWebhookEvent(intgCfg.id, ev)
        : { matched: 0, disposition: 'unavailable' },
    onPluginChannelEvent: async (intgCfg, meta, ev) => {
      if (closing) return
      const pSettings = intgCfg.settings as unknown as PluginIntegrationSettings
      let images: Awaited<ReturnType<typeof resolvePluginEventImages>> = []
      try {
        images = await resolvePluginEventImages(ev.images, {
          pluginDataDir: join(pluginDataRoot, intgCfg.id),
          attachmentsDir,
          requestId: `${meta.sourceName}_${intgCfg.id}_${ev.eventId}`,
          log,
        })
      } catch (err) {
        log({
          kind: 'plugin.image_resolve_error',
          integrationId: intgCfg.id,
          eventId: ev.eventId,
          error: err instanceof Error ? err.message : String(err),
        })
      }
      if (closing) return
      hubRef?.receive({
        source: meta.sourceName,
        integrationId: intgCfg.id,
        displayLabel: pSettings.display?.label ?? meta.display?.label ?? intgCfg.name,
        policy: pSettings.policy,
        defaultLogin: cfg.admin.login,
        event: ev,
        ...(images.length ? { images } : {}),
      } as never)
    },
    onPluginNoticeEvent: (intgCfg, ev) =>
      hubRef
        ? hubRef.receiveWebhookEvent(intgCfg.id, ev)
        : { matched: 0, disposition: 'unavailable' },
    onPluginCircuitOpen: (intgCfg, reason) => {
      hubRef?.notifySession({
        target: { kind: 'main' },
        topic: 'plugin.circuit_open',
        title: `外置插件 ${intgCfg.name} 已熔断停用`,
        body: `插件 "${intgCfg.id}" 触发保护熔断（${reason}），已停止运行并禁用自动重启。请排查后在设置页同步或重新启用。`,
        sender: `plugin:${intgCfg.id}`,
        sourceKind: 'system',
        dedupeKey: `circuit:${intgCfg.id}:${Math.floor(Date.now() / 60_000)}`,
      })
    },
    log,
  })
  const hub = openHub({
    dbPath: cfg.db,
    // The admin can always start work.
    allowlist: [cfg.admin.login, ...cfg.allowlist],
    settings,
    roles,
    onRolesChanged: (next) => saveRoles(rolesPath, next),
    onProfilesChanged: (next) => saveRunnerProfiles(saveRunnerPath, next, executor.workRoot),
    projects,
    onProjectsChanged: (next) => saveProjects(projectsPath, next),
    hooks,
    onHooksChanged: (next) => saveHooksFile(hooksPath, next),
    hookRunner,
    preview,
    timing: { relayBatchWindowMs: 3_000, relayRateLimitMax: 3, ...cfg.timing },
    onAutoArchiveDaysChanged: (days) => saveAutoArchiveDays(hubConfigPath, days),
    rules: loadRules(rulesPath, cfg.admin.login),
    cron: mergedCronJobs,
    onCronChanged: (next) => saveCronJobs(cronPath, next),
    integrations,
    resolveDynamicSource: (name, integrationId) =>
      integrations.resolveDynamicSource(name, integrationId),
    resolveDynamicArtifact: (url) => integrations.resolveDynamicArtifact(url),
    sources: [
      ...(cfg.github
        ? [
            githubSource({
              botLogin: cfg.github.botLogin,
              repos: cfg.github.repos,
              client: new GitHubRestClient(cfg.github.token),
            }),
          ]
        : []),
    ],
    mainSession,
    onMainSessionModelChanged: (next) => saveMainSessionModel(hubConfigPath, next),
    onActivateMainSession: async (input, ctx) => {
      const agentDir =
        cfg.mainSession?.agentDir ??
        (process.env.SA_PI_AGENT_DIR
          ? expandHome(process.env.SA_PI_AGENT_DIR)
          : join(homedir(), '.pi', 'agent'))
      const credSnapshot = snapshotProviderCredentialFiles(agentDir)
      const loaded = saveProviderCredentials(
        {
          provider: input.provider,
          modelId: input.modelId,
          ...(input.apiKey ? { apiKey: input.apiKey } : {}),
          ...(input.baseUrl ? { baseUrl: input.baseUrl } : {}),
          ...(input.api ? { api: input.api } : {}),
        },
        agentDir,
      )
      const nextModel = {
        provider: input.provider,
        modelId: input.modelId,
        ...(input.thinkingLevel ? { thinkingLevel: input.thinkingLevel } : {}),
      }
      // Snapshot and persist hub.yaml before closing previous sessions or committing live state.
      const hubConfigSnapshot = snapshotHubConfigFile(hubConfigPath)
      const rollbackFiles = () => {
        try {
          restoreHubConfigFile(hubConfigPath, hubConfigSnapshot)
        } catch {
          // Best-effort rollback so original error is never masked.
        }
        try {
          restoreProviderCredentialFiles(agentDir, credSnapshot)
        } catch {
          // Best-effort rollback so original error is never masked.
        }
      }
      try {
        ctx.persistModel(nextModel)
      } catch (err) {
        rollbackFiles()
        throw err
      }

      const nextMainCfg = {
        ...cfg.mainSession,
        model: `${input.provider}/${input.modelId}`,
        agentDir,
        ...(input.thinkingLevel ? { thinkingLevel: input.thinkingLevel } : {}),
      }
      const nextCfg: HubConfig = { ...cfg, mainSession: nextMainCfg }
      const liveRoles = ctx.roles.length || roles.length ? ctx.roles : roles

      // Close previous sessions before reopening the same durable session directories.
      await ctx.closePrevious()

      let nextMain: MainSession | undefined
      let nextRoles: RoleSessions | undefined
      let nextPlans: PlanSessions | undefined
      try {
        nextMain = await createMainSession(nextCfg, log)
        nextRoles = await createRoleSessions(nextCfg, liveRoles, log, {
          workRoot: executor.workRoot,
          reviewRole: settings.review?.role,
        })
        nextPlans = await createPlanSessions(nextCfg, liveRoles, log, {
          workRoot: executor.workRoot,
        })
      } catch (err) {
        await Promise.allSettled([nextMain?.close?.(), nextRoles?.close?.(), nextPlans?.close?.()])
        rollbackFiles()
        if (cfg.mainSession) {
          let reopenedMain: MainSession | undefined
          let reopenedRoles: RoleSessions | undefined
          let reopenedPlans: PlanSessions | undefined
          try {
            reopenedMain = await createMainSession(cfg, log)
            reopenedRoles = await createRoleSessions(cfg, liveRoles, log, {
              workRoot: executor.workRoot,
              reviewRole: settings.review?.role,
            })
            reopenedPlans = await createPlanSessions(cfg, liveRoles, log, {
              workRoot: executor.workRoot,
            })
            ctx.restorePrevious({
              mainSession: reopenedMain,
              roleSessions: reopenedRoles,
              planSessions: reopenedPlans,
            })
          } catch {
            await Promise.allSettled([
              reopenedMain?.close?.(),
              reopenedRoles?.close?.(),
              reopenedPlans?.close?.(),
            ])
            // Leave prevRestored=false so hub.ts transitions mainSessionStatus to 'degraded'
            // and emits hub.changed (main_session) instead of leaving closed handles active.
          }
        }
        throw err
      }

      cfg.mainSession = nextMainCfg
      buildInfo.mainSessionStatus = 'active'
      buildInfo.degradedReasons = []
      return {
        mainSession: nextMain,
        roleSessions: nextRoles,
        planSessions: nextPlans,
        modelCatalog: loaded.catalog,
        model: nextModel,
      }
    },
    roleSessions,
    planSessions,
    promptSections: {
      orchestrator: orchestratorPromptSections,
      role: rolePromptSections,
      plan: planPromptSections,
    },
    modelCatalog,
    buildInfo,
    // One JSON line per journal entry (§17.5); the journal table stays the source of truth.
    log,
    executor,
    resolveDebugMcp: () => {
      if (!hubRef) return undefined
      if (!cachedWorkerDebugToken) {
        cachedWorkerDebugToken = hubRef.users.add('_sa_worker_debug', {
          admin: false,
          scope: 'readonly_debug',
        })
      }
      return {
        hubUrl: cfg.publicUrl,
        token: cachedWorkerDebugToken,
      }
    },
  })
  hubRef = hub
  await integrations.start()

  // Hot-reload MCPs and plugins when mcps.yaml or plugins.yaml is edited on disk (no Hub restart needed).
  const mcpsFile = basename(mcpsPath)
  const pluginsFile = basename(pluginsPath)
  let reloadTimer: NodeJS.Timeout | undefined
  let reloading = false
  let reloadQueued = false
  const runIntegrationsReload = async () => {
    if (closing) return
    if (reloading) {
      reloadQueued = true
      return
    }
    reloading = true
    try {
      do {
        reloadQueued = false
        try {
          const { items: next } = loadSplitIntegrations({ mcpsPath, pluginsPath })
          const changed = await integrations.reload(next)
          if (changed) {
            log({ kind: 'integrations.reloaded', count: next.length })
          }
        } catch (err) {
          log({
            kind: 'integrations.reload_error',
            error: err instanceof Error ? err.message : String(err),
          })
        }
      } while (reloadQueued && !closing)
    } finally {
      reloading = false
    }
  }
  let integrationsWatcher: FSWatcher | undefined
  try {
    integrationsWatcher = watch(hubDir, { persistent: false }, (_eventType, filename) => {
      if (closing) return
      const name = filename?.toString()
      if (name && name !== mcpsFile && name !== pluginsFile) return
      if (reloadTimer) clearTimeout(reloadTimer)
      reloadTimer = setTimeout(() => {
        reloadTimer = undefined
        void runIntegrationsReload()
      }, 150)
      reloadTimer.unref()
    })
    integrationsWatcher.on('error', (err) => {
      log({ kind: 'integrations.watch_error', error: err.message })
    })
  } catch (err) {
    log({
      kind: 'integrations.watch_error',
      error: err instanceof Error ? err.message : String(err),
    })
  }

  const api = createClientApi(hub.apiDeps, { terminal })

  if (cfg.admin.tokenSha256) hub.users.ensureAdmin(cfg.admin.login, cfg.admin.tokenSha256)
  else if (!hub.users.hasAdmin()) {
    // Set up without `superagent init`: print the first admin token once (only its hash is kept).
    const token = hub.users.add(cfg.admin.login, { admin: true })
    console.error(
      `\nadmin token for ${cfg.admin.login} (shown once):\n  superagent login --hub ${cfg.publicUrl} --token ${token}\n`,
    )
  }
  hub.start()

  const github = cfg.github
    ? githubWebhook({ secret: cfg.github.webhookSecret, receive: (event) => hub.receive(event) })
    : undefined
  const server = createServer((req, res) => {
    if (req.url?.startsWith('/api/')) return api.clientApi(req, res)
    if (github && req.method === 'POST' && req.url === '/webhooks/github') return github(req, res)
    if (req.method === 'POST' && req.url?.startsWith('/webhooks/')) {
      let id: string
      try {
        id = decodeURIComponent(
          new URL(req.url, 'http://localhost').pathname.slice('/webhooks/'.length),
        ).split('/')[0]
      } catch {
        res
          .writeHead(400, { 'content-type': 'application/json; charset=utf-8' })
          .end(JSON.stringify({ error: 'invalid webhook path' }))
        return
      }
      if (id) {
        void readRawBody(req, MAX_WEBHOOK_BODY).then((read) => {
          if (!read.ok) {
            if (read.reason === 'too_large') {
              sendPayloadTooLarge(req, res)
            } else if (read.reason === 'error' && !res.writableEnded && !res.headersSent) {
              res
                .writeHead(400, { 'content-type': 'application/json; charset=utf-8' })
                .end(JSON.stringify({ error: 'invalid request body' }))
            }
            return
          }
          if (res.writableEnded || res.headersSent) return
          return integrations
            .handleWebhook(id, {
              method: req.method ?? 'POST',
              headers: req.headers,
              rawBody: read.body,
              path: req.url,
            })
            .then((out) => {
              if (!res.writableEnded && !res.headersSent) {
                res
                  .writeHead(out.status, { 'content-type': 'application/json; charset=utf-8' })
                  .end(JSON.stringify(out.body))
              }
            })
            .catch((err) => {
              log({
                kind: 'webhook.error',
                id,
                error: err instanceof Error ? err.message : String(err),
              })
              if (!res.writableEnded && !res.headersSent) {
                res
                  .writeHead(500, { 'content-type': 'application/json; charset=utf-8' })
                  .end(JSON.stringify({ error: 'internal error' }))
              }
            })
        })
        return
      }
    }
    res.writeHead(404).end()
  })
  const sockets = new Set<Duplex>()
  server.on('upgrade', (req, socket, head) => {
    sockets.add(socket)
    socket.once('close', () => sockets.delete(socket))
    if (req.url?.startsWith('/api/v1/terminal/ws')) return api.terminalWs(req, socket, head)
    if (req.url?.startsWith('/api/v1/ws')) return api.clientWs(req, socket, head)
    socket.end('HTTP/1.1 404 Not Found\r\n\r\n')
  })
  try {
    await new Promise<void>((resolveListen, rejectListen) => {
      const onErr = (err: NodeJS.ErrnoException) => {
        if (err.code === 'EADDRINUSE') {
          rejectListen(
            new Error(
              `port ${cfg.port} is already in use — is SuperAgent already running? Check with 'superagent daemon status'`,
            ),
          )
        } else {
          rejectListen(err)
        }
      }
      server.once('error', onErr)
      server.listen(cfg.port, () => {
        server.off('error', onErr)
        if (cfg.port === 0) {
          const addr = server.address()
          if (addr && typeof addr === 'object' && /:0(?:\/|$)/.test(cfg.publicUrl)) {
            integrations.setPublicUrl(cfg.publicUrl.replace(/:0(?=\/|$)/, `:${addr.port}`))
          }
        }
        resolveListen()
      })
    })
  } catch (err) {
    closing = true
    if (reloadTimer) {
      clearTimeout(reloadTimer)
      reloadTimer = undefined
    }
    integrationsWatcher?.close()
    await preview.close()
    await terminal.close()
    await integrations.close()
    await hub.close()
    throw err
  }
  const profileCount = executor.profiles?.length ?? 0
  const mainMode = cfg.mainSession ? cfg.mainSession.model : 'explicit-accept'
  log({
    kind: 'hub.started',
    publicUrl: cfg.publicUrl,
    profiles: profileCount,
    roles: roles.length,
    mainSession: mainMode,
    mainSessionStatus,
    degradedReasons,
  })
  console.error(
    `superagent hub on ${cfg.publicUrl} (profiles: ${profileCount}, roles: ${roles.length}, main_session: ${mainMode}, status: ${mainSessionStatus}${cfg.github ? ', github: on' : ''})`,
  )
  if (mainSessionStatus === 'degraded') {
    console.error(
      `warning: hub started without an active AI provider — conversational routing, role sessions, and /plan are disabled. Set ANTHROPIC_API_KEY or OPENAI_API_KEY (or configure ~/.pi/agent/models.json) and run \`superagent setup\` to enable them without restarting or rotating tokens.`,
    )
  }
  return {
    hub,
    server,
    mainSessionStatus,
    degradedReasons,
    async close() {
      closing = true
      if (reloadTimer) {
        clearTimeout(reloadTimer)
        reloadTimer = undefined
      }
      integrationsWatcher?.close()
      for (const s of sockets) s.destroy()
      server.closeAllConnections()
      await new Promise<void>((r) => server.close(() => r()))
      await preview.close()
      await terminal.close()
      await integrations.close()
      await hub.close()
    },
  }
}

// `main_session` in hub.yaml (or SA_MAIN_SESSION) selects the pi-durable main session
// (§16.4); without it ExplicitAcceptSession keeps the previous accept-all behavior.
async function makeMainSession(
  cfg: HubConfig,
  log: (entry: Record<string, unknown>) => void,
): Promise<MainSession> {
  if (!cfg.mainSession) return new ExplicitAcceptSession()
  const { models, catalog } = loadPiModels(cfg.mainSession.agentDir)
  let provider: string
  let modelId: string
  const slash = cfg.mainSession.model.indexOf('/')
  if (slash >= 0) {
    provider = cfg.mainSession.model.slice(0, slash)
    modelId = cfg.mainSession.model.slice(slash + 1)
  } else {
    const matches = catalog.providers.filter((p) =>
      p.models.some((m) => m.id === cfg.mainSession!.model),
    )
    if (matches.length === 1) {
      provider = matches[0].id
      modelId = cfg.mainSession.model
    } else {
      const available = catalog.providers.flatMap((p) => p.models.map((m) => `${p.id}/${m.id}`))
      throw new Error(
        `main_session.model "${cfg.mainSession.model}" must be in "provider/modelId" format${available.length ? ` (available: ${available.slice(0, 8).join(', ')})` : ''}`,
      )
    }
  }
  const dir = cfg.mainSession.dir ?? `${cfg.db}-session`
  const session = new PiMainSession({
    dir,
    models,
    model: {
      provider,
      modelId,
      ...(cfg.mainSession.thinkingLevel ? { thinkingLevel: cfg.mainSession.thinkingLevel } : {}),
    },
    cwd: dir,
    ...(cfg.mainSession.compactionWatermark !== undefined
      ? {
          settings: {
            compaction: buildLowWatermarkCompactionSettings(
              models,
              cfg.mainSession.compactionWatermark,
            ),
          },
        }
      : {}),
    onReport: (report) => log({ kind: 'main_session.report', report: summarizeReport(report) }),
  })
  await session.open()
  return session
}

async function makeRoleSessions(
  cfg: HubConfig,
  roles: RoleConfig[],
  log: (entry: Record<string, unknown>) => void,
  opts?: { workRoot?: string; reviewRole?: string },
): Promise<RoleSessions | undefined> {
  if (!cfg.mainSession) return undefined
  const { models } = loadPiModels(cfg.mainSession.agentDir)
  const dir = `${cfg.mainSession.dir ?? `${cfg.db}-session`}-roles`
  const sessions = new PiRoleSessions({
    dir,
    roles,
    models,
    cwd: dir,
    ...(cfg.mainSession.compactionWatermark !== undefined
      ? {
          settings: {
            compaction: buildLowWatermarkCompactionSettings(
              models,
              cfg.mainSession.compactionWatermark,
            ),
          },
        }
      : {}),
    ...(opts?.workRoot ? { workRoot: opts.workRoot } : {}),
    ...(opts?.reviewRole ? { reviewRole: opts.reviewRole } : {}),
    onReport: (report) => log({ kind: 'role_session.report', report: summarizeReport(report) }),
  })
  await sessions.open()
  return sessions
}

async function makePlanSessions(
  cfg: HubConfig,
  roles: RoleConfig[],
  log: (entry: Record<string, unknown>) => void,
  opts?: { workRoot?: string },
): Promise<PlanSessions | undefined> {
  if (!cfg.mainSession) return undefined
  const { models, catalog } = loadPiModels(cfg.mainSession.agentDir)
  let provider: string
  let modelId: string
  const slash = cfg.mainSession.model.indexOf('/')
  if (slash >= 0) {
    provider = cfg.mainSession.model.slice(0, slash)
    modelId = cfg.mainSession.model.slice(slash + 1)
  } else {
    const matches = catalog.providers.filter((p) =>
      p.models.some((m) => m.id === cfg.mainSession!.model),
    )
    provider = matches[0]?.id ?? 'anthropic'
    modelId = cfg.mainSession.model
  }
  const dir = `${cfg.mainSession.dir ?? `${cfg.db}-session`}-plans`
  const sessions = new PiPlanSessions({
    dir,
    roles,
    models,
    defaultModel: {
      provider,
      modelId,
      ...(cfg.mainSession.thinkingLevel ? { thinkingLevel: cfg.mainSession.thinkingLevel } : {}),
    },
    cwd: dir,
    ...(cfg.mainSession.compactionWatermark !== undefined
      ? {
          settings: {
            compaction: buildLowWatermarkCompactionSettings(
              models,
              cfg.mainSession.compactionWatermark,
            ),
          },
        }
      : {}),
    ...(opts?.workRoot ? { workRoot: opts.workRoot } : {}),
    onReport: (report) => log({ kind: 'plan_session.report', report: summarizeReport(report) }),
  })
  await sessions.open()
  return sessions
}

function summarizeReport(report: unknown): unknown {
  if (!report || typeof report !== 'object') return report
  const out: Record<string, unknown> = {}
  for (const [k, v] of Object.entries(report as Record<string, unknown>)) {
    out[k] = v instanceof Error ? { name: v.name, message: v.message } : v
  }
  return out
}

// Local mode runs agents in this process: from workers.yaml when there is one (superagent init writes it),
// otherwise Claude Code configured by SA_CLAUDE_BIN / SA_CLAUDE_ARGS / SA_WORK_ROOT / SA_PREPARE.
async function localRunner(runnerPath?: string): Promise<Runner> {
  const scratchRoot = expandHome(process.env.SA_SCRATCH_ROOT ?? defaultScratchWorkspacesRoot())
  if (runnerPath) {
    const r = await loadRunnerConfig(runnerPath, { allowEmpty: true })
    if (r.config.profiles.length === 0) {
      console.error(
        `warning: no worker profiles in ${runnerPath} — install claude, codex, or pi and run \`superagent setup\`, or add a profile manually`,
      )
      return new Runner({
        agent: UNCONFIGURED_AGENT,
        profiles: [],
        workRoot: r.workRoot,
        scratchRoot,
        prepare: r.config.workspace.prepare,
        localSkills: r.localSkills,
        localSkillConfigs: r.config.skills?.local ?? [],
        runnerConfigPath: runnerPath,
      })
    }
    return new Runner({
      agents: r.agents,
      profiles: r.config.profiles.map(toProfileInfo),
      workRoot: r.workRoot,
      scratchRoot,
      prepare: r.config.workspace.prepare,
      localSkills: r.localSkills,
      localSkillConfigs: r.config.skills?.local ?? [],
      runnerConfigPath: runnerPath,
    })
  }
  const list = (s: string) =>
    s
      .split(',')
      .map((x) => x.trim())
      .filter(Boolean)
  return new Runner({
    agent: new ClaudeCodeAdapter({
      bin: process.env.SA_CLAUDE_BIN,
      extraArgs: list(process.env.SA_CLAUDE_ARGS ?? ''),
    }),
    workRoot: expandHome(process.env.SA_WORK_ROOT ?? '~/.superagent/work'),
    scratchRoot,
    prepare: process.env.SA_PREPARE,
  })
}
