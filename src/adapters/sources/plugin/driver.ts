// Manages `sa-ext/v1` external process plugins: lifecycle sync, handshake,
// 4-layer flood guards + circuit breaker, backoff reconnect, webhooks,
// Credential Vault token injection/refresh, interactive auth RPCs, and dynamic Sources.
import { randomBytes } from 'node:crypto'
import { join } from 'node:path'
import {
  DEFAULT_INTEGRATION_SYNC_CONCURRENCY,
  mapWithConcurrency,
  type IntegrationAuthBeginResult,
  type IntegrationAuthCallbackInput,
  type IntegrationAuthCallbackResult,
  type IntegrationAuthCompleteResult,
  type IntegrationAuthLogoutResult,
  type IntegrationAuthPollResult,
  type IntegrationConfig,
  type IntegrationDriverDescriptor,
  type IntegrationRuntimeStatus,
  type IntegrationTestResult,
  type NormalizedWebhookEvent,
  type PluginDisplayMeta,
  type PluginIntegrationSettings,
  type WebhookHttpRequest,
  type WebhookHttpResponse,
} from '../../../domain/integration.ts'
import type { Source } from '../../../domain/source.ts'
import {
  summarizeVaultRecord,
  type CredentialVault,
  type VaultCredentialSummary,
  type VaultTokenRecord,
} from '../../../domain/vault.ts'
import {
  SA_EXT_PROTOCOL_VERSION,
  parseAuthBeginResult,
  parseAuthCompleteResult,
  parseAuthLogoutResult,
  parseAuthPollResult,
  parseAuthTokensRefreshedParams,
  parseChannelEventParams,
  parseHealthCheckResult,
  parseInitializeResult,
  parseLogParams,
  parseNoticeEmitParams,
  parseStatusUpdateParams,
  parseWebhookHandleResult,
  type PluginAuthMode,
  type PluginCapabilities,
  type PluginChannelEventParams,
  type PluginMetadata,
  type PluginNoticeEmitParams,
  type PluginVaultCredentials,
} from '../../../protocol/extension.ts'
import { redactSensitiveText } from '../../../protocol/text.ts'
import { PluginProcessClient } from './client.ts'
import { PluginGuard, type PluginGuardOptions } from './guards.ts'
import { compileArtifactPatterns, pluginSource, type CompiledArtifactResolver } from './source.ts'

export const PLUGIN_DRIVER_DESCRIPTOR: IntegrationDriverDescriptor = {
  kind: 'plugin',
  displayName: '外置扩展插件 (sa-ext/v1)',
  description:
    '通过标准 stdio JSON-RPC 2.0 协议运行任意语言的外置渠道、事件流或 Webhook 转换插件（零重启热插拔）。',
  modes: ['stream', 'webhook'],
  supportsToolCall: false,
  supportsWebhook: true,
  secretFields: ['env.*', 'secrets.*'],
}

const BACKOFF_STEPS_MS = [2_000, 5_000, 10_000, 30_000]
const HEALTHY_UPTIME_RESET_MS = 30_000
const DEFAULT_AUTH_SESSION_TTL_MS = 10 * 60_000
const AUTH_SESSION_GC_GRACE_MS = 15 * 60_000

export interface PluginDriverOptions {
  publicUrl: string
  hubVersion?: string
  dataRoot?: string
  vault?: CredentialVault
  baseEnv?: NodeJS.ProcessEnv
  guardOpts?: Omit<PluginGuardOptions, 'limits'>
  syncConcurrency?: number
  onChannelEvent?: (
    cfg: IntegrationConfig,
    meta: PluginMetadata,
    ev: PluginChannelEventParams,
  ) => void | Promise<void>
  onNoticeEvent?: (
    cfg: IntegrationConfig,
    ev: NormalizedWebhookEvent,
  ) => { matched: number; disposition: string } | void
  onCircuitOpen?: (cfg: IntegrationConfig, reason: string) => void
  onStatusChanged?: () => void
  log?: (entry: Record<string, unknown>) => void
}

interface PendingAuthSession {
  hubSessionId: string
  pluginSessionId: string
  integrationId: string
  mode: PluginAuthMode
  state?: string
  createdAt: number
  expiresAt: number
  status: 'pending' | 'completed' | 'expired' | 'denied' | 'error'
  message?: string
}

function toPluginCredentials(rec: VaultTokenRecord | null): PluginVaultCredentials | undefined {
  if (!rec) return undefined
  const { updatedAt: _updatedAt, ...rest } = rec
  return Object.keys(rest).length > 0 ? rest : undefined
}

interface ManagedPlugin {
  cfg: IntegrationConfig
  settings: PluginIntegrationSettings
  structuralKey: string
  client?: PluginProcessClient
  guard: PluginGuard
  initialized: boolean
  pluginMeta?: PluginMetadata
  capabilities?: PluginCapabilities
  artifactResolver?: CompiledArtifactResolver
  status: IntegrationRuntimeStatus
  backoffIndex: number
  restartTimer?: NodeJS.Timeout
  healthyTimer?: NodeJS.Timeout
  stopping: boolean
  stopPromise?: Promise<void>
  circuitOpen: boolean
  authRequired: boolean
  setupRequired: boolean
  channelQueue: Promise<void>
}

function structuralKeyOf(settings: PluginIntegrationSettings): string {
  return JSON.stringify({
    command: settings.command,
    args: settings.args ?? [],
    env: settings.env ?? {},
    config: settings.config ?? {},
    secrets: settings.secrets ?? {},
    timeoutMs: settings.timeoutMs,
  })
}

function pluginSecretValues(settings: PluginIntegrationSettings): string[] {
  const out: string[] = []
  if (settings.env) {
    for (const v of Object.values(settings.env)) {
      if (typeof v === 'string' && v.trim()) out.push(v)
    }
  }
  if (settings.secrets) {
    for (const v of Object.values(settings.secrets)) {
      if (typeof v === 'string' && v.trim()) out.push(v)
    }
  }
  return out
}

function mergeDisplay(
  base: PluginDisplayMeta | undefined,
  override: PluginDisplayMeta | undefined,
): PluginDisplayMeta | undefined {
  if (!base && !override) return undefined
  return {
    ...base,
    ...override,
  }
}

function toNormalizedNotice(
  integrationId: string,
  ev: PluginNoticeEmitParams,
): NormalizedWebhookEvent {
  const preset = ev.preset === 'gitlab' || ev.preset === 'github' ? ev.preset : 'generic'
  return {
    integrationId,
    preset,
    eventType: ev.eventType,
    ...(ev.artifactRef ? { artifactRef: ev.artifactRef } : {}),
    ...(ev.threadId ? { threadId: ev.threadId } : {}),
    title: ev.title,
    summary: ev.summary,
    ...(ev.actor ? { actor: ev.actor } : {}),
    ...(ev.merged !== undefined ? { merged: ev.merged } : {}),
    dedupeKey: `ext:${integrationId}:${ev.dedupeKey}`,
    payload: ev.payload ?? {},
  }
}

export class PluginDriverManager {
  private entries = new Map<string, ManagedPlugin>()
  private vaultSummaries = new Map<string, VaultCredentialSummary>()
  private authSessionsById = new Map<string, PendingAuthSession>()
  private authSessionByState = new Map<string, string>()
  private closed = false
  private syncQueue: Promise<void> = Promise.resolve()
  private inflightStops = new Set<Promise<void>>()
  private publicUrl: string
  private readonly hubVersion: string
  private readonly dataRoot?: string
  private readonly vault?: CredentialVault
  private readonly baseEnv?: NodeJS.ProcessEnv
  private readonly guardOpts?: Omit<PluginGuardOptions, 'limits'>
  private readonly syncConcurrency: number
  private readonly onChannelEvent?: PluginDriverOptions['onChannelEvent']
  private readonly onNoticeEvent?: PluginDriverOptions['onNoticeEvent']
  private readonly onCircuitOpen?: PluginDriverOptions['onCircuitOpen']
  private readonly onStatusChanged?: () => void
  private readonly log?: (entry: Record<string, unknown>) => void

  constructor(opts: PluginDriverOptions) {
    this.publicUrl = opts.publicUrl.replace(/\/+$/, '')
    this.hubVersion = opts.hubVersion ?? '0.6'
    this.dataRoot = opts.dataRoot
    this.vault = opts.vault
    this.baseEnv = opts.baseEnv
    this.guardOpts = opts.guardOpts
    this.syncConcurrency = opts.syncConcurrency ?? DEFAULT_INTEGRATION_SYNC_CONCURRENCY
    this.onChannelEvent = opts.onChannelEvent
    this.onNoticeEvent = opts.onNoticeEvent
    this.onCircuitOpen = opts.onCircuitOpen
    this.onStatusChanged = opts.onStatusChanged
    this.log = opts.log
  }

  private runSerializedSync<T>(fn: () => Promise<T>): Promise<T> {
    const prev = this.syncQueue
    let release!: () => void
    this.syncQueue = new Promise<void>((resolve) => {
      release = resolve
    })
    return prev.then(fn).finally(() => {
      release()
    })
  }

  setPublicUrl(url: string): void {
    this.publicUrl = url.replace(/\/+$/, '')
  }

  callbackUrlFor(id: string): string {
    return `${this.publicUrl}/webhooks/${encodeURIComponent(id)}`
  }

  findWebhookPluginBySource(rawSourceName: string): IntegrationConfig | undefined {
    const target = rawSourceName.trim().toLowerCase()
    if (!target) return undefined
    for (const entry of this.entries.values()) {
      if (!entry.cfg.enabled || entry.circuitOpen) continue
      if (entry.capabilities?.webhookTransform !== true) continue
      if (entry.pluginMeta?.sourceName?.toLowerCase() === target) {
        return entry.cfg
      }
    }
    return undefined
  }

  private setVaultSummaryFromRecord(
    id: string,
    record: VaultTokenRecord | null,
  ): VaultCredentialSummary | undefined {
    if (!this.vault) {
      this.vaultSummaries.delete(id)
      return undefined
    }
    const summary = summarizeVaultRecord(record, this.vault.backend)
    if (summary.configured) {
      this.vaultSummaries.set(id, summary)
    } else {
      this.vaultSummaries.delete(id)
    }
    return summary
  }

  private async refreshVaultSummary(id: string): Promise<VaultCredentialSummary | undefined> {
    if (!this.vault) {
      this.vaultSummaries.delete(id)
      return undefined
    }
    try {
      const summary = await this.vault.summarize(id)
      if (summary.configured) {
        this.vaultSummaries.set(id, summary)
      } else {
        this.vaultSummaries.delete(id)
      }
      return summary
    } catch (err) {
      this.log?.({
        kind: 'vault.summarize_error',
        integrationId: id,
        error: err instanceof Error ? err.message : String(err),
      })
      return undefined
    }
  }

  private async loadPluginCredentials(id: string): Promise<PluginVaultCredentials | undefined> {
    if (!this.vault) return undefined
    try {
      const rec = await this.vault.get(id)
      this.setVaultSummaryFromRecord(id, rec)
      return toPluginCredentials(rec)
    } catch (err) {
      this.log?.({
        kind: 'vault.read_error',
        integrationId: id,
        error: err instanceof Error ? err.message : String(err),
      })
      return undefined
    }
  }

  private async persistVaultCredentials(
    id: string,
    credentials: PluginVaultCredentials,
    opts?: { notifySource?: string },
  ): Promise<VaultCredentialSummary | undefined> {
    if (!this.vault) return undefined
    const record: VaultTokenRecord = { ...credentials, updatedAt: Date.now() }
    await this.vault.set(id, record)
    const summary = this.setVaultSummaryFromRecord(id, record)
    this.log?.({
      kind: opts?.notifySource === 'plugin_refresh' ? 'plugin.tokens_refreshed' : 'vault.saved',
      integrationId: id,
      backend: this.vault.backend,
    })
    this.onStatusChanged?.()
    return summary
  }

  async deleteVaultCredentials(rawId: string): Promise<boolean> {
    const id = rawId.trim().toLowerCase()
    this.vaultSummaries.delete(id)
    if (!this.vault) return false
    try {
      const deleted = await this.vault.delete(id)
      this.vaultSummaries.delete(id)
      return deleted
    } catch (err) {
      this.log?.({
        kind: 'vault.delete_error',
        integrationId: id,
        error: err instanceof Error ? err.message : String(err),
      })
      return false
    }
  }

  async renameVaultCredentials(rawFrom: string, rawTo: string): Promise<void> {
    const fromId = rawFrom.trim().toLowerCase()
    const toId = rawTo.trim().toLowerCase()
    if (!this.vault || fromId === toId) return
    const existing = await this.vault.get(fromId)
    if (!existing) return
    const renamed: VaultTokenRecord = { ...existing, updatedAt: Date.now() }
    await this.vault.set(toId, renamed)
    await this.vault.delete(fromId)
    this.vaultSummaries.delete(fromId)
    this.setVaultSummaryFromRecord(toId, renamed)
  }

  private pruneAuthSessions(now = Date.now()): void {
    for (const [hubSessionId, sess] of this.authSessionsById.entries()) {
      const cutoff = Math.max(sess.expiresAt, sess.createdAt) + AUTH_SESSION_GC_GRACE_MS
      if (now > cutoff) {
        if (sess.state) this.authSessionByState.delete(sess.state)
        this.authSessionsById.delete(hubSessionId)
      }
    }
  }

  private async ensureClientForAuth(entry: ManagedPlugin): Promise<PluginProcessClient> {
    if (!entry.cfg.enabled) {
      throw Object.assign(
        new Error(`integration "${entry.cfg.id}" is disabled; enable it before authenticating`),
        { status: 400 },
      )
    }
    if (entry.circuitOpen) {
      throw Object.assign(
        new Error(`integration "${entry.cfg.id}" circuit is open; sync/reset it first`),
        { status: 409 },
      )
    }
    if (entry.client && entry.initialized) {
      return entry.client
    }
    if (entry.restartTimer) {
      clearTimeout(entry.restartTimer)
      entry.restartTimer = undefined
    }
    await this.spawnPlugin(entry)
    if (!entry.client || !entry.initialized) {
      throw Object.assign(
        new Error(`plugin "${entry.cfg.id}" failed to start for authentication`),
        { status: 503 },
      )
    }
    return entry.client
  }

  private async deliverCredentialsAndRecover(
    entry: ManagedPlugin,
    credentials: PluginVaultCredentials,
  ): Promise<void> {
    entry.client?.notify('auth/tokens_updated', { credentials })
    entry.authRequired = false
    entry.backoffIndex = 0
    if (entry.cfg.enabled && !entry.circuitOpen && entry.status.state !== 'connected') {
      await this.stopEntry(entry)
      await this.spawnPlugin(entry)
    }
  }

  async beginAuth(
    rawId: string,
    opts?: { mode?: PluginAuthMode },
  ): Promise<IntegrationAuthBeginResult> {
    this.pruneAuthSessions()
    const id = rawId.trim().toLowerCase()
    const entry = this.entries.get(id)
    if (!entry) {
      return {
        ok: false,
        status: 404,
        error: `plugin integration "${id}" not found`,
        integrationId: id,
      }
    }
    let client: PluginProcessClient
    try {
      client = await this.ensureClientForAuth(entry)
    } catch (err) {
      return {
        ok: false,
        status:
          typeof (err as { status?: unknown }).status === 'number'
            ? (err as { status: number }).status
            : 503,
        error: err instanceof Error ? err.message : String(err),
        integrationId: id,
      }
    }

    const state = randomBytes(24).toString('base64url')
    const redirectUri = `${this.publicUrl}/api/v1/integrations/auth/callback`
    try {
      const raw = await client.request(
        'auth/begin',
        {
          ...(opts?.mode ? { mode: opts.mode } : {}),
          redirectUri,
          state,
        },
        entry.settings.timeoutMs,
      )
      const res = parseAuthBeginResult(raw)
      const now = Date.now()
      const hubSessionId = randomBytes(16).toString('hex')
      const expiresAt = res.expiresAt ?? now + DEFAULT_AUTH_SESSION_TTL_MS
      const session: PendingAuthSession = {
        hubSessionId,
        pluginSessionId: res.sessionId,
        integrationId: id,
        mode: res.mode,
        ...(res.mode === 'browser_redirect' ? { state } : {}),
        createdAt: now,
        expiresAt,
        status: 'pending',
        ...(res.message ? { message: res.message } : {}),
      }
      this.authSessionsById.set(hubSessionId, session)
      if (res.mode === 'browser_redirect') {
        this.authSessionByState.set(state, hubSessionId)
      }
      return {
        ok: true,
        integrationId: id,
        sessionId: hubSessionId,
        mode: res.mode,
        ...(res.verificationUrl ? { verificationUrl: res.verificationUrl } : {}),
        ...(res.verificationUrlComplete
          ? { verificationUrlComplete: res.verificationUrlComplete }
          : {}),
        ...(res.userCode ? { userCode: res.userCode } : {}),
        ...(res.intervalSec !== undefined ? { intervalSec: res.intervalSec } : {}),
        ...(res.authorizationUrl ? { authorizationUrl: res.authorizationUrl, redirectUri } : {}),
        ...(res.loginCommand ? { loginCommand: res.loginCommand } : {}),
        expiresAt,
        ...(res.message ? { message: res.message } : {}),
      }
    } catch (err) {
      return {
        ok: false,
        status:
          typeof (err as { status?: unknown }).status === 'number'
            ? (err as { status: number }).status
            : 400,
        error: err instanceof Error ? err.message : String(err),
        integrationId: id,
      }
    }
  }

  async pollAuth(rawId: string, sessionIdRaw: string): Promise<IntegrationAuthPollResult> {
    this.pruneAuthSessions()
    const id = rawId.trim().toLowerCase()
    const sessionId = sessionIdRaw.trim()
    const session = this.authSessionsById.get(sessionId)
    if (!session || session.integrationId !== id) {
      return {
        ok: false,
        httpStatus: 404,
        error: 'auth session not found',
        integrationId: id,
        sessionId,
        status: 'expired',
      }
    }
    if (session.status !== 'pending') {
      const vault = session.status === 'completed' ? await this.refreshVaultSummary(id) : undefined
      return {
        ok: session.status === 'completed',
        integrationId: id,
        sessionId,
        status: session.status,
        ...(session.message ? { message: session.message } : {}),
        ...(vault ? { vault } : {}),
      }
    }
    if (Date.now() > session.expiresAt) {
      session.status = 'expired'
      if (session.state) this.authSessionByState.delete(session.state)
      session.message = 'auth session expired'
      return {
        ok: false,
        integrationId: id,
        sessionId,
        status: 'expired',
        message: session.message,
      }
    }
    const entry = this.entries.get(id)
    if (!entry) {
      return {
        ok: false,
        httpStatus: 404,
        error: `plugin integration "${id}" not found`,
        integrationId: id,
        sessionId,
        status: 'error',
      }
    }
    let client: PluginProcessClient
    try {
      client = await this.ensureClientForAuth(entry)
    } catch (err) {
      return {
        ok: false,
        httpStatus:
          typeof (err as { status?: unknown }).status === 'number'
            ? (err as { status: number }).status
            : 503,
        error: err instanceof Error ? err.message : String(err),
        integrationId: id,
        sessionId,
        status: 'error',
      }
    }
    try {
      const raw = await client.request(
        'auth/poll',
        { sessionId: session.pluginSessionId },
        entry.settings.timeoutMs,
      )
      const res = parseAuthPollResult(raw)
      if (res.status === 'completed') {
        if (session.state) this.authSessionByState.delete(session.state)
        let vault: VaultCredentialSummary | undefined
        if (res.credentials) {
          vault = await this.persistVaultCredentials(id, res.credentials)
          await this.deliverCredentialsAndRecover(entry, res.credentials)
        } else {
          vault = await this.refreshVaultSummary(id)
        }
        session.status = 'completed'
        if (res.message) session.message = res.message
        return {
          ok: true,
          integrationId: id,
          sessionId,
          status: 'completed',
          ...(res.message ? { message: res.message } : {}),
          ...(vault ? { vault } : {}),
        }
      }
      if (res.status === 'expired' || res.status === 'denied' || res.status === 'error') {
        if (session.state) this.authSessionByState.delete(session.state)
        session.status = res.status
        if (res.message) session.message = res.message
        return {
          ok: false,
          integrationId: id,
          sessionId,
          status: res.status,
          ...(res.message ? { message: res.message } : {}),
        }
      }
      return {
        ok: true,
        integrationId: id,
        sessionId,
        status: 'pending',
        ...(res.intervalSec !== undefined ? { intervalSec: res.intervalSec } : {}),
        ...(res.message ? { message: res.message } : {}),
      }
    } catch (err) {
      return {
        ok: false,
        httpStatus:
          typeof (err as { status?: unknown }).status === 'number'
            ? (err as { status: number }).status
            : 502,
        error: err instanceof Error ? err.message : String(err),
        integrationId: id,
        sessionId,
        status: 'error',
      }
    }
  }

  async completeAuth(
    rawId: string,
    input: {
      sessionId: string
      code?: string
      state?: string
      error?: string
      errorDescription?: string
      params?: Record<string, string>
    },
  ): Promise<IntegrationAuthCompleteResult> {
    this.pruneAuthSessions()
    const id = rawId.trim().toLowerCase()
    const sessionId = input.sessionId.trim()
    const session = this.authSessionsById.get(sessionId)
    if (!session || session.integrationId !== id) {
      return {
        ok: false,
        status: 404,
        error: 'auth session not found',
        integrationId: id,
        sessionId,
      }
    }
    if (Date.now() > session.expiresAt) {
      session.status = 'expired'
      if (session.state) this.authSessionByState.delete(session.state)
      return { ok: false, status: 400, error: 'auth session expired', integrationId: id, sessionId }
    }
    if (session.state) this.authSessionByState.delete(session.state)
    const entry = this.entries.get(id)
    if (!entry) {
      return {
        ok: false,
        status: 404,
        error: `plugin integration "${id}" not found`,
        integrationId: id,
        sessionId,
      }
    }
    let client: PluginProcessClient
    try {
      client = await this.ensureClientForAuth(entry)
    } catch (err) {
      return {
        ok: false,
        status:
          typeof (err as { status?: unknown }).status === 'number'
            ? (err as { status: number }).status
            : 503,
        error: err instanceof Error ? err.message : String(err),
        integrationId: id,
        sessionId,
      }
    }
    try {
      const raw = await client.request(
        'auth/complete',
        {
          sessionId: session.pluginSessionId,
          ...(input.code ? { code: input.code } : {}),
          ...(input.state ? { state: input.state } : {}),
          ...(input.error ? { error: input.error } : {}),
          ...(input.errorDescription ? { errorDescription: input.errorDescription } : {}),
          ...(input.params ? { params: input.params } : {}),
        },
        entry.settings.timeoutMs,
      )
      const res = parseAuthCompleteResult(raw)
      if (!res.ok) {
        session.status = input.error ? 'denied' : 'error'
        session.message = res.message ?? 'authentication failed'
        return {
          ok: false,
          status: 400,
          error: session.message,
          integrationId: id,
          sessionId,
        }
      }
      let vault: VaultCredentialSummary | undefined
      if (res.credentials) {
        vault = await this.persistVaultCredentials(id, res.credentials)
        await this.deliverCredentialsAndRecover(entry, res.credentials)
      } else {
        vault = await this.refreshVaultSummary(id)
      }
      session.status = 'completed'
      if (res.message) session.message = res.message
      return {
        ok: true,
        integrationId: id,
        sessionId,
        ...(res.message ? { message: res.message } : {}),
        ...(vault ? { vault } : {}),
      }
    } catch (err) {
      session.status = 'error'
      const msg = err instanceof Error ? err.message : String(err)
      session.message = msg
      return { ok: false, status: 502, error: msg, integrationId: id, sessionId }
    }
  }

  async handleAuthCallback(
    input: IntegrationAuthCallbackInput,
  ): Promise<IntegrationAuthCallbackResult> {
    this.pruneAuthSessions()
    const state = input.state.trim()
    const hubSessionId = state ? this.authSessionByState.get(state) : undefined
    // Remove state atomically before any await so callbacks are strictly single-use.
    if (state) this.authSessionByState.delete(state)
    const session = hubSessionId ? this.authSessionsById.get(hubSessionId) : undefined
    if (!session || Date.now() > session.expiresAt) {
      if (session) session.status = 'expired'
      return {
        ok: false,
        status: 400,
        title: 'Authorization Link Invalid or Expired',
        message: 'Invalid or expired OAuth state. Please restart sign-in from SuperAgent.',
      }
    }
    if (input.error) {
      await this.completeAuth(session.integrationId, {
        sessionId: session.hubSessionId,
        state,
        error: input.error,
        errorDescription: input.errorDescription,
        params: input.params,
      })
      return {
        ok: false,
        status: 400,
        integrationId: session.integrationId,
        title: 'Authorization Not Completed',
        message: input.errorDescription || input.error,
      }
    }
    if (!input.code) {
      session.status = 'error'
      session.message = 'Missing OAuth authorization code.'
      return {
        ok: false,
        status: 400,
        integrationId: session.integrationId,
        title: 'Missing Authorization Code',
        message: session.message,
      }
    }
    const res = await this.completeAuth(session.integrationId, {
      sessionId: session.hubSessionId,
      code: input.code,
      state,
      params: input.params,
    })
    if (!res.ok) {
      return {
        ok: false,
        status: res.status ?? 400,
        integrationId: session.integrationId,
        title: 'Authorization Failed',
        message: res.error || 'Authentication failed.',
      }
    }
    return {
      ok: true,
      status: 200,
      integrationId: session.integrationId,
      title: 'Authorization Successful',
      message:
        res.message || 'Authorization completed. You can close this tab and return to SuperAgent.',
    }
  }

  async logoutAuth(rawId: string): Promise<IntegrationAuthLogoutResult> {
    return this.runSerializedSync(async () => {
      const id = rawId.trim().toLowerCase()
      if (this.closed) {
        return {
          ok: false,
          status: 503,
          error: 'plugin driver is closed',
          integrationId: id,
          cleared: false,
        }
      }
      const entry = this.entries.get(id)
      if (!entry) {
        return {
          ok: false,
          status: 404,
          error: `plugin integration "${id}" not found`,
          integrationId: id,
          cleared: false,
        }
      }
      let message: string | undefined
      if (entry.client && entry.initialized && !entry.circuitOpen) {
        try {
          const raw = await entry.client.request(
            'auth/logout',
            {},
            Math.min(entry.settings.timeoutMs ?? 10_000, 10_000),
          )
          const parsed = parseAuthLogoutResult(raw)
          message = parsed.message
        } catch {
          // Best effort: plugins may omit auth/logout or already be unauthorized.
        }
      }
      const cleared = await this.deleteVaultCredentials(id)
      entry.client?.notify('auth/tokens_updated', { credentials: null })
      if (!this.closed && entry.cfg.enabled && !entry.circuitOpen) {
        await this.stopEntry(entry)
        if (!this.closed) {
          await this.spawnPlugin(entry)
        }
      }
      if (!this.closed) {
        this.onStatusChanged?.()
      }
      return { ok: true, integrationId: id, cleared, ...(message ? { message } : {}) }
    })
  }

  getStatus(id: string): IntegrationRuntimeStatus {
    const entry = this.entries.get(id)
    if (!entry) return { state: 'idle' }
    const vault = this.vaultSummaries.get(id)
    const hasCallbackUrl = Boolean(this.publicUrl && entry.capabilities?.webhookTransform === true)
    return {
      ...entry.status,
      ...(hasCallbackUrl ? { callbackUrl: this.callbackUrlFor(id) } : {}),
      ...(entry.circuitOpen ? { circuitOpen: true } : {}),
      ...(vault?.configured ? { vault } : {}),
      ...(entry.pluginMeta
        ? {
            pluginMeta: {
              name: entry.pluginMeta.name,
              ...(entry.pluginMeta.version ? { version: entry.pluginMeta.version } : {}),
              sourceName: entry.pluginMeta.sourceName,
              ...(entry.pluginMeta.humanChannel !== undefined
                ? { humanChannel: entry.pluginMeta.humanChannel }
                : {}),
              ...(mergeDisplay(entry.pluginMeta.display, entry.settings.display)
                ? { display: mergeDisplay(entry.pluginMeta.display, entry.settings.display) }
                : {}),
              ...(entry.capabilities
                ? { capabilities: entry.capabilities as Record<string, unknown> }
                : {}),
            },
          }
        : {}),
    }
  }

  async sync(configs: readonly IntegrationConfig[]): Promise<void> {
    return this.runSerializedSync(() => this.syncInternal(configs))
  }

  private async syncInternal(configs: readonly IntegrationConfig[]): Promise<void> {
    if (this.closed) return
    const desired = new Map<string, IntegrationConfig>()
    for (const cfg of configs) {
      if (cfg.kind === 'plugin') desired.set(cfg.id, cfg)
    }

    // Collect removed, disabled, and replaced entries to stop in parallel.
    const toStop: Array<{
      id: string
      entry: ManagedPlugin
      action: 'remove' | 'disable' | 'replace'
      nextCfg?: IntegrationConfig
    }> = []
    for (const [id, entry] of this.entries.entries()) {
      const next = desired.get(id)
      if (!next) {
        toStop.push({ id, entry, action: 'remove' })
        continue
      }
      if (!next.enabled) {
        toStop.push({ id, entry, action: 'disable', nextCfg: next })
        continue
      }
      const nextSettings = next.settings as unknown as PluginIntegrationSettings
      const nextKey = structuralKeyOf(nextSettings)
      if (entry.structuralKey !== nextKey) {
        toStop.push({ id, entry, action: 'replace' })
        continue
      }
      const wasDisabled = entry.status.state === 'disabled'
      if (
        !wasDisabled &&
        !entry.circuitOpen &&
        !entry.authRequired &&
        !entry.setupRequired &&
        !entry.client &&
        !entry.restartTimer
      ) {
        toStop.push({ id, entry, action: 'replace' })
      }
    }

    for (const item of toStop) {
      this.markStoppingSync(item.entry)
    }

    await mapWithConcurrency(toStop, this.syncConcurrency, async (item) => {
      try {
        await this.stopEntry(item.entry)
      } catch (err) {
        this.log?.({
          kind: 'plugin.stop_error',
          integrationId: item.id,
          error: err instanceof Error ? err.message : String(err),
        })
      }
      if (this.closed) return
      if (item.action === 'remove') {
        this.entries.delete(item.id)
        this.vaultSummaries.delete(item.id)
      } else if (item.action === 'disable' && item.nextCfg) {
        const next = item.nextCfg
        item.entry.cfg = next
        item.entry.settings = next.settings as unknown as PluginIntegrationSettings
        item.entry.structuralKey = structuralKeyOf(item.entry.settings)
        item.entry.circuitOpen = false
        item.entry.authRequired = false
        item.entry.setupRequired = false
        item.entry.guard.reset()
        item.entry.status = { state: 'disabled' }
      }
    })
    if (this.closed) return

    // Prepare disabled, in-place updated, and newly started/restarted enabled plugins.
    const toSpawn: ManagedPlugin[] = []
    for (const cfg of desired.values()) {
      const settings = cfg.settings as unknown as PluginIntegrationSettings
      const key = structuralKeyOf(settings)
      const existing = this.entries.get(cfg.id)
      if (!cfg.enabled) {
        if (!existing) {
          this.entries.set(cfg.id, {
            cfg,
            settings,
            structuralKey: key,
            guard: new PluginGuard({ ...this.guardOpts, limits: settings.policy?.rateLimit }),
            initialized: false,
            status: { state: 'disabled' },
            backoffIndex: 0,
            stopping: false,
            circuitOpen: false,
            authRequired: false,
            setupRequired: false,
            channelQueue: Promise.resolve(),
          })
        }
        continue
      }

      if (existing && existing.structuralKey === key) {
        const wasDisabled = existing.status.state === 'disabled'
        existing.cfg = cfg
        existing.settings = settings
        existing.guard.updateLimits(settings.policy?.rateLimit)
        if (wasDisabled) {
          existing.circuitOpen = false
          existing.authRequired = false
          existing.setupRequired = false
          existing.guard.reset()
          toSpawn.push(existing)
          continue
        }
        if (
          existing.circuitOpen ||
          existing.authRequired ||
          existing.setupRequired ||
          existing.client ||
          existing.restartTimer
        ) {
          continue
        }
      }

      const entry: ManagedPlugin = {
        cfg,
        settings,
        structuralKey: key,
        guard: new PluginGuard({ ...this.guardOpts, limits: settings.policy?.rateLimit }),
        initialized: false,
        status: { state: 'idle', lastCheckedAt: Date.now() },
        backoffIndex: 0,
        stopping: false,
        circuitOpen: false,
        authRequired: false,
        setupRequired: false,
        channelQueue: Promise.resolve(),
      }
      this.entries.set(cfg.id, entry)
      toSpawn.push(entry)
    }

    // Spawn and initialize enabled plugins in parallel with bounded concurrency and error isolation.
    const spawnedIds = new Set<string>()
    await mapWithConcurrency(toSpawn, this.syncConcurrency, async (entry) => {
      spawnedIds.add(entry.cfg.id)
      try {
        await this.spawnPlugin(entry)
      } catch (err) {
        if (this.closed || entry.stopping || entry.circuitOpen) return
        const msg = err instanceof Error ? err.message : String(err)
        entry.status = { state: 'error', lastError: msg, lastCheckedAt: Date.now() }
        this.log?.({ kind: 'plugin.init_error', integrationId: entry.cfg.id, error: msg })
        this.onStatusChanged?.()
      }
    })
    if (this.closed) return

    // Skip redundant vault summary refreshes for plugins already spawned in this pass.
    const idsToRefresh = [...desired.keys()].filter((id) => !spawnedIds.has(id))
    await mapWithConcurrency(idsToRefresh, this.syncConcurrency, async (id) => {
      await this.refreshVaultSummary(id)
    })
    if (this.closed) return
    this.onStatusChanged?.()
  }

  async resetAndSync(id: string | undefined, configs: readonly IntegrationConfig[]): Promise<void> {
    return this.runSerializedSync(async () => {
      if (this.closed) return
      if (id) {
        const entry = this.entries.get(id)
        if (entry) {
          entry.circuitOpen = false
          entry.authRequired = false
          entry.setupRequired = false
          entry.guard.reset()
          entry.backoffIndex = 0
          await this.stopEntry(entry)
          if (this.closed) return
          if (entry.cfg.enabled) {
            await this.spawnPlugin(entry)
          }
        }
      } else {
        const toReset: ManagedPlugin[] = []
        for (const entry of this.entries.values()) {
          if (
            entry.circuitOpen ||
            entry.setupRequired ||
            entry.authRequired ||
            entry.status.state === 'error'
          ) {
            entry.circuitOpen = false
            entry.authRequired = false
            entry.setupRequired = false
            entry.guard.reset()
            entry.backoffIndex = 0
            this.markStoppingSync(entry)
            toReset.push(entry)
          }
        }
        await mapWithConcurrency(toReset, this.syncConcurrency, async (entry) => {
          try {
            await this.stopEntry(entry)
          } catch (err) {
            this.log?.({
              kind: 'plugin.stop_error',
              integrationId: entry.cfg.id,
              error: err instanceof Error ? err.message : String(err),
            })
          }
        })
      }
      if (this.closed) return
      await this.syncInternal(configs)
    })
  }

  private matchesPlugin(entry: ManagedPlugin, pluginId: string, dirs: readonly string[]): boolean {
    const idLower = pluginId.trim().toLowerCase()
    if (entry.pluginMeta?.name?.trim().toLowerCase() === idLower) return true
    const cmd = entry.settings.command ?? ''
    const args = entry.settings.args ?? []
    for (const rawDir of dirs) {
      if (!rawDir) continue
      const prefix = rawDir.endsWith('/') || rawDir.endsWith('\\') ? rawDir : `${rawDir}/`
      if (cmd === rawDir || cmd.startsWith(prefix)) return true
      if (args.some((a) => a === rawDir || a.startsWith(prefix))) return true
    }
    return false
  }

  findIntegrationsUsingPlugin(pluginId: string, dirs: readonly string[]): string[] {
    const out: string[] = []
    for (const entry of this.entries.values()) {
      if (this.matchesPlugin(entry, pluginId, dirs)) out.push(entry.cfg.id)
    }
    return out
  }

  async stopPluginInstances(pluginId: string, dirs: readonly string[]): Promise<string[]> {
    return this.runSerializedSync(async () => {
      if (this.closed) return []
      const matched: ManagedPlugin[] = []
      for (const entry of this.entries.values()) {
        if (!this.matchesPlugin(entry, pluginId, dirs)) continue
        this.markStoppingSync(entry)
        matched.push(entry)
      }
      await mapWithConcurrency(matched, this.syncConcurrency, async (entry) => {
        try {
          await this.stopEntry(entry)
        } catch (err) {
          this.log?.({
            kind: 'plugin.stop_error',
            integrationId: entry.cfg.id,
            error: err instanceof Error ? err.message : String(err),
          })
        }
      })
      if (this.closed) return []
      const stopped = matched.map((e) => e.cfg.id)
      if (stopped.length > 0) this.onStatusChanged?.()
      return stopped
    })
  }

  async reloadPluginInstances(
    pluginId: string,
    dirs: readonly string[],
    configs: readonly IntegrationConfig[],
  ): Promise<string[]> {
    return this.runSerializedSync(async () => {
      if (this.closed) return []
      const matched: ManagedPlugin[] = []
      for (const entry of this.entries.values()) {
        if (!this.matchesPlugin(entry, pluginId, dirs)) continue
        this.markStoppingSync(entry)
        matched.push(entry)
        entry.circuitOpen = false
        entry.authRequired = false
        entry.setupRequired = false
        entry.guard.reset()
        entry.backoffIndex = 0
      }
      await mapWithConcurrency(matched, this.syncConcurrency, async (entry) => {
        try {
          await this.stopEntry(entry)
        } catch (err) {
          this.log?.({
            kind: 'plugin.stop_error',
            integrationId: entry.cfg.id,
            error: err instanceof Error ? err.message : String(err),
          })
        }
      })
      if (this.closed) return []
      await this.syncInternal(configs)
      if (this.closed) return []
      this.onStatusChanged?.()
      return matched.map((e) => e.cfg.id)
    })
  }

  async testConnection(cfg: IntegrationConfig): Promise<IntegrationTestResult> {
    const settings = cfg.settings as unknown as PluginIntegrationSettings
    const key = structuralKeyOf(settings)
    const existing = this.entries.get(cfg.id)
    if (
      existing &&
      existing.structuralKey === key &&
      existing.client &&
      existing.initialized &&
      !existing.circuitOpen
    ) {
      try {
        const res = parseHealthCheckResult(
          await existing.client.request('health/check', {}, settings.timeoutMs),
        )
        const hasCallbackUrl = Boolean(
          this.publicUrl && existing.capabilities?.webhookTransform === true,
        )
        return {
          ok: res.ok,
          summary: res.summary,
          ...(hasCallbackUrl ? { callbackUrl: this.callbackUrlFor(cfg.id) } : {}),
          details: {
            plugin: existing.pluginMeta,
            ...(res.state ? { state: res.state } : {}),
            ...(res.remediation ? { remediation: res.remediation } : {}),
            ...(res.details ?? {}),
          },
        }
      } catch (err) {
        const msg = redactSensitiveText(
          err instanceof Error ? err.message : String(err),
          pluginSecretValues(settings),
        )
        return { ok: false, summary: msg }
      }
    }

    const credentials = await this.loadPluginCredentials(cfg.id)
    const tempClient = new PluginProcessClient({
      integrationId: cfg.id,
      settings,
      dataDir: this.dataRoot ? join(this.dataRoot, cfg.id) : undefined,
      baseEnv: this.baseEnv,
    })
    try {
      tempClient.start()
      const initRes = parseInitializeResult(
        await tempClient.request(
          'initialize',
          {
            protocolVersion: SA_EXT_PROTOCOL_VERSION,
            integrationId: cfg.id,
            hub: { version: this.hubVersion, publicUrl: this.publicUrl },
            config: settings.config ?? {},
            ...(settings.secrets ? { secrets: settings.secrets } : {}),
            ...(credentials ? { credentials } : {}),
            dryRun: true,
          },
          settings.timeoutMs,
        ),
      )
      const health = parseHealthCheckResult(
        await tempClient.request('health/check', {}, settings.timeoutMs),
      )
      const hasCallbackUrl = Boolean(
        this.publicUrl && initRes.capabilities.webhookTransform === true,
      )
      return {
        ok: health.ok,
        summary: health.summary,
        ...(hasCallbackUrl ? { callbackUrl: this.callbackUrlFor(cfg.id) } : {}),
        details: {
          plugin: initRes.plugin,
          capabilities: initRes.capabilities,
          ...(health.state ? { state: health.state } : {}),
          ...(health.remediation ? { remediation: health.remediation } : {}),
          ...(health.details ?? {}),
        },
      }
    } catch (err) {
      const stderr = tempClient.stderrTail
      const msg = redactSensitiveText(
        err instanceof Error ? err.message : String(err),
        pluginSecretValues(settings),
      )
      return {
        ok: false,
        summary: `${msg}${stderr ? ` (${stderr.slice(-200)})` : ''}`,
      }
    } finally {
      await tempClient.close('test_done')
    }
  }

  async sendChannelReply(
    integrationId: string,
    pluginAddress: Record<string, unknown>,
    body: string,
  ): Promise<{ externalMessageId?: string } | void> {
    const entry = this.entries.get(integrationId)
    if (!entry || !entry.cfg.enabled) {
      throw Object.assign(
        new Error(`plugin integration "${integrationId}" is missing or disabled`),
        {
          status: 400,
          transient: false,
        },
      )
    }
    if (!entry.client || !entry.initialized || entry.circuitOpen) {
      throw Object.assign(new Error(`plugin integration "${integrationId}" is not connected`), {
        status: 503,
        transient: true,
      })
    }
    const ch = entry.capabilities?.channel
    if (ch === false || (ch && ch.outbound === false)) {
      throw Object.assign(
        new Error(`plugin integration "${integrationId}" does not support outbound channel/send`),
        {
          status: 400,
          transient: false,
        },
      )
    }
    const raw = await entry.client.request(
      'channel/send',
      { address: pluginAddress, body },
      entry.settings.timeoutMs,
    )
    if (raw && typeof raw === 'object' && !Array.isArray(raw)) {
      const extId = (raw as Record<string, unknown>).externalMessageId
      if (typeof extId === 'string' && extId.trim()) {
        return { externalMessageId: extId.trim() }
      }
    }
  }

  async handleWebhook(
    cfg: IntegrationConfig,
    req: WebhookHttpRequest,
  ): Promise<WebhookHttpResponse> {
    const entry = this.entries.get(cfg.id)
    if (!entry || !entry.cfg.enabled) {
      return { status: 404, body: { error: `plugin integration "${cfg.id}" not enabled` } }
    }
    if (!entry.client || !entry.initialized || entry.circuitOpen) {
      return { status: 503, body: { error: `plugin integration "${cfg.id}" not connected` } }
    }
    if (entry.capabilities?.webhookTransform !== true) {
      return {
        status: 404,
        body: { error: `plugin integration "${cfg.id}" does not enable webhookTransform` },
      }
    }
    try {
      const raw = await entry.client.request(
        'webhook/handle',
        {
          method: req.method,
          headers: req.headers,
          bodyBase64: req.rawBody.toString('base64'),
          ...(req.path ? { path: req.path } : {}),
        },
        entry.settings.timeoutMs,
      )
      const res = parseWebhookHandleResult(raw)
      for (const n of res.notices ?? []) {
        this.dispatchNotice(entry, n)
        if (entry.circuitOpen) break
      }
      if (!entry.circuitOpen && (res.channelEvents?.length ?? 0) > 0) {
        for (const ev of res.channelEvents!) {
          this.dispatchChannelEvent(entry, ev)
          if (entry.circuitOpen) break
        }
        await entry.channelQueue
      }
      return { status: res.status, body: res.body }
    } catch (err) {
      return { status: 502, body: { error: err instanceof Error ? err.message : String(err) } }
    }
  }

  resolveDynamicSource(sourceName: string, integrationId?: string): Source<any> | undefined {
    const lower = sourceName.trim().toLowerCase()
    if (integrationId) {
      const target = this.entries.get(integrationId.trim().toLowerCase())
      if (!target || target.pluginMeta?.sourceName !== lower) return undefined
      return this.buildDynamicSource(target)
    }
    for (const entry of this.entries.values()) {
      if (entry.pluginMeta?.sourceName !== lower) continue
      return this.buildDynamicSource(entry)
    }
    return undefined
  }

  private buildDynamicSource(entry: ManagedPlugin): Source<any> {
    const display = mergeDisplay(entry.pluginMeta!.display, entry.settings.display)
    const ch = entry.capabilities?.channel
    return pluginSource({
      sourceName: entry.pluginMeta!.sourceName,
      displayLabel: display?.label ?? entry.cfg.name,
      humanChannel: entry.pluginMeta!.humanChannel ?? true,
      supportsStructuredQuestion: Boolean(
        ch && typeof ch === 'object' && ch.supportsStructuredQuestion,
      ),
      sendReply: (integrationId, pluginAddress, body) =>
        this.sendChannelReply(integrationId, pluginAddress, body),
      resolveArtifact: (url) => this.resolveArtifact(url),
    })
  }

  resolveArtifact(url: string): { threadId: string; url: string } | null {
    for (const entry of this.entries.values()) {
      if (!entry.cfg.enabled || !entry.artifactResolver) continue
      const found = entry.artifactResolver.resolve(url)
      if (found) return found
    }
    return null
  }

  async close(): Promise<void> {
    this.closed = true
    // Immediately stop active entries so hung handshakes/RPCs abort without waiting for timeoutMs.
    await Promise.all([...this.entries.values()].map((entry) => this.stopEntry(entry)))
    // Wait for any in-flight serialized lifecycle operations (sync/reset/stop/reload/logout) to unwind.
    await this.syncQueue.catch(() => {})
    // Stop any entries touched while unwinding and drain all in-flight child process closes.
    await Promise.all([
      ...[...this.entries.values()].map((entry) => this.stopEntry(entry)),
      ...this.inflightStops,
    ])
    while (this.inflightStops.size > 0) {
      await Promise.all([...this.inflightStops])
    }
    this.entries.clear()
  }

  private async spawnPlugin(entry: ManagedPlugin): Promise<void> {
    if (this.closed || entry.stopping || entry.circuitOpen) return
    const credentials = await this.loadPluginCredentials(entry.cfg.id)
    if (this.closed || entry.stopping || entry.circuitOpen) return
    entry.initialized = false
    const client = new PluginProcessClient({
      integrationId: entry.cfg.id,
      settings: entry.settings,
      dataDir: this.dataRoot ? join(this.dataRoot, entry.cfg.id) : undefined,
      baseEnv: this.baseEnv,
      onNotification: (method, params) => this.handleNotification(entry, method, params),
      onProtocolError: (reason) => this.handleProtocolError(entry, reason),
      onExit: (info) => this.handleExit(entry, client, info),
    })
    entry.client = client
    entry.status = { ...entry.status, state: 'idle', lastCheckedAt: Date.now() }

    try {
      client.start()
      const initRaw = await client.request(
        'initialize',
        {
          protocolVersion: SA_EXT_PROTOCOL_VERSION,
          integrationId: entry.cfg.id,
          hub: { version: this.hubVersion, publicUrl: this.publicUrl },
          config: entry.settings.config ?? {},
          ...(entry.settings.secrets ? { secrets: entry.settings.secrets } : {}),
          ...(credentials ? { credentials } : {}),
        },
        entry.settings.timeoutMs,
      )
      if (this.closed || entry.stopping || entry.circuitOpen || entry.client !== client) {
        await this.trackClientClose(client, 'aborted')
        return
      }
      const init = parseInitializeResult(initRaw)
      entry.pluginMeta = init.plugin
      entry.capabilities = init.capabilities
      entry.artifactResolver = compileArtifactPatterns(
        entry.cfg.id,
        init.capabilities.artifactPatterns,
        this.log,
      )
      entry.initialized = true
      entry.authRequired = false
      entry.setupRequired = false
      entry.status = {
        state: 'connected',
        lastCheckedAt: Date.now(),
      }
      client.notify('initialized', {})
      if (entry.healthyTimer) clearTimeout(entry.healthyTimer)
      entry.healthyTimer = setTimeout(() => {
        if (entry.client === client && entry.initialized && !entry.circuitOpen) {
          entry.backoffIndex = 0
        }
      }, HEALTHY_UPTIME_RESET_MS)
      entry.healthyTimer.unref()
      this.onStatusChanged?.()
    } catch (err) {
      if (this.closed || entry.stopping || entry.circuitOpen || entry.client !== client) return
      const msg = err instanceof Error ? err.message : String(err)
      entry.status = { state: 'error', lastError: msg, lastCheckedAt: Date.now() }
      this.log?.({ kind: 'plugin.init_error', integrationId: entry.cfg.id, error: msg })
      this.onStatusChanged?.()
      await this.trackClientClose(client, 'init_failed')
      if (entry.client === client) {
        entry.client = undefined
        this.scheduleReconnect(entry)
      }
    }
  }

  private handleNotification(entry: ManagedPlugin, method: string, params: unknown): void {
    if (this.closed || entry.stopping || entry.circuitOpen) return
    try {
      if (method === 'channel/event') {
        const ch = entry.capabilities?.channel
        if (ch === false || (ch && ch.inbound === false)) {
          this.handleProtocolError(entry, 'unexpected_channel_event')
          return
        }
        const ev = parseChannelEventParams(params)
        this.dispatchChannelEvent(entry, ev)
        return
      }
      if (method === 'notice/emit') {
        if (entry.capabilities?.notices !== true) {
          this.handleProtocolError(entry, 'unexpected_notice_emit')
          return
        }
        const ev = parseNoticeEmitParams(params)
        this.dispatchNotice(entry, ev)
        return
      }
      if (method === 'status/update') {
        const upd = parseStatusUpdateParams(params)
        if (upd.state === 'auth_required') {
          entry.authRequired = true
          entry.setupRequired = false
        } else if (upd.state === 'setup_required') {
          entry.setupRequired = true
          entry.authRequired = false
        } else {
          entry.authRequired = false
          entry.setupRequired = false
        }
        const needsUserAction =
          upd.state === 'error' || upd.state === 'auth_required' || upd.state === 'setup_required'
        entry.status = {
          ...entry.status,
          state: upd.state,
          lastCheckedAt: Date.now(),
          ...(needsUserAction
            ? {
                detail: undefined,
                lastError: upd.detail ?? upd.remediation?.summary ?? upd.state,
                ...(upd.remediation
                  ? { remediation: upd.remediation }
                  : { remediation: undefined }),
              }
            : {
                detail: upd.detail,
                lastError: undefined,
                remediation: undefined,
              }),
        }
        this.onStatusChanged?.()
        return
      }
      if (method === 'auth/tokens_refreshed') {
        const parsed = parseAuthTokensRefreshedParams(params)
        void this.persistVaultCredentials(entry.cfg.id, parsed.credentials, {
          notifySource: 'plugin_refresh',
        }).catch((err) => {
          this.log?.({
            kind: 'vault.write_error',
            integrationId: entry.cfg.id,
            error: err instanceof Error ? err.message : String(err),
          })
        })
        return
      }
      if (method === 'log') {
        const logEntry = parseLogParams(params)
        this.log?.({
          kind: 'plugin.log',
          integrationId: entry.cfg.id,
          level: logEntry.level,
          msg: logEntry.msg,
          ...(logEntry.data ? { data: logEntry.data } : {}),
        })
        return
      }
    } catch (err) {
      this.handleProtocolError(entry, err instanceof Error ? err.message : 'malformed_notification')
    }
  }

  private dispatchChannelEvent(entry: ManagedPlugin, ev: PluginChannelEventParams): void {
    if (this.closed || entry.stopping || entry.circuitOpen || !entry.pluginMeta) return
    const decision = entry.guard.checkChannelEvent(ev.eventId)
    if (typeof decision === 'object' && decision.action === 'trip_circuit') {
      void this.tripCircuit(entry, decision.reason)
      return
    }
    if (decision === 'duplicate') return
    if (decision === 'rate_limited' || decision === 'eval_budget_exceeded') {
      this.maybeLogRateLimit(entry, decision)
      return
    }
    const handler = this.onChannelEvent
    if (!handler) return
    const cfg = entry.cfg
    const meta = entry.pluginMeta
    entry.channelQueue = entry.channelQueue
      .then(async () => {
        if (this.closed || entry.stopping || entry.circuitOpen) return
        await handler(cfg, meta, ev)
      })
      .catch((err) => {
        this.log?.({
          kind: 'plugin.channel_event_error',
          integrationId: cfg.id,
          eventId: ev.eventId,
          error: err instanceof Error ? err.message : String(err),
        })
      })
  }

  private dispatchNotice(entry: ManagedPlugin, ev: PluginNoticeEmitParams): void {
    const decision = entry.guard.checkNotice(ev.dedupeKey)
    if (typeof decision === 'object' && decision.action === 'trip_circuit') {
      void this.tripCircuit(entry, decision.reason)
      return
    }
    if (decision === 'duplicate') return
    if (decision === 'rate_limited' || decision === 'eval_budget_exceeded') {
      this.maybeLogRateLimit(entry, decision)
      return
    }
    this.onNoticeEvent?.(entry.cfg, toNormalizedNotice(entry.cfg.id, ev))
  }

  private maybeLogRateLimit(entry: ManagedPlugin, reason: string): void {
    const check = entry.guard.shouldEmitRateLimitLog()
    if (check.emit) {
      this.log?.({
        kind: 'plugin.rate_limited',
        integrationId: entry.cfg.id,
        reason,
        suppressed: check.suppressed,
      })
    }
  }

  private handleProtocolError(entry: ManagedPlugin, reason: string): void {
    if (entry.circuitOpen) return
    this.log?.({ kind: 'plugin.protocol_error', integrationId: entry.cfg.id, reason })
    const res = entry.guard.recordProtocolError(reason)
    if (res.tripped) {
      void this.tripCircuit(entry, res.reason ?? reason)
    }
  }

  private async tripCircuit(entry: ManagedPlugin, reason: string): Promise<void> {
    if (entry.circuitOpen) return
    entry.circuitOpen = true
    entry.status = {
      ...entry.status,
      state: 'error',
      circuitOpen: true,
      lastError: `circuit_open: ${reason}`,
      lastCheckedAt: Date.now(),
    }
    this.log?.({ kind: 'plugin.circuit_open', integrationId: entry.cfg.id, reason })
    this.onStatusChanged?.()
    this.onCircuitOpen?.(entry.cfg, reason)
    await this.stopEntry(entry, { preserveCircuitOpen: true })
  }

  private handleExit(
    entry: ManagedPlugin,
    client: PluginProcessClient,
    info: { code: number | null; signal: NodeJS.Signals | null; stderr: string },
  ): void {
    if (entry.client !== client) return
    entry.client = undefined
    entry.initialized = false
    if (entry.healthyTimer) {
      clearTimeout(entry.healthyTimer)
      entry.healthyTimer = undefined
    }
    if (this.closed || entry.stopping || entry.circuitOpen) return
    if (entry.authRequired || entry.setupRequired) {
      this.onStatusChanged?.()
      return
    }
    const detail = info.stderr ? `: ${info.stderr.slice(-200)}` : ''
    entry.status = {
      ...entry.status,
      state: 'error',
      lastError: `exited (code=${info.code ?? 'null'}, signal=${info.signal ?? 'null'})${detail}`,
      lastCheckedAt: Date.now(),
    }
    this.log?.({
      kind: 'plugin.exited',
      integrationId: entry.cfg.id,
      code: info.code,
      signal: info.signal,
    })
    this.onStatusChanged?.()
    this.scheduleReconnect(entry)
  }

  private scheduleReconnect(entry: ManagedPlugin): void {
    if (
      this.closed ||
      entry.stopping ||
      entry.circuitOpen ||
      entry.authRequired ||
      entry.setupRequired ||
      entry.restartTimer
    ) {
      return
    }
    const delay = BACKOFF_STEPS_MS[Math.min(entry.backoffIndex, BACKOFF_STEPS_MS.length - 1)]
    entry.backoffIndex += 1
    entry.restartTimer = setTimeout(() => {
      entry.restartTimer = undefined
      if (
        !this.closed &&
        !entry.stopping &&
        !entry.circuitOpen &&
        !entry.authRequired &&
        entry.cfg.enabled
      ) {
        void this.spawnPlugin(entry)
      }
    }, delay)
    entry.restartTimer.unref()
  }

  private markStoppingSync(entry: ManagedPlugin): void {
    entry.stopping = true
    if (entry.restartTimer) {
      clearTimeout(entry.restartTimer)
      entry.restartTimer = undefined
    }
    if (entry.healthyTimer) {
      clearTimeout(entry.healthyTimer)
      entry.healthyTimer = undefined
    }
  }

  private trackClientClose(client: PluginProcessClient, reason: string): Promise<void> {
    const closing = client.close(reason).catch(() => {})
    this.inflightStops.add(closing)
    return closing.finally(() => {
      this.inflightStops.delete(closing)
    })
  }

  private async stopEntry(
    entry: ManagedPlugin,
    opts?: { preserveCircuitOpen?: boolean },
  ): Promise<void> {
    this.markStoppingSync(entry)
    const client = entry.client
    entry.client = undefined
    entry.initialized = false

    const prevStop = entry.stopPromise
    const stopTask = (async () => {
      const pending: Promise<void>[] = []
      if (prevStop) pending.push(prevStop)
      if (client) {
        pending.push(
          this.trackClientClose(client, opts?.preserveCircuitOpen ? 'circuit_open' : 'stopped'),
        )
      }
      pending.push(entry.channelQueue)
      if (pending.length > 0) {
        await Promise.all(pending)
      }
    })()

    entry.stopPromise = stopTask
    this.inflightStops.add(stopTask)
    try {
      await stopTask
    } finally {
      this.inflightStops.delete(stopTask)
      if (entry.stopPromise === stopTask) {
        entry.stopPromise = undefined
        entry.stopping = false
      }
    }
  }
}
