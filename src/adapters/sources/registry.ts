// Central IntegrationRegistry managing MCP servers and `sa-ext/v1` plugins with
// persistence, secret preservation, redaction, hot-reload notifications, and clean shutdown.
import { stat } from 'node:fs/promises'
import {
  mergePreservingSecrets,
  redactIntegrationConfig,
  validateIntegrationConfig,
  validatePluginConfigAgainstSchema,
} from '../../config/integrations.ts'
import {
  DEFAULT_MCP_DISCOVERY_CONCURRENCY,
  mapWithConcurrency,
  type ExternalMcpServerSpec,
  type InstalledPluginManifest,
  type IntegrationAuthBeginResult,
  type IntegrationAuthCallbackInput,
  type IntegrationAuthCallbackResult,
  type IntegrationAuthCompleteResult,
  type IntegrationAuthLogoutResult,
  type IntegrationAuthMode,
  type IntegrationAuthPollResult,
  type IntegrationConfig,
  type IntegrationDriverDescriptor,
  type IntegrationManagerPort,
  type IntegrationSaveOptions,
  type IntegrationTestResult,
  type McpCallResult,
  type McpToolInfo,
  type NormalizedWebhookEvent,
  type PluginInstallMode,
  type PluginInstallResult,
  type PluginLogsResult,
  type PluginPreviewResult,
  type PluginReloadResult,
  type PluginRemoveResult,
  type RedactedIntegrationView,
  type WebhookHttpRequest,
  type WebhookHttpResponse,
} from '../../domain/integration.ts'
import type { CredentialVault } from '../../domain/vault.ts'
import { createCredentialVault, MemoryCredentialVault } from '../vault/index.ts'
import type { Source } from '../../domain/source.ts'
import type { PluginChannelEventParams, PluginMetadata } from '../../protocol/extension.ts'
import type { McpClientOptions } from './mcp/client.ts'
import { MCP_DRIVER_DESCRIPTOR, McpDriverManager } from './mcp/driver.ts'
import {
  PLUGIN_DRIVER_DESCRIPTOR,
  PluginDriverManager,
  type PluginDriverOptions,
} from './plugin/driver.ts'
import {
  discoverInstalledPluginsAsync,
  loadPluginManifest,
  resolvePluginEntryDir,
  validatePluginId,
} from './plugin/discovery.ts'
import { PluginInstaller } from './plugin/installer.ts'

const DEFAULT_PLUGIN_DISCOVERY_CACHE_TTL_MS = 15_000

export interface IntegrationRegistryOptions {
  initial?: readonly IntegrationConfig[]
  publicUrl: string
  dataRoot?: string
  pluginsDir?: string
  vaultDir?: string
  vault?: CredentialVault
  onChanged?: (next: IntegrationConfig[], by: string) => void
  onWebhookEvent?: (
    cfg: IntegrationConfig,
    ev: NormalizedWebhookEvent,
  ) => { matched: number; disposition: string }
  onPluginChannelEvent?: (
    cfg: IntegrationConfig,
    meta: PluginMetadata,
    ev: PluginChannelEventParams,
  ) => void | Promise<void>
  onPluginNoticeEvent?: (
    cfg: IntegrationConfig,
    ev: NormalizedWebhookEvent,
  ) => { matched: number; disposition: string } | void
  onPluginCircuitOpen?: (cfg: IntegrationConfig, reason: string) => void
  mcpClientOpts?: McpClientOptions
  pluginDriverOpts?: Omit<
    PluginDriverOptions,
    | 'publicUrl'
    | 'dataRoot'
    | 'onChannelEvent'
    | 'onNoticeEvent'
    | 'onCircuitOpen'
    | 'onStatusChanged'
    | 'log'
  >
  log?: (entry: Record<string, unknown>) => void
  pluginDiscoveryCacheTtlMs?: number
  now?: () => number
  discoverPlugins?: (
    pluginsDir: string | undefined,
    log?: (entry: Record<string, unknown>) => void,
  ) => Promise<InstalledPluginManifest[]>
}

export class IntegrationRegistry implements IntegrationManagerPort {
  private configs = new Map<string, IntegrationConfig>()
  private readonly mcp: McpDriverManager
  private readonly plugin: PluginDriverManager
  private readonly vault: CredentialVault
  private readonly installer?: PluginInstaller
  private readonly onChanged?: (next: IntegrationConfig[], by: string) => void
  private readonly log?: (entry: Record<string, unknown>) => void
  private readonly pluginsDir?: string
  private readonly pluginDiscoveryCacheTtlMs: number
  private readonly now: () => number
  private readonly discoverPlugins: (
    pluginsDir: string | undefined,
    log?: (entry: Record<string, unknown>) => void,
  ) => Promise<InstalledPluginManifest[]>
  private pluginCache?: {
    value: InstalledPluginManifest[]
    expiresAt: number
    dirSignature: string
  }
  private pluginDiscoveryInFlight?: {
    generation: number
    dirSignature: string
    promise: Promise<InstalledPluginManifest[]>
  }
  private pluginDiscoveryGeneration = 0
  private listeners = new Set<() => void>()

  constructor(opts: IntegrationRegistryOptions) {
    this.onChanged = opts.onChanged
    this.log = opts.log
    this.pluginsDir = opts.pluginsDir
    this.pluginDiscoveryCacheTtlMs =
      opts.pluginDiscoveryCacheTtlMs ?? DEFAULT_PLUGIN_DISCOVERY_CACHE_TTL_MS
    this.now = opts.now ?? Date.now
    this.discoverPlugins = opts.discoverPlugins ?? discoverInstalledPluginsAsync
    this.mcp = new McpDriverManager({
      clientOpts: opts.mcpClientOpts,
      onStatusChanged: () => this.emitChanged(),
    })
    this.vault =
      opts.vault ??
      (opts.vaultDir
        ? createCredentialVault({ vaultDir: opts.vaultDir, log: opts.log })
        : new MemoryCredentialVault())
    this.plugin = new PluginDriverManager({
      publicUrl: opts.publicUrl,
      dataRoot: opts.dataRoot,
      vault: this.vault,
      ...opts.pluginDriverOpts,
      onChannelEvent: opts.onPluginChannelEvent,
      onNoticeEvent: opts.onPluginNoticeEvent ?? opts.onWebhookEvent,
      onCircuitOpen: opts.onPluginCircuitOpen,
      onStatusChanged: () => this.emitChanged(),
      log: opts.log,
    })
    if (opts.pluginsDir) {
      this.installer = new PluginInstaller({
        pluginsDir: opts.pluginsDir,
        hubVersion: opts.pluginDriverOpts?.hubVersion,
        log: opts.log,
      })
    }
    for (const raw of opts.initial ?? []) {
      const cfg = validateIntegrationConfig(raw)
      this.configs.set(cfg.id, cfg)
    }
  }

  drivers(): IntegrationDriverDescriptor[] {
    return [MCP_DRIVER_DESCRIPTOR, PLUGIN_DRIVER_DESCRIPTOR]
  }

  private invalidateInstalledPluginsCache(): void {
    this.pluginDiscoveryGeneration += 1
    this.pluginCache = undefined
    this.pluginDiscoveryInFlight = undefined
  }

  private async readPluginsDirSignature(): Promise<string> {
    if (!this.pluginsDir) return 'none'
    try {
      const info = await stat(this.pluginsDir, { bigint: true })
      return `${info.ino}:${info.mtimeNs}:${info.ctimeNs}:${info.nlink}`
    } catch (err) {
      if ((err as NodeJS.ErrnoException)?.code === 'ENOENT') return 'missing'
      return `err:${this.now()}`
    }
  }

  async installedPlugins(): Promise<InstalledPluginManifest[]> {
    const startGeneration = this.pluginDiscoveryGeneration
    const dirSignature = this.pluginsDir ? await this.readPluginsDirSignature() : 'none'
    const now = this.now()
    if (
      startGeneration === this.pluginDiscoveryGeneration &&
      this.pluginCache &&
      now < this.pluginCache.expiresAt &&
      this.pluginCache.dirSignature === dirSignature
    ) {
      return [...this.pluginCache.value]
    }
    if (
      this.pluginDiscoveryInFlight &&
      this.pluginDiscoveryInFlight.generation === this.pluginDiscoveryGeneration &&
      this.pluginDiscoveryInFlight.dirSignature === dirSignature
    ) {
      return [...(await this.pluginDiscoveryInFlight.promise)]
    }
    const generation = this.pluginDiscoveryGeneration
    const promise = this.discoverPlugins(this.pluginsDir, this.log)
    this.pluginDiscoveryInFlight = { generation, dirSignature, promise }
    try {
      const discovered = await promise
      if (
        startGeneration === this.pluginDiscoveryGeneration &&
        generation === this.pluginDiscoveryGeneration &&
        this.pluginDiscoveryCacheTtlMs > 0
      ) {
        this.pluginCache = {
          value: [...discovered],
          expiresAt: this.now() + this.pluginDiscoveryCacheTtlMs,
          dirSignature,
        }
      }
      return [...discovered]
    } finally {
      if (this.pluginDiscoveryInFlight?.promise === promise) {
        this.pluginDiscoveryInFlight = undefined
      }
    }
  }

  private pluginCandidateDirs(id: string): string[] {
    if (!this.pluginsDir) return []
    const { entryDir } = resolvePluginEntryDir(this.pluginsDir, id)
    const dirs = [entryDir]
    try {
      const m = loadPluginManifest(entryDir, { checkBinaries: false })
      if (m.dir && m.dir !== entryDir) dirs.push(m.dir)
    } catch {
      // ignore unreadable manifest
    }
    return dirs
  }

  private requireInstaller(): PluginInstaller {
    if (!this.installer) throw new Error('plugins directory is not configured on this hub')
    return this.installer
  }

  async previewPluginInstall(input: {
    source: string
    mode?: PluginInstallMode
    ref?: string
  }): Promise<PluginPreviewResult> {
    return this.requireInstaller().previewInstall(input)
  }

  async installPlugin(input: {
    source: string
    mode?: PluginInstallMode
    ref?: string
    force?: boolean
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<PluginInstallResult> {
    try {
      const res = await this.requireInstaller().install({
        ...input,
        onBeforeSwap: async (pluginId) => {
          await this.plugin.stopPluginInstances(pluginId, this.pluginCandidateDirs(pluginId))
        },
        onAfterSwap: async (pluginId) => {
          const reloaded = await this.plugin.reloadPluginInstances(
            pluginId,
            this.pluginCandidateDirs(pluginId),
            [...this.configs.values()],
          )
          this.invalidateInstalledPluginsCache()
          this.emitChanged()
          void reloaded
        },
      })
      this.invalidateInstalledPluginsCache()
      if (res.ok) this.emitChanged()
      return res
    } catch (err) {
      this.invalidateInstalledPluginsCache()
      throw err
    }
  }

  async runPluginSetup(input: {
    id: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<PluginInstallResult> {
    try {
      const res = await this.requireInstaller().runSetup({
        ...input,
        onReload: async (pluginId) => {
          const reloaded = await this.plugin.reloadPluginInstances(
            pluginId,
            this.pluginCandidateDirs(pluginId),
            [...this.configs.values()],
          )
          return reloaded.length
        },
      })
      this.invalidateInstalledPluginsCache()
      this.emitChanged()
      return res
    } catch (err) {
      this.invalidateInstalledPluginsCache()
      throw err
    }
  }

  async updatePlugin(input: {
    id: string
    source?: string
    ref?: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<PluginInstallResult> {
    try {
      const res = await this.requireInstaller().update({
        ...input,
        onBeforeSwap: async (pluginId) => {
          await this.plugin.stopPluginInstances(pluginId, this.pluginCandidateDirs(pluginId))
        },
        onAfterSwap: async (pluginId) => {
          await this.plugin.reloadPluginInstances(pluginId, this.pluginCandidateDirs(pluginId), [
            ...this.configs.values(),
          ])
          this.invalidateInstalledPluginsCache()
          this.emitChanged()
        },
      })
      this.invalidateInstalledPluginsCache()
      if (res.ok) this.emitChanged()
      return res
    } catch (err) {
      this.invalidateInstalledPluginsCache()
      throw err
    }
  }

  async removePlugin(input: { id: string; force?: boolean }): Promise<PluginRemoveResult> {
    const res = await this.requireInstaller().remove({
      ...input,
      findActiveIntegrations: (pluginId, pluginDir) =>
        this.plugin.findIntegrationsUsingPlugin(pluginId, [
          ...this.pluginCandidateDirs(pluginId),
          pluginDir,
        ]),
    })
    this.invalidateInstalledPluginsCache()
    if (res.ok) this.emitChanged()
    return res
  }

  async reloadPlugin(id: string): Promise<PluginReloadResult> {
    const normalized = this.pluginsDir
      ? resolvePluginEntryDir(this.pluginsDir, id).id
      : validatePluginId(id)
    const integrations = await this.plugin.reloadPluginInstances(
      normalized,
      this.pluginCandidateDirs(normalized),
      [...this.configs.values()],
    )
    this.invalidateInstalledPluginsCache()
    this.emitChanged()
    return {
      ok: true,
      id: normalized,
      reloadedCount: integrations.length,
      integrations,
    }
  }

  async readPluginInstallLog(id: string, opts?: { tailBytes?: number }): Promise<PluginLogsResult> {
    return this.requireInstaller().readInstallLog(id, opts)
  }

  setPublicUrl(url: string): void {
    this.plugin.setPublicUrl(url)
  }

  private checkPluginAuthTarget(
    rawId: string,
  ): { ok: true; id: string } | { ok: false; status: number; error: string; id: string } {
    const id = rawId.trim().toLowerCase()
    const cfg = this.configs.get(id)
    if (!cfg) return { ok: false, status: 404, error: `integration "${id}" not found`, id }
    if (cfg.kind !== 'plugin') {
      return {
        ok: false,
        status: 400,
        error: `integration "${id}" (${cfg.kind}) does not support plugin auth`,
        id,
      }
    }
    return { ok: true, id }
  }

  async beginIntegrationAuth(input: {
    id: string
    mode?: IntegrationAuthMode
  }): Promise<IntegrationAuthBeginResult> {
    const target = this.checkPluginAuthTarget(input.id)
    if (!target.ok)
      return { ok: false, status: target.status, error: target.error, integrationId: target.id }
    return this.plugin.beginAuth(target.id, { mode: input.mode })
  }

  async pollIntegrationAuth(input: {
    id: string
    sessionId: string
  }): Promise<IntegrationAuthPollResult> {
    const target = this.checkPluginAuthTarget(input.id)
    if (!target.ok) {
      return {
        ok: false,
        httpStatus: target.status,
        error: target.error,
        integrationId: target.id,
        sessionId: input.sessionId,
        status: 'error',
      }
    }
    return this.plugin.pollAuth(target.id, input.sessionId)
  }

  async completeIntegrationAuth(input: {
    id: string
    sessionId: string
    code?: string
    state?: string
    error?: string
    errorDescription?: string
    params?: Record<string, string>
  }): Promise<IntegrationAuthCompleteResult> {
    const target = this.checkPluginAuthTarget(input.id)
    if (!target.ok) {
      return {
        ok: false,
        status: target.status,
        error: target.error,
        integrationId: target.id,
        sessionId: input.sessionId,
      }
    }
    return this.plugin.completeAuth(target.id, input)
  }

  handleIntegrationAuthCallback(
    input: IntegrationAuthCallbackInput,
  ): Promise<IntegrationAuthCallbackResult> {
    return this.plugin.handleAuthCallback(input)
  }

  async logoutIntegrationAuth(id: string): Promise<IntegrationAuthLogoutResult> {
    const target = this.checkPluginAuthTarget(id)
    if (!target.ok) {
      return {
        ok: false,
        status: target.status,
        error: target.error,
        integrationId: target.id,
        cleared: false,
      }
    }
    return this.plugin.logoutAuth(target.id)
  }

  list(): RedactedIntegrationView[] {
    return [...this.configs.values()].map((cfg) => this.toRedacted(cfg))
  }

  get(id: string): RedactedIntegrationView | null {
    const cfg = this.configs.get(id)
    return cfg ? this.toRedacted(cfg) : null
  }

  getRaw(id: string): IntegrationConfig | null {
    return this.configs.get(id) ?? null
  }

  async start(): Promise<void> {
    const snapshot = [...this.configs.values()]
    await Promise.all([this.mcp.sync(snapshot), this.plugin.sync(snapshot)])
  }

  async close(): Promise<void> {
    this.invalidateInstalledPluginsCache()
    await Promise.all([this.mcp.close(), this.plugin.close()])
    this.listeners.clear()
  }

  private snapshotHash(configs: Iterable<IntegrationConfig>): string {
    const sorted = [...configs].sort((a, b) => a.id.localeCompare(b.id))
    return JSON.stringify(sorted)
  }

  /** Hot-reloads configs from disk (e.g. fs.watch on mcps.yaml / plugins.yaml), skipping no-op self-writes. */
  async reload(rawConfigs: readonly IntegrationConfig[]): Promise<boolean> {
    const validated = rawConfigs.map((raw) => validateIntegrationConfig(raw))
    if (this.snapshotHash(validated) === this.snapshotHash(this.configs.values())) {
      return false
    }
    const nextMap = new Map<string, IntegrationConfig>()
    for (const cfg of validated) nextMap.set(cfg.id, cfg)
    this.configs = nextMap
    this.invalidateInstalledPluginsCache()
    const snapshot = [...this.configs.values()]
    await Promise.all([this.mcp.sync(snapshot), this.plugin.sync(snapshot)])
    this.invalidateInstalledPluginsCache()
    this.emitChanged()
    return true
  }

  subscribeChanged(fn: () => void): () => void {
    this.listeners.add(fn)
    return () => {
      this.listeners.delete(fn)
    }
  }

  private suppressChangedDepth = 0

  private emitChanged(): void {
    if (this.suppressChangedDepth > 0) return
    for (const fn of this.listeners) {
      try {
        fn()
      } catch (err) {
        this.log?.({
          kind: 'integration.listener_error',
          error: err instanceof Error ? err.message : String(err),
        })
      }
    }
  }

  private matchesPluginDir(value: string, rawDir: string): boolean {
    if (!rawDir || !value) return false
    if (value === rawDir) return true
    if (rawDir.endsWith('/') || rawDir.endsWith('\\')) {
      return value.startsWith(rawDir)
    }
    return value.startsWith(`${rawDir}/`) || value.startsWith(`${rawDir}\\`)
  }

  private findMatchingPluginManifest(
    cfg: IntegrationConfig,
    manifests: readonly InstalledPluginManifest[],
  ): InstalledPluginManifest | undefined {
    if (cfg.kind !== 'plugin' || manifests.length === 0) return undefined
    const cmd = typeof cfg.settings.command === 'string' ? cfg.settings.command : ''
    const args = Array.isArray(cfg.settings.args)
      ? cfg.settings.args.map((a) => String(a))
      : ([] as string[])

    // Priority 1: match by plugin directory path in command or args (supports custom integration IDs).
    for (const manifest of manifests) {
      const dirs: string[] = []
      if (manifest.dir) dirs.push(manifest.dir)
      if (this.pluginsDir) {
        try {
          const { entryDir } = resolvePluginEntryDir(this.pluginsDir, manifest.id)
          if (entryDir && !dirs.includes(entryDir)) dirs.push(entryDir)
        } catch {
          // ignore invalid manifest id
        }
      }
      if (
        dirs.some(
          (dir) =>
            this.matchesPluginDir(cmd, dir) || args.some((a) => this.matchesPluginDir(a, dir)),
        )
      ) {
        return manifest
      }
    }

    // Priority 2: match by integration id or running pluginMeta name.
    const cfgIdLower = cfg.id.trim().toLowerCase()
    const metaNameLower = this.plugin.getStatus(cfg.id).pluginMeta?.name?.trim().toLowerCase()
    for (const manifest of manifests) {
      const manifestIdLower = manifest.id.trim().toLowerCase()
      if (manifestIdLower === cfgIdLower || (metaNameLower && manifestIdLower === metaNameLower)) {
        return manifest
      }
    }
    return undefined
  }

  private async validatePluginSchemaForSave(
    merged: IntegrationConfig,
    clearSecrets?: readonly string[],
    manifests?: readonly InstalledPluginManifest[],
  ): Promise<void> {
    if (merged.kind !== 'plugin') return
    const installed = manifests ?? (await this.installedPlugins())
    const manifest = this.findMatchingPluginManifest(merged, installed)
    if (!manifest?.configSchema?.length) return
    validatePluginConfigAgainstSchema(merged, manifest.configSchema, { clearSecrets })
  }

  async save(
    by: string,
    rawConfig: IntegrationConfig,
    opts?: IntegrationSaveOptions,
  ): Promise<RedactedIntegrationView> {
    const renameFrom = opts?.renameFrom?.trim().toLowerCase() || undefined
    const prev = this.configs.get(renameFrom ?? rawConfig.id.trim().toLowerCase())
    const validated = validateIntegrationConfig(rawConfig)
    const merged = mergePreservingSecrets(prev, validated, opts?.clearSecrets, {
      replaceSecrets: opts?.replaceSecrets,
    })
    await this.validatePluginSchemaForSave(merged, opts?.clearSecrets)
    if (renameFrom && renameFrom !== merged.id && this.configs.has(merged.id)) {
      throw new Error(`integration "${merged.id}" already exists`)
    }
    if (renameFrom && renameFrom !== merged.id) {
      this.configs.delete(renameFrom)
    }
    this.configs.set(merged.id, merged)
    // Persist immediately before async vault/subprocess work so fs.watch reload sees the committed state.
    this.onChanged?.([...this.configs.values()], by)
    if (renameFrom && renameFrom !== merged.id) {
      await this.plugin.renameVaultCredentials(renameFrom, merged.id)
    }
    const snapshot = [...this.configs.values()]
    await Promise.all([this.mcp.sync(snapshot), this.plugin.sync(snapshot)])
    this.emitChanged()
    return this.toRedacted(merged)
  }

  async saveBatch(
    by: string,
    rawConfigs: readonly IntegrationConfig[],
    opts?: IntegrationSaveOptions,
  ): Promise<RedactedIntegrationView[]> {
    if (rawConfigs.length === 0) return []
    const nextConfigs = new Map(this.configs)
    const mergedList: IntegrationConfig[] = []
    let installedManifests: InstalledPluginManifest[] | undefined
    for (const rawConfig of rawConfigs) {
      const validated = validateIntegrationConfig(rawConfig)
      const prev = nextConfigs.get(validated.id)
      const merged = mergePreservingSecrets(prev, validated, opts?.clearSecrets, {
        replaceSecrets: opts?.replaceSecrets,
      })
      if (merged.kind === 'plugin') {
        installedManifests ??= await this.installedPlugins()
        await this.validatePluginSchemaForSave(merged, opts?.clearSecrets, installedManifests)
      }
      nextConfigs.set(merged.id, merged)
      mergedList.push(merged)
    }
    // Persist before committing in-memory state so a persistence failure leaves
    // `this.configs` unchanged and prevents ghost entries from leaking.
    const snapshot = [...nextConfigs.values()]
    this.onChanged?.(snapshot, by)
    this.configs = nextConfigs
    this.suppressChangedDepth++
    try {
      await Promise.all([this.mcp.sync(snapshot), this.plugin.sync(snapshot)])
    } finally {
      this.suppressChangedDepth--
    }
    this.emitChanged()
    return mergedList.map((cfg) => this.toRedacted(cfg))
  }

  async delete(by: string, rawId: string): Promise<boolean> {
    const id = rawId.trim().toLowerCase()
    if (!this.configs.has(id)) return false
    this.configs.delete(id)
    // Persist immediately before async vault/subprocess work so fs.watch reload sees the deletion.
    this.onChanged?.([...this.configs.values()], by)
    await this.plugin.deleteVaultCredentials(id)
    const snapshot = [...this.configs.values()]
    await Promise.all([this.mcp.sync(snapshot), this.plugin.sync(snapshot)])
    this.emitChanged()
    return true
  }

  async testConnection(input: {
    id?: string
    config?: IntegrationConfig
    clearSecrets?: string[]
  }): Promise<IntegrationTestResult> {
    const prev = input.id ? this.configs.get(input.id.trim().toLowerCase()) : undefined
    let target: IntegrationConfig | undefined
    if (input.config) {
      const validated = validateIntegrationConfig(input.config)
      const prevForMerge = prev ?? this.configs.get(validated.id)
      target = mergePreservingSecrets(prevForMerge, validated, input.clearSecrets)
    } else if (prev) {
      target = prev
    }
    if (!target) {
      return { ok: false, summary: 'integration not found or config missing' }
    }
    if (target.kind === 'mcp') return this.mcp.testConnection(target)
    return this.plugin.testConnection(target)
  }

  async syncNow(
    id?: string,
  ): Promise<{ ok: boolean; refreshed: string[]; errors: Record<string, string> }> {
    const snapshot = [...this.configs.values()]
    const targets = id
      ? snapshot.filter((c) => c.id === id && c.enabled && c.kind === 'mcp')
      : snapshot.filter((c) => c.enabled && c.kind === 'mcp')
    const [outcomes] = await Promise.all([
      mapWithConcurrency(
        targets,
        DEFAULT_MCP_DISCOVERY_CONCURRENCY,
        async (
          cfg,
        ): Promise<{ id: string; ok: true } | { id: string; ok: false; error: string }> => {
          try {
            await this.mcp.listTools(cfg.id, { refresh: true })
            return { id: cfg.id, ok: true }
          } catch (e) {
            return { id: cfg.id, ok: false, error: e instanceof Error ? e.message : String(e) }
          }
        },
      ),
      this.plugin.resetAndSync(id, snapshot),
    ])
    const refreshed: string[] = []
    const errors: Record<string, string> = {}
    for (const outcome of outcomes) {
      if (outcome.ok) refreshed.push(outcome.id)
      else errors[outcome.id] = outcome.error
    }
    this.invalidateInstalledPluginsCache()
    this.emitChanged()
    return { ok: Object.keys(errors).length === 0, refreshed, errors }
  }

  async handleWebhook(rawId: string, req: WebhookHttpRequest): Promise<WebhookHttpResponse> {
    const id = rawId.trim().toLowerCase()
    const direct = this.configs.get(id)
    if (direct && direct.kind === 'plugin') {
      return this.plugin.handleWebhook(direct, req)
    }
    // Fallback: route `/webhooks/gitlab` or `/webhooks/github` to the first enabled webhook-capable plugin matching sourceName.
    const fallback = this.plugin.findWebhookPluginBySource(id)
    if (fallback) return this.plugin.handleWebhook(fallback, req)
    return { status: 404, body: { error: `no webhook-capable plugin matching "${id}"` } }
  }

  listMcpTools(id: string, opts?: { refresh?: boolean }): Promise<McpToolInfo[]> {
    return this.mcp.listTools(id, opts)
  }

  callMcpTool(
    id: string,
    toolName: string,
    args: Record<string, unknown>,
    opts?: { readOnly?: boolean; timeoutMs?: number },
  ): Promise<McpCallResult> {
    return this.mcp.callTool(id, toolName, args, opts)
  }

  resolveWorkerMcps(roleMcpIds: readonly string[] | undefined): ExternalMcpServerSpec[] {
    return this.mcp.resolveWorkerSpecs(roleMcpIds)
  }

  resolveDynamicSource(sourceName: string, integrationId?: string): Source<any> | undefined {
    if (integrationId) {
      const cfg = this.configs.get(integrationId.trim().toLowerCase())
      if (cfg?.kind === 'plugin') return this.plugin.resolveDynamicSource(sourceName, integrationId)
    }
    return this.plugin.resolveDynamicSource(sourceName)
  }

  resolveDynamicArtifact(url: string): { threadId: string; url: string } | null {
    return this.plugin.resolveArtifact(url)
  }

  private toRedacted(cfg: IntegrationConfig): RedactedIntegrationView {
    const { settings, secretStatus } = redactIntegrationConfig(cfg)
    const status = cfg.kind === 'mcp' ? this.mcp.getStatus(cfg.id) : this.plugin.getStatus(cfg.id)
    return {
      id: cfg.id,
      kind: cfg.kind,
      name: cfg.name,
      enabled: cfg.enabled,
      settings,
      secretStatus,
      status,
    }
  }
}
