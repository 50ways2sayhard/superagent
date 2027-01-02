// Source-neutral external integration, MCP, webhook, and session-target contracts.
// Zero internal imports so every layer (config, hub, adapters, api, server) can share them.
import type { VaultCredentialSummary } from './vault.ts'

export type SessionTarget =
  | { kind: 'main' }
  | { kind: 'plan'; planId: number }
  | { kind: 'ticket'; ticketId: string }

export type IntegrationKind = 'mcp' | 'plugin'

export interface PluginDisplayMeta {
  label?: string
  avatar?: string
  accentColor?: string
}

export type PluginConfigFieldType =
  | 'string'
  | 'number'
  | 'boolean'
  | 'enum'
  | 'string_list'
  | 'secret'
  | 'kv'

export interface PluginConfigFieldOption {
  value: string
  label?: string
}

export type PluginConfigScalar = string | number | boolean

export interface PluginConfigFieldCondition {
  equals?: PluginConfigScalar
  notEquals?: PluginConfigScalar
  in?: PluginConfigScalar[]
  notIn?: PluginConfigScalar[]
}

export type PluginConfigFieldPredicate = Record<string, PluginConfigFieldCondition>

export interface PluginConfigFieldSchema {
  key: string
  label: string
  type: PluginConfigFieldType
  required?: boolean
  description?: string
  placeholder?: string
  defaultValue?: unknown
  options?: PluginConfigFieldOption[]
  section?: 'basic' | 'advanced'
  visibleWhen?: PluginConfigFieldPredicate
  requiredWhen?: PluginConfigFieldPredicate
}

export function evaluatePluginConfigCondition(
  condition: PluginConfigFieldCondition,
  actual: unknown,
): boolean {
  if (condition.equals !== undefined && actual !== condition.equals) {
    return false
  }
  if (condition.notEquals !== undefined && actual === condition.notEquals) {
    return false
  }
  if (condition.in !== undefined && !condition.in.some((v) => v === actual)) {
    return false
  }
  if (condition.notIn !== undefined && condition.notIn.some((v) => v === actual)) {
    return false
  }
  return true
}

export function evaluatePluginConfigPredicate(
  predicate: PluginConfigFieldPredicate | undefined,
  values: Readonly<Record<string, unknown>>,
): boolean {
  if (!predicate) return true
  for (const [key, condition] of Object.entries(predicate)) {
    const actual = Object.hasOwn(values, key) ? values[key] : undefined
    if (!evaluatePluginConfigCondition(condition, actual)) {
      return false
    }
  }
  return true
}

export interface PluginRemediation {
  missing?: string[]
  installCommand?: string
  loginCommand?: string
  docUrl?: string
  summary?: string
}

export interface PluginRequirements {
  protocol?: string
  hub?: string
  os?: string[]
}

export interface PluginPrerequisiteInstallSpec {
  darwin?: string
  linux?: string
  win32?: string
  default?: string
  manualUrl?: string
}

export interface PluginPrerequisiteSpec {
  id: string
  label: string
  kind: 'binary' | 'runtime'
  command: string
  checkArgs?: string[]
  versionRegex?: string
  minVersion?: string
  optional?: boolean
  install?: PluginPrerequisiteInstallSpec
}

export interface PluginPrerequisiteStatus {
  id: string
  label: string
  kind: 'binary' | 'runtime'
  command: string
  optional?: boolean
  status: 'ok' | 'missing' | 'version_mismatch' | 'error'
  resolvedPath?: string
  detectedVersion?: string
  minVersion?: string
  installCommand?: string
  manualUrl?: string
  detail?: string
}

export interface PluginSetupStepSpec {
  label: string
  command: string
  args?: string[]
  timeoutSec?: number
}

export interface PluginSetupSpec {
  steps: PluginSetupStepSpec[]
}

export interface PluginAuthManifestSpec {
  mode: 'external_cli' | 'device_code' | 'browser_redirect' | 'none'
  loginCommand?: string
  description?: string
}

export interface PluginInstallMetadata {
  mode: 'managed' | 'link'
  sourceDir?: string
  source?: string
  version?: string
  checksum?: string
  installedAt?: number
  updatedAt?: number
}

export interface InstalledPluginManifest {
  id: string
  name: string
  version?: string
  description?: string
  sourceName?: string
  humanChannel?: boolean
  display?: PluginDisplayMeta
  requirements?: PluginRequirements
  prerequisites?: PluginPrerequisiteSpec[]
  setup?: PluginSetupSpec
  auth?: PluginAuthManifestSpec
  entry: {
    command: string
    args?: string[]
    env?: Record<string, string>
  }
  capabilities?: {
    channel?: boolean
    notices?: boolean
    webhookTransform?: boolean
    auth?: boolean
  }
  configSchema?: PluginConfigFieldSchema[]
  installMeta?: PluginInstallMetadata
  compatibilityError?: string
  prerequisiteStatus?: PluginPrerequisiteStatus[]
  overviewPath?: string
  installLogPath?: string
  dir: string
}

export interface PluginRateLimitSettings {
  channelEventsPerSec?: number
  channelBurst?: number
  noticesPerSec?: number
  noticesBurst?: number
  maxEvalsPerMin?: number
}

export interface PluginPolicySettings {
  allowedSenders?: string[]
  actorLogin?: string
  senderLogins?: Record<string, string>
  defaultTarget?: WebhookDefaultTarget
  rateLimit?: PluginRateLimitSettings
}

export interface PluginIntegrationSettings {
  command: string
  args?: string[]
  env?: Record<string, string>
  config?: Record<string, unknown>
  secrets?: Record<string, string>
  timeoutMs?: number
  policy?: PluginPolicySettings
  display?: PluginDisplayMeta
}

export type McpAccessMode = 'read_only' | 'read_write'

export interface McpIntegrationSettings {
  transport: 'stdio' | 'http'
  command?: string
  args?: string[]
  env?: Record<string, string>
  url?: string
  headers?: Record<string, string>
  accessMode: McpAccessMode
  allowedTools?: string[]
  blockedTools?: string[]
  timeoutMs?: number
}

export type WebhookPreset = 'generic' | 'gitlab' | 'github'

export interface WebhookDefaultTarget {
  kind: 'watches_only' | 'main' | 'plan' | 'ticket'
  planId?: number
  ticketId?: string
}

export interface IntegrationConfig {
  id: string
  kind: IntegrationKind | string
  name: string
  enabled: boolean
  settings: Record<string, unknown>
}

export interface IntegrationSecretStatus {
  configured: boolean
  hint?: string
}

export interface McpToolInfo {
  name: string
  description?: string
  inputSchema?: Record<string, unknown>
  readOnlyHint?: boolean
  destructiveHint?: boolean
}

export interface McpCallResult {
  content: Array<{ type: string; text?: string; [k: string]: unknown }>
  structuredContent?: unknown
  isError: boolean
  rawText: string
  truncated: boolean
}

export interface IntegrationDriverDescriptor {
  kind: string
  displayName: string
  description: string
  modes: ('mcp' | 'webhook' | 'poll' | 'stream')[]
  supportsToolCall: boolean
  supportsWebhook: boolean
  secretFields: string[]
}

export type IntegrationRuntimeState =
  | 'connected'
  | 'idle'
  | 'disabled'
  | 'error'
  | 'auth_required'
  | 'setup_required'

export interface IntegrationRuntimeStatus {
  state: IntegrationRuntimeState
  detail?: string
  lastError?: string
  remediation?: PluginRemediation
  lastCheckedAt?: number
  lastSyncAt?: number
  discoveredTools?: McpToolInfo[]
  callbackUrl?: string
  circuitOpen?: boolean
  vault?: VaultCredentialSummary
  pluginMeta?: {
    name: string
    version?: string
    sourceName: string
    humanChannel?: boolean
    display?: PluginDisplayMeta
    capabilities?: Record<string, unknown>
  }
}

export interface RedactedIntegrationView {
  id: string
  kind: string
  name: string
  enabled: boolean
  settings: Record<string, unknown>
  secretStatus: Record<string, IntegrationSecretStatus>
  status: IntegrationRuntimeStatus
}

export interface GovernanceSummarySourceDisplay {
  source: string
  label: string
  avatar?: string
  accentColorHex?: string
  humanChannel?: boolean
  integrationId: string
}

export interface GovernanceSummaryView {
  cronCount: number
  pendingWakeupCount: number
  activeWatchCount: number
  hooksSupported: boolean
  pluginSources: GovernanceSummarySourceDisplay[]
}

export interface IntegrationTestResult {
  ok: boolean
  summary: string
  tools?: McpToolInfo[]
  callbackUrl?: string
  details?: Record<string, unknown>
}

export interface WebhookHttpRequest {
  method: string
  headers: Record<string, string | string[] | undefined>
  rawBody: Buffer
  path?: string
}

export interface WebhookHttpResponse {
  status: number
  body: Record<string, unknown>
}

export interface NormalizedWebhookEvent {
  integrationId: string
  preset: WebhookPreset
  eventType: string
  artifactRef?: string
  threadId?: string
  title: string
  summary: string
  actor?: string
  merged?: boolean
  dedupeKey: string
  payload: Record<string, unknown>
}

export interface ExternalMcpServerSpec {
  id: string
  name: string
  transport: 'stdio' | 'http'
  command?: string
  args?: string[]
  env?: Record<string, string>
  url?: string
  headers?: Record<string, string>
  accessMode: McpAccessMode
  allowedTools?: string[]
  blockedTools?: string[]
}

export type PluginInstallMode = 'managed' | 'link'

export type PluginInstallSourceSpec =
  | { kind: 'local'; raw: string; path: string }
  | { kind: 'tarball'; raw: string; path: string }
  | { kind: 'github'; raw: string; owner: string; repo: string; ref?: string; subdir?: string }
  | { kind: 'npm'; raw: string; packageSpec: string }

export interface PluginStepExecutionLog {
  label: string
  command: string
  ok: boolean
  exitCode?: number | null
  durationMs: number
  stdout?: string
  stderr?: string
}

export interface PluginPreviewResult {
  plugin: InstalledPluginManifest
  source: PluginInstallSourceSpec
  mode: PluginInstallMode
  compatibilityError?: string
  prerequisites: PluginPrerequisiteStatus[]
  missingPrerequisites: PluginPrerequisiteStatus[]
  setupSteps: PluginSetupStepSpec[]
  alreadyInstalled: boolean
  existingVersion?: string
  existingMode?: PluginInstallMode
}

export interface PluginInstallResult {
  ok: boolean
  plugin: InstalledPluginManifest
  installedDir: string
  mode: PluginInstallMode
  updated?: boolean
  unchanged?: boolean
  rolledBack?: boolean
  reloadedCount?: number
  prerequisites: PluginPrerequisiteStatus[]
  logs: PluginStepExecutionLog[]
  installLogPath?: string
  selfCheck?: IntegrationTestResult
  error?: string
}

export interface PluginRemoveResult {
  ok: boolean
  status?: number
  error?: string
  id: string
  mode?: PluginInstallMode
  removedDir?: string
  activeIntegrations?: string[]
}

export interface PluginLogsResult {
  ok: boolean
  status?: number
  error?: string
  id: string
  logPath?: string
  content: string
  truncated: boolean
}

export interface PluginReloadResult {
  ok: boolean
  id: string
  reloadedCount: number
  integrations: string[]
}

export type IntegrationAuthMode = 'browser_redirect' | 'device_code' | 'external_cli'

export interface IntegrationAuthBeginResult {
  ok: boolean
  status?: number
  error?: string
  integrationId: string
  sessionId?: string
  mode?: IntegrationAuthMode
  verificationUrl?: string
  verificationUrlComplete?: string
  userCode?: string
  intervalSec?: number
  authorizationUrl?: string
  redirectUri?: string
  loginCommand?: string
  expiresAt?: number
  message?: string
}

export interface IntegrationAuthPollResult {
  ok: boolean
  httpStatus?: number
  error?: string
  integrationId: string
  sessionId: string
  status: 'pending' | 'completed' | 'expired' | 'denied' | 'error'
  intervalSec?: number
  message?: string
  vault?: VaultCredentialSummary
}

export interface IntegrationAuthCompleteResult {
  ok: boolean
  status?: number
  error?: string
  integrationId: string
  sessionId?: string
  message?: string
  vault?: VaultCredentialSummary
}

export interface IntegrationAuthLogoutResult {
  ok: boolean
  status?: number
  error?: string
  integrationId: string
  cleared: boolean
  message?: string
}

export interface IntegrationAuthCallbackInput {
  state: string
  code?: string
  error?: string
  errorDescription?: string
  params?: Record<string, string>
}

export interface IntegrationAuthCallbackResult {
  ok: boolean
  status: number
  integrationId?: string
  title: string
  message: string
}

export interface IntegrationSaveOptions {
  renameFrom?: string
  clearSecrets?: string[]
  replaceSecrets?: boolean
}

export type McpJsonImportConflictMode = 'skip' | 'overwrite'

export type McpJsonImportEntryAction = 'create' | 'overwrite' | 'skip' | 'error'

export type McpJsonImportEntryStatus = 'preview' | 'imported' | 'overwritten' | 'skipped' | 'error'

export interface McpJsonImportEntryView {
  sourceKey: string
  id: string
  name: string
  transport: 'stdio' | 'http' | null
  normalizedFrom?: 'sse'
  endpoint: string
  envKeys: string[]
  headerKeys: string[]
  conflict: boolean
  existingKind?: IntegrationKind | string
  action: McpJsonImportEntryAction
  status: McpJsonImportEntryStatus
  notices: string[]
  error?: string
}

export interface McpJsonImportSummary {
  total: number
  valid: number
  invalid: number
  conflicts: number
  toCreate: number
  toOverwrite: number
  toSkip: number
  imported: number
  overwritten: number
  skipped: number
  failed: number
}

export interface McpJsonImportResult {
  ok: boolean
  dryRun: boolean
  conflictMode: McpJsonImportConflictMode
  valid: boolean
  summary: McpJsonImportSummary
  entries: McpJsonImportEntryView[]
  integrations?: RedactedIntegrationView[]
}

export interface IntegrationManagerPort {
  list(): RedactedIntegrationView[]
  get(id: string): RedactedIntegrationView | null
  getRaw?(id: string): IntegrationConfig | null
  drivers(): IntegrationDriverDescriptor[]
  installedPlugins?(): InstalledPluginManifest[] | Promise<InstalledPluginManifest[]>
  previewPluginInstall?(input: {
    source: string
    mode?: PluginInstallMode
    ref?: string
  }): Promise<PluginPreviewResult>
  installPlugin?(input: {
    source: string
    mode?: PluginInstallMode
    ref?: string
    force?: boolean
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<PluginInstallResult>
  runPluginSetup?(input: {
    id: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<PluginInstallResult>
  updatePlugin?(input: {
    id: string
    source?: string
    ref?: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
  }): Promise<PluginInstallResult>
  removePlugin?(input: { id: string; force?: boolean }): Promise<PluginRemoveResult>
  reloadPlugin?(id: string): Promise<PluginReloadResult>
  readPluginInstallLog?(id: string, opts?: { tailBytes?: number }): Promise<PluginLogsResult>
  beginIntegrationAuth?(input: {
    id: string
    mode?: IntegrationAuthMode
  }): Promise<IntegrationAuthBeginResult>
  pollIntegrationAuth?(input: { id: string; sessionId: string }): Promise<IntegrationAuthPollResult>
  completeIntegrationAuth?(input: {
    id: string
    sessionId: string
    code?: string
    state?: string
    error?: string
    errorDescription?: string
    params?: Record<string, string>
  }): Promise<IntegrationAuthCompleteResult>
  handleIntegrationAuthCallback?(
    input: IntegrationAuthCallbackInput,
  ): Promise<IntegrationAuthCallbackResult>
  logoutIntegrationAuth?(id: string): Promise<IntegrationAuthLogoutResult>
  save(
    by: string,
    config: IntegrationConfig,
    opts?: IntegrationSaveOptions,
  ): Promise<RedactedIntegrationView>
  saveBatch?(
    by: string,
    configs: readonly IntegrationConfig[],
    opts?: IntegrationSaveOptions,
  ): Promise<RedactedIntegrationView[]>
  delete(by: string, id: string): Promise<boolean>
  testConnection(input: {
    id?: string
    config?: IntegrationConfig
    clearSecrets?: string[]
  }): Promise<IntegrationTestResult>
  syncNow(
    id?: string,
  ): Promise<{ ok: boolean; refreshed: string[]; errors: Record<string, string> }>
  handleWebhook(id: string, req: WebhookHttpRequest): Promise<WebhookHttpResponse>
  listMcpTools(id: string, opts?: { refresh?: boolean }): Promise<McpToolInfo[]>
  callMcpTool(
    id: string,
    toolName: string,
    args: Record<string, unknown>,
    opts?: { readOnly?: boolean; timeoutMs?: number },
  ): Promise<McpCallResult>
  resolveWorkerMcps(roleMcpIds: readonly string[] | undefined): ExternalMcpServerSpec[]
  subscribeChanged(fn: () => void): () => void
  start(): Promise<void>
  close(): Promise<void>
}

export interface McpSessionServerSummary {
  id: string
  name: string
  enabled: boolean
  accessMode: McpAccessMode
  granted: boolean
  toolCount: number
  state: IntegrationRuntimeState
}

export interface McpSessionBridge {
  servers(roleMcpIds: readonly string[] | undefined): McpSessionServerSummary[]
  toolsForServers(
    serverIds: readonly string[],
  ): Promise<
    Array<{ serverId: string; serverName: string; accessMode: McpAccessMode; tools: McpToolInfo[] }>
  >
  callTool(
    serverId: string,
    toolName: string,
    args: Record<string, unknown>,
    opts?: { readOnly?: boolean },
  ): Promise<McpCallResult>
  subscribeChanged?(fn: () => void): () => void
}

export function sanitizeMcpSegment(raw: string): string {
  return (
    raw
      .trim()
      .toLowerCase()
      .replace(/[^a-z0-9_]+/g, '_')
      .replace(/^_+|_+$/g, '') || 'server'
  )
}

export function formatMcpCodemodeToolName(serverId: string, toolName: string): string {
  return `mcp__${sanitizeMcpSegment(serverId)}__${toolName.replace(/[^a-zA-Z0-9_]+/g, '_')}`
}

export function matchToolPattern(pattern: string, toolName: string): boolean {
  const p = pattern.trim()
  if (!p) return false
  if (p === '*') return true
  if (p.endsWith('*')) return toolName.startsWith(p.slice(0, -1))
  return p === toolName
}

export function isMcpToolAllowed(
  toolName: string,
  settings: Pick<McpIntegrationSettings, 'allowedTools' | 'blockedTools'>,
): boolean {
  if (settings.blockedTools?.some((p) => matchToolPattern(p, toolName))) return false
  if (settings.allowedTools && settings.allowedTools.length > 0) {
    return settings.allowedTools.some((p) => matchToolPattern(p, toolName))
  }
  return true
}

const READ_ONLY_TOOL_PREFIXES = [
  'get_',
  'list_',
  'read_',
  'search_',
  'find_',
  'fetch_',
  'describe_',
  'inspect_',
  'view_',
  'show_',
]
const READ_ONLY_SUFFIX_VERBS = new Set([
  'get',
  'list',
  'read',
  'search',
  'find',
  'fetch',
  'describe',
  'inspect',
  'view',
  'show',
  'status',
  'diff',
  'trace',
  'lint',
  'approvers',
  'issues',
  'events',
  'contributors',
  'jobs',
  'managers',
])
const WRITE_TOOL_VERBS = new Set([
  'create',
  'delete',
  'remove',
  'update',
  'set',
  'add',
  'merge',
  'close',
  'reopen',
  'approve',
  'revoke',
  'cancel',
  'retry',
  'run',
  'trigger',
  'push',
  'write',
  'post',
  'put',
  'patch',
  'publish',
  'resolve',
  'assign',
  'unassign',
  'subscribe',
  'unsubscribe',
  'fork',
  'transfer',
  'mirror',
  'prune',
  'install',
  'login',
  'logout',
  'import',
  'download',
  'checkout',
  'rebase',
  'amend',
  'sync',
  'done',
])

export function isMcpToolReadOnly(
  tool: Pick<McpToolInfo, 'name' | 'readOnlyHint' | 'destructiveHint'>,
): boolean {
  if (tool.destructiveHint === true) return false
  if (tool.readOnlyHint === true) return true
  if (tool.readOnlyHint === false) return false
  const lower = tool.name.toLowerCase()
  const tokens = lower.split(/[^a-z0-9]+/).filter(Boolean)
  if (tokens.some((tok) => WRITE_TOOL_VERBS.has(tok))) return false
  const last = tokens[tokens.length - 1]
  if (last === 'note') return false
  if (READ_ONLY_TOOL_PREFIXES.some((prefix) => lower.startsWith(prefix))) return true
  return Boolean(last && READ_ONLY_SUFFIX_VERBS.has(last))
}

export const DEFAULT_MCP_DISCOVERY_CONCURRENCY = 4
export const DEFAULT_INTEGRATION_SYNC_CONCURRENCY = 4

export async function mapWithConcurrency<T, R>(
  items: readonly T[],
  limit: number,
  fn: (item: T, index: number) => Promise<R>,
): Promise<R[]> {
  if (items.length === 0) return []
  const concurrency = Math.max(1, Math.min(Math.floor(limit) || 1, items.length))
  const results = new Array<R>(items.length)
  let nextIndex = 0
  const worker = async (): Promise<void> => {
    while (true) {
      const idx = nextIndex++
      if (idx >= items.length) return
      results[idx] = await fn(items[idx]!, idx)
    }
  }
  await Promise.all(Array.from({ length: concurrency }, () => worker()))
  return results
}
