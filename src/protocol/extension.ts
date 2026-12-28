// Pure JSON-RPC 2.0 contract and runtime validators for the SuperAgent external
// process extension protocol (`sa-ext/v1`). Zero internal imports.

export const SA_EXT_PROTOCOL_VERSION = 'sa-ext/v1'

export const RESERVED_SOURCE_NAMES = new Set(['gui', 'cli', 'cron', 'internal'])
const SOURCE_NAME_RE = /^[a-z][a-z0-9_-]{0,31}$/

export interface JsonRpcError {
  code: number
  message: string
  data?: {
    status?: number
    retryable?: boolean
    [k: string]: unknown
  }
}

export interface JsonRpcRequest {
  jsonrpc: '2.0'
  id: number | string
  method: string
  params?: Record<string, unknown>
}

export interface JsonRpcNotification {
  jsonrpc: '2.0'
  method: string
  params?: Record<string, unknown>
}

export interface JsonRpcResponse {
  jsonrpc: '2.0'
  id: number | string | null
  result?: unknown
  error?: JsonRpcError
}

export interface PluginDisplaySpec {
  label?: string
  avatar?: string
  accentColor?: string
}

export interface PluginArtifactPattern {
  regex: string
  threadIdTemplate: string
  urlTemplate?: string
}

export interface PluginChannelCapability {
  inbound?: boolean
  outbound?: boolean
  supportsThreadReply?: boolean
  supportsStructuredQuestion?: boolean
}

export type PluginAuthMode = 'browser_redirect' | 'device_code' | 'external_cli'

export interface PluginAuthCapability {
  modes?: PluginAuthMode[]
}

export interface PluginCapabilities {
  channel?: false | PluginChannelCapability
  notices?: boolean
  webhookTransform?: boolean
  artifactPatterns?: PluginArtifactPattern[]
  auth?: false | PluginAuthCapability
}

export interface PluginVaultCredentials {
  accessToken?: string
  refreshToken?: string
  tokenType?: string
  scope?: string
  expiresAt?: number
  accountId?: string
  accountLabel?: string
  extra?: Record<string, string>
}

export interface PluginInitializeParams {
  protocolVersion: string
  integrationId: string
  hub: {
    version: string
    publicUrl: string
  }
  config: Record<string, unknown>
  secrets?: Record<string, string>
  credentials?: PluginVaultCredentials
  dryRun?: boolean
}

export interface PluginAuthBeginParams {
  mode?: PluginAuthMode
  redirectUri?: string
  state?: string
}

export interface PluginAuthBeginResult {
  mode: PluginAuthMode
  sessionId: string
  verificationUrl?: string
  verificationUrlComplete?: string
  userCode?: string
  intervalSec?: number
  authorizationUrl?: string
  loginCommand?: string
  expiresAt?: number
  message?: string
}

export interface PluginAuthPollParams {
  sessionId: string
}

export interface PluginAuthPollResult {
  status: 'pending' | 'completed' | 'expired' | 'denied' | 'error'
  intervalSec?: number
  message?: string
  credentials?: PluginVaultCredentials
}

export interface PluginAuthCompleteParams {
  sessionId: string
  code?: string
  state?: string
  error?: string
  errorDescription?: string
  params?: Record<string, string>
}

export interface PluginAuthCompleteResult {
  ok: boolean
  message?: string
  credentials?: PluginVaultCredentials
}

export interface PluginAuthLogoutResult {
  ok: boolean
  message?: string
}

export interface PluginAuthTokensRefreshedParams {
  credentials: PluginVaultCredentials
}

export interface PluginMetadata {
  name: string
  version?: string
  sourceName: string
  humanChannel?: boolean
  display?: PluginDisplaySpec
}

export interface PluginInitializeResult {
  protocolVersion: string
  plugin: PluginMetadata
  capabilities: PluginCapabilities
  configSchema?: Record<string, unknown>
}

export type PluginReportedState =
  | 'connected'
  | 'idle'
  | 'error'
  | 'auth_required'
  | 'setup_required'

export interface PluginRemediation {
  missing?: string[]
  installCommand?: string
  loginCommand?: string
  docUrl?: string
  summary?: string
}

export interface PluginStatusUpdateParams {
  state: PluginReportedState
  detail?: string
  remediation?: PluginRemediation
}

export interface PluginChannelSender {
  id: string
  name?: string
  isBot?: boolean
}

export interface PluginChannelEventImage {
  data?: string
  path?: string
  mimeType?: string
}

export interface PluginChannelEventParams {
  eventId: string
  kind: 'message' | 'thread_closed'
  threadId: string
  threadUrl?: string
  chatType?: 'p2p' | 'group' | string
  sender: PluginChannelSender
  addressed: 'direct' | 'mention' | null
  text?: string
  images?: PluginChannelEventImage[]
  replyAddress: Record<string, unknown>
  meta?: Record<string, unknown>
}

export interface PluginChannelSendParams {
  address: Record<string, unknown>
  body: string
  ticketId?: string
  replyMeta?: Record<string, unknown>
}

export interface PluginChannelSendResult {
  ok: boolean
  externalMessageId?: string
}

export interface PluginNoticeEmitParams {
  dedupeKey: string
  eventType: string
  topic?: string
  title: string
  summary: string
  artifactRef?: string
  threadId?: string
  actor?: string
  merged?: boolean
  preset?: string
  payload?: Record<string, unknown>
}

export interface PluginWebhookHandleParams {
  method: string
  headers: Record<string, string | string[] | undefined>
  bodyBase64: string
  path?: string
}

export interface PluginWebhookHandleResult {
  status: number
  body: Record<string, unknown>
  notices?: PluginNoticeEmitParams[]
  channelEvents?: PluginChannelEventParams[]
}

export interface PluginHealthCheckResult {
  ok: boolean
  summary: string
  state?: 'ok' | 'setup_required' | 'auth_required' | 'error'
  remediation?: PluginRemediation
  details?: Record<string, unknown>
}

export interface PluginLogParams {
  level?: 'debug' | 'info' | 'warn' | 'error'
  msg: string
  data?: Record<string, unknown>
}

function isPlainObject(raw: unknown): raw is Record<string, unknown> {
  return Boolean(raw && typeof raw === 'object' && !Array.isArray(raw))
}

function optTrimmedString(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined
  const s = raw.trim()
  return s || undefined
}

function reqTrimmedString(raw: unknown, label: string): string {
  const s = optTrimmedString(raw)
  if (!s) throw new Error(`${label} must be a non-empty string`)
  return s
}

function parseDisplaySpec(raw: unknown): PluginDisplaySpec | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!isPlainObject(raw)) throw new Error('plugin.display must be an object')
  const label = optTrimmedString(raw.label)
  const avatar = optTrimmedString(raw.avatar)
  const accentColor = optTrimmedString(raw.accentColor)
  if (!label && !avatar && !accentColor) return undefined
  return {
    ...(label ? { label: label.slice(0, 32) } : {}),
    ...(avatar ? { avatar: avatar.slice(0, 48_000) } : {}),
    ...(accentColor ? { accentColor: accentColor.slice(0, 32) } : {}),
  }
}

function parseArtifactPatterns(raw: unknown): PluginArtifactPattern[] | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!Array.isArray(raw)) throw new Error('capabilities.artifactPatterns must be an array')
  const out: PluginArtifactPattern[] = []
  for (let i = 0; i < raw.length; i++) {
    const item = raw[i]
    if (!isPlainObject(item))
      throw new Error(`capabilities.artifactPatterns[${i}] must be an object`)
    const regex = reqTrimmedString(item.regex, `capabilities.artifactPatterns[${i}].regex`)
    const threadIdTemplate = reqTrimmedString(
      item.threadIdTemplate,
      `capabilities.artifactPatterns[${i}].threadIdTemplate`,
    )
    const urlTemplate = optTrimmedString(item.urlTemplate)
    out.push({ regex, threadIdTemplate, ...(urlTemplate ? { urlTemplate } : {}) })
  }
  return out.length > 0 ? out : undefined
}

const VALID_AUTH_MODES = new Set<PluginAuthMode>([
  'browser_redirect',
  'device_code',
  'external_cli',
])
const VALID_AUTH_POLL_STATUSES = new Set<PluginAuthPollResult['status']>([
  'pending',
  'completed',
  'expired',
  'denied',
  'error',
])
const VALID_REPORTED_STATES = new Set<PluginReportedState>([
  'connected',
  'idle',
  'error',
  'auth_required',
  'setup_required',
])
const VALID_HEALTH_STATES = new Set(['ok', 'setup_required', 'auth_required', 'error'] as const)
const VALID_LOG_LEVELS = new Set(['debug', 'info', 'warn', 'error'] as const)

export function parseRemediation(raw: unknown): PluginRemediation | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!isPlainObject(raw)) throw new Error('remediation must be an object')
  let missing: string[] | undefined
  if (raw.missing !== undefined && raw.missing !== null) {
    if (!Array.isArray(raw.missing) || !raw.missing.every((x) => typeof x === 'string')) {
      throw new Error('remediation.missing must be a list of strings')
    }
    const items = raw.missing
      .map((x) => x.trim().slice(0, 80))
      .filter(Boolean)
      .slice(0, 20)
    if (items.length > 0) missing = items
  }
  const installCommand = optTrimmedString(raw.installCommand)?.slice(0, 500)
  const loginCommand = optTrimmedString(raw.loginCommand)?.slice(0, 500)
  const docUrl = optTrimmedString(raw.docUrl)?.slice(0, 500)
  const summary = optTrimmedString(raw.summary)?.slice(0, 500)
  if (!missing && !installCommand && !loginCommand && !docUrl && !summary) return undefined
  return {
    ...(missing ? { missing } : {}),
    ...(installCommand ? { installCommand } : {}),
    ...(loginCommand ? { loginCommand } : {}),
    ...(docUrl ? { docUrl } : {}),
    ...(summary ? { summary } : {}),
  }
}

export function isValidPluginSourceName(raw: string): boolean {
  const s = raw.trim().toLowerCase()
  return SOURCE_NAME_RE.test(s) && !RESERVED_SOURCE_NAMES.has(s)
}

export function parseInitializeResult(raw: unknown): PluginInitializeResult {
  if (!isPlainObject(raw)) throw new Error('initialize result must be an object')
  const protocolVersion = reqTrimmedString(raw.protocolVersion, 'protocolVersion')
  if (protocolVersion !== SA_EXT_PROTOCOL_VERSION) {
    throw new Error(
      `unsupported protocolVersion "${protocolVersion}" (expected "${SA_EXT_PROTOCOL_VERSION}")`,
    )
  }
  if (!isPlainObject(raw.plugin)) throw new Error('plugin metadata must be an object')
  const name = reqTrimmedString(raw.plugin.name, 'plugin.name')
  const version = optTrimmedString(raw.plugin.version)
  const sourceNameRaw = reqTrimmedString(raw.plugin.sourceName, 'plugin.sourceName').toLowerCase()
  if (RESERVED_SOURCE_NAMES.has(sourceNameRaw)) {
    throw new Error(`plugin.sourceName "${sourceNameRaw}" is reserved by Hub`)
  }
  if (!SOURCE_NAME_RE.test(sourceNameRaw)) {
    throw new Error(`plugin.sourceName "${sourceNameRaw}" must match ${SOURCE_NAME_RE.source}`)
  }
  if (raw.plugin.humanChannel !== undefined && typeof raw.plugin.humanChannel !== 'boolean') {
    throw new Error('plugin.humanChannel must be a boolean')
  }
  const display = parseDisplaySpec(raw.plugin.display)

  if (!isPlainObject(raw.capabilities)) throw new Error('capabilities must be an object')
  const capRaw = raw.capabilities
  let channel: false | PluginChannelCapability | undefined
  if (capRaw.channel === false) {
    channel = false
  } else if (capRaw.channel === true) {
    channel = { inbound: true, outbound: true }
  } else if (isPlainObject(capRaw.channel)) {
    channel = {
      ...(typeof capRaw.channel.inbound === 'boolean' ? { inbound: capRaw.channel.inbound } : {}),
      ...(typeof capRaw.channel.outbound === 'boolean'
        ? { outbound: capRaw.channel.outbound }
        : {}),
      ...(typeof capRaw.channel.supportsThreadReply === 'boolean'
        ? { supportsThreadReply: capRaw.channel.supportsThreadReply }
        : {}),
      ...(typeof capRaw.channel.supportsStructuredQuestion === 'boolean'
        ? { supportsStructuredQuestion: capRaw.channel.supportsStructuredQuestion }
        : {}),
    }
  } else if (capRaw.channel !== undefined) {
    throw new Error('capabilities.channel must be a boolean or object')
  }

  if (capRaw.notices !== undefined && typeof capRaw.notices !== 'boolean') {
    throw new Error('capabilities.notices must be a boolean')
  }
  if (capRaw.webhookTransform !== undefined && typeof capRaw.webhookTransform !== 'boolean') {
    throw new Error('capabilities.webhookTransform must be a boolean')
  }
  const artifactPatterns = parseArtifactPatterns(capRaw.artifactPatterns)

  let auth: false | PluginAuthCapability | undefined
  if (capRaw.auth === false) {
    auth = false
  } else if (isPlainObject(capRaw.auth)) {
    let modes: PluginAuthMode[] | undefined
    if (capRaw.auth.modes !== undefined) {
      if (!Array.isArray(capRaw.auth.modes)) {
        throw new Error('capabilities.auth.modes must be an array')
      }
      modes = []
      for (const m of capRaw.auth.modes) {
        if (typeof m !== 'string' || !VALID_AUTH_MODES.has(m as PluginAuthMode)) {
          throw new Error(`unsupported auth mode "${String(m)}"`)
        }
        modes.push(m as PluginAuthMode)
      }
    }
    auth = { ...(modes?.length ? { modes } : {}) }
  } else if (capRaw.auth !== undefined) {
    throw new Error('capabilities.auth must be false or an object')
  }

  const configSchema = isPlainObject(raw.configSchema) ? raw.configSchema : undefined

  return {
    protocolVersion,
    plugin: {
      name,
      ...(version ? { version } : {}),
      sourceName: sourceNameRaw,
      ...(raw.plugin.humanChannel !== undefined ? { humanChannel: raw.plugin.humanChannel } : {}),
      ...(display ? { display } : {}),
    },
    capabilities: {
      ...(channel !== undefined ? { channel } : {}),
      ...(capRaw.notices !== undefined ? { notices: capRaw.notices } : {}),
      ...(capRaw.webhookTransform !== undefined
        ? { webhookTransform: capRaw.webhookTransform }
        : {}),
      ...(artifactPatterns ? { artifactPatterns } : {}),
      ...(auth !== undefined ? { auth } : {}),
    },
    ...(configSchema ? { configSchema } : {}),
  }
}

export function parseStatusUpdateParams(raw: unknown): PluginStatusUpdateParams {
  if (!isPlainObject(raw)) throw new Error('status/update params must be an object')
  const state = reqTrimmedString(raw.state, 'status/update.state')
  if (!VALID_REPORTED_STATES.has(state as PluginReportedState)) {
    throw new Error(`invalid status/update state "${state}"`)
  }
  const detail = optTrimmedString(raw.detail)
  const remediation = parseRemediation(raw.remediation)
  return {
    state: state as PluginReportedState,
    ...(detail ? { detail: detail.slice(0, 500) } : {}),
    ...(remediation ? { remediation } : {}),
  }
}

export function parseChannelEventParams(raw: unknown): PluginChannelEventParams {
  if (!isPlainObject(raw)) throw new Error('channel/event params must be an object')
  const eventId = reqTrimmedString(raw.eventId, 'channel/event.eventId')
  const kind = raw.kind === 'message' || raw.kind === 'thread_closed' ? raw.kind : undefined
  if (!kind) throw new Error('channel/event.kind must be "message" or "thread_closed"')
  const threadId = reqTrimmedString(raw.threadId, 'channel/event.threadId')
  const threadUrl = optTrimmedString(raw.threadUrl)
  const chatType = optTrimmedString(raw.chatType)
  if (!isPlainObject(raw.sender)) throw new Error('channel/event.sender must be an object')
  const senderId = reqTrimmedString(raw.sender.id, 'channel/event.sender.id')
  const senderName = optTrimmedString(raw.sender.name)
  if (raw.sender.isBot !== undefined && typeof raw.sender.isBot !== 'boolean') {
    throw new Error('channel/event.sender.isBot must be a boolean')
  }
  let addressed: 'direct' | 'mention' | null
  if (raw.addressed === 'direct' || raw.addressed === 'mention' || raw.addressed === null) {
    addressed = raw.addressed
  } else {
    throw new Error('channel/event.addressed must be "direct", "mention", or null')
  }
  if (raw.text !== undefined && typeof raw.text !== 'string') {
    throw new Error('channel/event.text must be a string')
  }
  let images: PluginChannelEventImage[] | undefined
  if (raw.images !== undefined) {
    if (!Array.isArray(raw.images)) throw new Error('channel/event.images must be an array')
    if (raw.images.length > 6) throw new Error('channel/event.images supports at most 6 images')
    const parsed: PluginChannelEventImage[] = []
    for (let i = 0; i < raw.images.length; i += 1) {
      const item = raw.images[i]
      if (!isPlainObject(item)) throw new Error(`channel/event.images[${i}] must be an object`)
      const data = typeof item.data === 'string' && item.data.length > 0 ? item.data : undefined
      const path = optTrimmedString(item.path)
      if (!data && !path) {
        throw new Error(`channel/event.images[${i}] requires non-empty "data" or "path"`)
      }
      const mimeType = optTrimmedString(item.mimeType)
      parsed.push({
        ...(data ? { data } : {}),
        ...(path ? { path } : {}),
        ...(mimeType ? { mimeType } : {}),
      })
    }
    if (parsed.length > 0) images = parsed
  }
  if (!isPlainObject(raw.replyAddress))
    throw new Error('channel/event.replyAddress must be an object')
  const meta = isPlainObject(raw.meta) ? raw.meta : undefined
  return {
    eventId,
    kind,
    threadId,
    ...(threadUrl ? { threadUrl } : {}),
    ...(chatType ? { chatType } : {}),
    sender: {
      id: senderId,
      ...(senderName ? { name: senderName } : {}),
      ...(raw.sender.isBot !== undefined ? { isBot: raw.sender.isBot } : {}),
    },
    addressed,
    ...(raw.text !== undefined ? { text: raw.text } : {}),
    ...(images ? { images } : {}),
    replyAddress: raw.replyAddress,
    ...(meta ? { meta } : {}),
  }
}

export function parseNoticeEmitParams(raw: unknown): PluginNoticeEmitParams {
  if (!isPlainObject(raw)) throw new Error('notice/emit params must be an object')
  const dedupeKey = reqTrimmedString(raw.dedupeKey, 'notice/emit.dedupeKey')
  const eventType = reqTrimmedString(raw.eventType, 'notice/emit.eventType')
  const title = reqTrimmedString(raw.title, 'notice/emit.title')
  const summary = typeof raw.summary === 'string' ? raw.summary : ''
  const topic = optTrimmedString(raw.topic)
  const artifactRef = optTrimmedString(raw.artifactRef)
  const threadId = optTrimmedString(raw.threadId)
  const actor = optTrimmedString(raw.actor)
  const preset = optTrimmedString(raw.preset)
  if (raw.merged !== undefined && typeof raw.merged !== 'boolean') {
    throw new Error('notice/emit.merged must be a boolean')
  }
  const payload = isPlainObject(raw.payload) ? raw.payload : undefined
  return {
    dedupeKey,
    eventType,
    ...(topic ? { topic } : {}),
    title,
    summary,
    ...(artifactRef ? { artifactRef } : {}),
    ...(threadId ? { threadId } : {}),
    ...(actor ? { actor } : {}),
    ...(raw.merged !== undefined ? { merged: raw.merged } : {}),
    ...(preset ? { preset } : {}),
    ...(payload ? { payload } : {}),
  }
}

export function parseHealthCheckResult(raw: unknown): PluginHealthCheckResult {
  if (!isPlainObject(raw)) throw new Error('health/check result must be an object')
  if (typeof raw.ok !== 'boolean') throw new Error('health/check.ok must be a boolean')
  const summary = typeof raw.summary === 'string' ? raw.summary.trim() : raw.ok ? 'ok' : 'unhealthy'
  let state: PluginHealthCheckResult['state']
  if (raw.state !== undefined && raw.state !== null) {
    if (
      typeof raw.state !== 'string' ||
      !VALID_HEALTH_STATES.has(raw.state as NonNullable<PluginHealthCheckResult['state']>)
    ) {
      throw new Error(`invalid health/check.state "${String(raw.state)}"`)
    }
    state = raw.state as PluginHealthCheckResult['state']
  }
  const remediation = parseRemediation(raw.remediation)
  const details = isPlainObject(raw.details) ? raw.details : undefined
  return {
    ok: raw.ok,
    summary: summary.slice(0, 500),
    ...(state ? { state } : {}),
    ...(remediation ? { remediation } : {}),
    ...(details ? { details } : {}),
  }
}

export function parseWebhookHandleResult(raw: unknown): PluginWebhookHandleResult {
  if (!isPlainObject(raw)) throw new Error('webhook/handle result must be an object')
  const status = Number(raw.status)
  if (!Number.isInteger(status) || status < 100 || status > 599) {
    throw new Error('webhook/handle.status must be a valid HTTP status integer')
  }
  const body = isPlainObject(raw.body) ? raw.body : {}
  let notices: PluginNoticeEmitParams[] | undefined
  if (raw.notices !== undefined) {
    if (!Array.isArray(raw.notices)) throw new Error('webhook/handle.notices must be an array')
    notices = raw.notices.map((n) => parseNoticeEmitParams(n))
  }
  let channelEvents: PluginChannelEventParams[] | undefined
  if (raw.channelEvents !== undefined) {
    if (!Array.isArray(raw.channelEvents))
      throw new Error('webhook/handle.channelEvents must be an array')
    channelEvents = raw.channelEvents.map((ev) => parseChannelEventParams(ev))
  }
  return {
    status,
    body,
    ...(notices ? { notices } : {}),
    ...(channelEvents ? { channelEvents } : {}),
  }
}

export function parseLogParams(raw: unknown): PluginLogParams {
  if (!isPlainObject(raw)) throw new Error('log params must be an object')
  const msg = typeof raw.msg === 'string' ? raw.msg.slice(0, 1000) : ''
  const levelRaw = typeof raw.level === 'string' ? raw.level.toLowerCase() : 'info'
  const level = VALID_LOG_LEVELS.has(levelRaw as 'debug' | 'info' | 'warn' | 'error')
    ? (levelRaw as 'debug' | 'info' | 'warn' | 'error')
    : 'info'
  const data = isPlainObject(raw.data) ? raw.data : undefined
  return { level, msg, ...(data ? { data } : {}) }
}

function assertHttpUrl(raw: unknown, label: string): string {
  const s = reqTrimmedString(raw, label)
  let parsed: URL
  try {
    parsed = new URL(s)
  } catch {
    throw new Error(`${label} must be a valid http/https URL`)
  }
  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
    throw new Error(`${label} must use http or https protocol`)
  }
  return s
}

export function parseVaultCredentials(raw: unknown): PluginVaultCredentials {
  if (!isPlainObject(raw)) throw new Error('credentials must be an object')
  const accessToken = optTrimmedString(raw.accessToken)
  const refreshToken = optTrimmedString(raw.refreshToken)
  const tokenType = optTrimmedString(raw.tokenType)
  const scope = optTrimmedString(raw.scope)
  const accountId = optTrimmedString(raw.accountId)
  const accountLabel = optTrimmedString(raw.accountLabel)
  let expiresAt: number | undefined
  if (raw.expiresAt !== undefined && raw.expiresAt !== null) {
    if (typeof raw.expiresAt !== 'number' || !Number.isFinite(raw.expiresAt)) {
      throw new Error('credentials.expiresAt must be a finite number')
    }
    expiresAt = raw.expiresAt
  }
  let extra: Record<string, string> | undefined
  if (raw.extra !== undefined && raw.extra !== null) {
    if (!isPlainObject(raw.extra)) throw new Error('credentials.extra must be a string map')
    const out: Record<string, string> = {}
    for (const [k, v] of Object.entries(raw.extra)) {
      const key = k.trim()
      if (!key) continue
      if (typeof v !== 'string') throw new Error(`credentials.extra.${key} must be a string`)
      out[key] = v
    }
    if (Object.keys(out).length > 0) extra = out
  }
  if (!accessToken && !refreshToken && !extra) {
    throw new Error('credentials must include accessToken, refreshToken, or non-empty extra')
  }
  return {
    ...(accessToken ? { accessToken } : {}),
    ...(refreshToken ? { refreshToken } : {}),
    ...(tokenType ? { tokenType } : {}),
    ...(scope ? { scope } : {}),
    ...(expiresAt !== undefined ? { expiresAt } : {}),
    ...(accountId ? { accountId } : {}),
    ...(accountLabel ? { accountLabel } : {}),
    ...(extra ? { extra } : {}),
  }
}

export function parseAuthBeginResult(raw: unknown): PluginAuthBeginResult {
  if (!isPlainObject(raw)) throw new Error('auth/begin result must be an object')
  const modeRaw = reqTrimmedString(raw.mode, 'auth/begin.mode')
  if (!VALID_AUTH_MODES.has(modeRaw as PluginAuthMode)) {
    throw new Error(`unsupported auth/begin.mode "${modeRaw}"`)
  }
  const mode = modeRaw as PluginAuthMode
  const sessionId = reqTrimmedString(raw.sessionId, 'auth/begin.sessionId')
  let intervalSec: number | undefined
  if (raw.intervalSec !== undefined && raw.intervalSec !== null) {
    if (
      typeof raw.intervalSec !== 'number' ||
      !Number.isFinite(raw.intervalSec) ||
      raw.intervalSec <= 0
    ) {
      throw new Error('auth/begin.intervalSec must be a positive finite number')
    }
    intervalSec = raw.intervalSec
  }
  let expiresAt: number | undefined
  if (raw.expiresAt !== undefined && raw.expiresAt !== null) {
    if (typeof raw.expiresAt !== 'number' || !Number.isFinite(raw.expiresAt)) {
      throw new Error('auth/begin.expiresAt must be a finite number')
    }
    expiresAt = raw.expiresAt
  }
  const message = optTrimmedString(raw.message)?.slice(0, 500)

  if (mode === 'device_code') {
    const verificationUrl = assertHttpUrl(raw.verificationUrl, 'auth/begin.verificationUrl')
    const verificationUrlComplete =
      raw.verificationUrlComplete !== undefined && raw.verificationUrlComplete !== null
        ? assertHttpUrl(raw.verificationUrlComplete, 'auth/begin.verificationUrlComplete')
        : undefined
    const userCode = reqTrimmedString(raw.userCode, 'auth/begin.userCode')
    return {
      mode,
      sessionId,
      verificationUrl,
      ...(verificationUrlComplete ? { verificationUrlComplete } : {}),
      userCode,
      ...(intervalSec !== undefined ? { intervalSec } : {}),
      ...(expiresAt !== undefined ? { expiresAt } : {}),
      ...(message ? { message } : {}),
    }
  }

  if (mode === 'browser_redirect') {
    const authorizationUrl = assertHttpUrl(raw.authorizationUrl, 'auth/begin.authorizationUrl')
    return {
      mode,
      sessionId,
      authorizationUrl,
      ...(expiresAt !== undefined ? { expiresAt } : {}),
      ...(message ? { message } : {}),
    }
  }

  const loginCommand = reqTrimmedString(raw.loginCommand, 'auth/begin.loginCommand').slice(0, 500)
  return {
    mode,
    sessionId,
    loginCommand,
    ...(expiresAt !== undefined ? { expiresAt } : {}),
    ...(message ? { message } : {}),
  }
}

export function parseAuthPollResult(raw: unknown): PluginAuthPollResult {
  if (!isPlainObject(raw)) throw new Error('auth/poll result must be an object')
  const statusRaw = reqTrimmedString(raw.status, 'auth/poll.status')
  if (!VALID_AUTH_POLL_STATUSES.has(statusRaw as PluginAuthPollResult['status'])) {
    throw new Error(`invalid auth/poll.status "${statusRaw}"`)
  }
  const status = statusRaw as PluginAuthPollResult['status']
  let intervalSec: number | undefined
  if (raw.intervalSec !== undefined && raw.intervalSec !== null) {
    if (
      typeof raw.intervalSec !== 'number' ||
      !Number.isFinite(raw.intervalSec) ||
      raw.intervalSec <= 0
    ) {
      throw new Error('auth/poll.intervalSec must be a positive finite number')
    }
    intervalSec = raw.intervalSec
  }
  const message = optTrimmedString(raw.message)?.slice(0, 500)
  const credentials =
    raw.credentials !== undefined && raw.credentials !== null
      ? parseVaultCredentials(raw.credentials)
      : undefined
  return {
    status,
    ...(intervalSec !== undefined ? { intervalSec } : {}),
    ...(message ? { message } : {}),
    ...(credentials ? { credentials } : {}),
  }
}

export function parseAuthCompleteResult(raw: unknown): PluginAuthCompleteResult {
  if (!isPlainObject(raw)) throw new Error('auth/complete result must be an object')
  if (typeof raw.ok !== 'boolean') throw new Error('auth/complete.ok must be a boolean')
  const message = optTrimmedString(raw.message)?.slice(0, 500)
  const credentials =
    raw.credentials !== undefined && raw.credentials !== null
      ? parseVaultCredentials(raw.credentials)
      : undefined
  return {
    ok: raw.ok,
    ...(message ? { message } : {}),
    ...(credentials ? { credentials } : {}),
  }
}

export function parseAuthLogoutResult(raw: unknown): PluginAuthLogoutResult {
  if (!isPlainObject(raw)) throw new Error('auth/logout result must be an object')
  if (typeof raw.ok !== 'boolean') throw new Error('auth/logout.ok must be a boolean')
  const message = optTrimmedString(raw.message)?.slice(0, 500)
  return { ok: raw.ok, ...(message ? { message } : {}) }
}

export function parseAuthTokensRefreshedParams(raw: unknown): PluginAuthTokensRefreshedParams {
  if (!isPlainObject(raw)) throw new Error('auth/tokens_refreshed params must be an object')
  return { credentials: parseVaultCredentials(raw.credentials) }
}
