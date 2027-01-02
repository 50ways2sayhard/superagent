// MCP integration driver: caches live McpClient instances, enforces accessMode & tool
// allow/block lists, tracks runtime status, and supports isolated connection tests.
import {
  DEFAULT_INTEGRATION_SYNC_CONCURRENCY,
  isMcpToolAllowed,
  isMcpToolReadOnly,
  mapWithConcurrency,
  type ExternalMcpServerSpec,
  type IntegrationConfig,
  type IntegrationDriverDescriptor,
  type IntegrationRuntimeStatus,
  type IntegrationTestResult,
  type McpCallResult,
  type McpIntegrationSettings,
  type McpToolInfo,
} from '../../../domain/integration.ts'
import { McpClient, type McpClientOptions } from './client.ts'
import { redactSensitiveText } from '../../../protocol/text.ts'

export const MCP_DRIVER_DESCRIPTOR: IntegrationDriverDescriptor = {
  kind: 'mcp',
  displayName: 'MCP Server',
  description:
    '接入社区或自研 MCP Server（stdio / Streamable HTTP），供会话按需调用并支持零 Token 定时监听。',
  modes: ['mcp', 'poll'],
  supportsToolCall: true,
  supportsWebhook: false,
  secretFields: ['env.*', 'headers.*'],
}

interface ManagedMcpEntry {
  config: IntegrationConfig
  settings: McpIntegrationSettings
  client?: McpClient
  tools: McpToolInfo[]
  status: IntegrationRuntimeStatus
}

function toolNamesKey(tools: readonly McpToolInfo[]): string {
  return tools.map((t) => t.name).join('\0')
}

function didMcpStatusChange(
  prevStatus: IntegrationRuntimeStatus,
  prevTools: readonly McpToolInfo[],
  nextStatus: IntegrationRuntimeStatus,
  nextTools: readonly McpToolInfo[],
): boolean {
  if (prevStatus.state !== nextStatus.state) return true
  if ((prevStatus.lastError ?? '') !== (nextStatus.lastError ?? '')) return true
  if (toolNamesKey(prevTools) !== toolNamesKey(nextTools)) return true
  return false
}

export class McpDriverManager {
  private entries = new Map<string, ManagedMcpEntry>()
  private inflightListTools = new Map<string, Promise<McpToolInfo[]>>()
  private pendingCloseClients = new Set<McpClient>()
  private inflightCloses = new Set<Promise<void>>()
  private readonly clientOpts: McpClientOptions | undefined
  private readonly onStatusChanged: (() => void) | undefined
  private readonly syncConcurrency: number

  constructor(opts?: {
    clientOpts?: McpClientOptions
    onStatusChanged?: () => void
    syncConcurrency?: number
  }) {
    this.clientOpts = opts?.clientOpts
    this.onStatusChanged = opts?.onStatusChanged
    this.syncConcurrency = opts?.syncConcurrency ?? DEFAULT_INTEGRATION_SYNC_CONCURRENCY
  }

  getStatus(id: string): IntegrationRuntimeStatus {
    const e = this.entries.get(id)
    if (!e) return { state: 'disabled' }
    return {
      ...e.status,
      ...(e.tools.length > 0 ? { discoveredTools: e.tools } : {}),
    }
  }

  async sync(configs: readonly IntegrationConfig[]): Promise<void> {
    const nextIds = new Set<string>()
    const clientsToClose: McpClient[] = []
    for (const cfg of configs) {
      if (cfg.kind !== 'mcp') continue
      nextIds.add(cfg.id)
      const prev = this.entries.get(cfg.id)
      const changed = !prev || JSON.stringify(prev.config) !== JSON.stringify(cfg)
      if (!changed) continue
      this.inflightListTools.delete(cfg.id)
      const settings = cfg.settings as unknown as McpIntegrationSettings
      this.entries.set(cfg.id, {
        config: cfg,
        settings,
        tools: [],
        status: cfg.enabled ? { state: 'idle' } : { state: 'disabled' },
      })
      if (prev?.client) clientsToClose.push(prev.client)
    }
    for (const [id, entry] of [...this.entries.entries()]) {
      if (nextIds.has(id)) continue
      this.inflightListTools.delete(id)
      this.entries.delete(id)
      if (entry.client) clientsToClose.push(entry.client)
    }
    for (const client of clientsToClose) {
      this.pendingCloseClients.add(client)
    }
    await mapWithConcurrency(clientsToClose, this.syncConcurrency, async (client) => {
      await this.closeClientTracked(client)
    })
  }

  async testConnection(cfg: IntegrationConfig): Promise<IntegrationTestResult> {
    const settings = cfg.settings as unknown as McpIntegrationSettings
    const probe = new McpClient(settings, this.clientOpts)
    try {
      const init = await probe.initialize()
      const rawTools = await probe.listTools()
      const tools = rawTools.filter((t) => isMcpToolAllowed(t.name, settings))
      const entry = this.entries.get(cfg.id)
      if (entry && JSON.stringify(entry.config.settings) === JSON.stringify(cfg.settings)) {
        const prevStatus = entry.status
        const prevTools = entry.tools
        const nextStatus: IntegrationRuntimeStatus = {
          state: entry.config.enabled ? 'connected' : 'disabled',
          lastCheckedAt: Date.now(),
          discoveredTools: tools,
        }
        entry.tools = tools
        entry.status = nextStatus
        if (didMcpStatusChange(prevStatus, prevTools, nextStatus, tools)) {
          this.onStatusChanged?.()
        }
      }
      const serverLabel = init.serverInfo?.name
        ? `${init.serverInfo.name}${init.serverInfo.version ? ` v${init.serverInfo.version}` : ''}`
        : cfg.name
      return {
        ok: true,
        summary: `连接成功（${serverLabel}），发现 ${tools.length} 个可用工具`,
        tools,
        details: {
          transport: settings.transport,
          accessMode: settings.accessMode,
          ...(init.protocolVersion ? { protocolVersion: init.protocolVersion } : {}),
        },
      }
    } catch (e) {
      const secretValues = [
        ...Object.values(settings.env ?? {}),
        ...Object.values(settings.headers ?? {}),
      ].filter((v): v is string => typeof v === 'string' && v.trim().length > 0)
      const msg = redactSensitiveText(e instanceof Error ? e.message : String(e), secretValues)
      const entry = this.entries.get(cfg.id)
      if (entry && JSON.stringify(entry.config.settings) === JSON.stringify(cfg.settings)) {
        const prevStatus = entry.status
        const prevTools = entry.tools
        const nextStatus: IntegrationRuntimeStatus = {
          state: 'error',
          lastError: msg,
          lastCheckedAt: Date.now(),
        }
        entry.status = nextStatus
        if (didMcpStatusChange(prevStatus, prevTools, nextStatus, entry.tools)) {
          this.onStatusChanged?.()
        }
      }
      return { ok: false, summary: `连接失败：${msg}` }
    } finally {
      await probe.close()
    }
  }

  async listTools(id: string, opts?: { refresh?: boolean }): Promise<McpToolInfo[]> {
    const entry = this.entries.get(id)
    if (!entry) throw new Error(`MCP integration "${id}" not found`)
    if (!entry.config.enabled) throw new Error(`MCP integration "${id}" is disabled`)
    if (!opts?.refresh && entry.tools.length > 0 && entry.status.state === 'connected') {
      return entry.tools
    }
    const existing = this.inflightListTools.get(id)
    if (existing) return existing

    const run = (async (): Promise<McpToolInfo[]> => {
      const client = this.ensureClient(entry)
      try {
        const rawTools = await client.listTools()
        const filtered = rawTools.filter((t) => isMcpToolAllowed(t.name, entry.settings))
        if (this.entries.get(id) === entry && entry.client === client) {
          const prevStatus = entry.status
          const prevTools = entry.tools
          const now = Date.now()
          const nextStatus: IntegrationRuntimeStatus = {
            state: 'connected',
            lastCheckedAt: now,
            lastSyncAt: now,
            discoveredTools: filtered,
          }
          entry.tools = filtered
          entry.status = nextStatus
          if (didMcpStatusChange(prevStatus, prevTools, nextStatus, filtered)) {
            this.onStatusChanged?.()
          }
        }
        return filtered
      } catch (e) {
        const msg = e instanceof Error ? e.message : String(e)
        if (this.entries.get(id) === entry && entry.client === client) {
          const prevStatus = entry.status
          const prevTools = entry.tools
          const nextStatus: IntegrationRuntimeStatus = {
            state: 'error',
            lastError: msg,
            lastCheckedAt: Date.now(),
          }
          entry.status = nextStatus
          if (didMcpStatusChange(prevStatus, prevTools, nextStatus, entry.tools)) {
            this.onStatusChanged?.()
          }
          entry.client = undefined
        }
        await this.closeClientTracked(client)
        throw e
      }
    })().finally(() => {
      if (this.inflightListTools.get(id) === run) {
        this.inflightListTools.delete(id)
      }
    })

    this.inflightListTools.set(id, run)
    return run
  }

  async callTool(
    id: string,
    toolName: string,
    args: Record<string, unknown>,
    opts?: { readOnly?: boolean; timeoutMs?: number },
  ): Promise<McpCallResult> {
    const entry = this.entries.get(id)
    if (!entry) throw new Error(`MCP integration "${id}" not found`)
    if (!entry.config.enabled) throw new Error(`MCP integration "${id}" is disabled`)
    if (!isMcpToolAllowed(toolName, entry.settings)) {
      throw new Error(`tool "${toolName}" is blocked by MCP integration "${id}" policy`)
    }
    if (entry.tools.length === 0) {
      await this.listTools(id, { refresh: true })
    }
    const toolInfo = entry.tools.find((t) => t.name === toolName)
    if (!toolInfo) {
      throw new Error(`unknown tool "${toolName}" on MCP integration "${id}"`)
    }
    const enforceReadOnly = opts?.readOnly === true || entry.settings.accessMode === 'read_only'
    if (enforceReadOnly && !isMcpToolReadOnly(toolInfo)) {
      throw new Error(
        `MCP tool "${toolName}" on "${id}" requires read_write access (current mode: ${opts?.readOnly ? 'session read-only' : entry.settings.accessMode}). Request approval via request_mcp_access or switch accessMode in Settings -> Integrations.`,
      )
    }
    try {
      const client = this.ensureClient(entry)
      const res = await client.callTool(toolName, args, opts?.timeoutMs)
      entry.status = {
        ...entry.status,
        state: 'connected',
        lastError: undefined,
        lastSyncAt: Date.now(),
      }
      return res
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e)
      entry.status = { state: 'error', lastError: msg, lastCheckedAt: Date.now() }
      if (entry.client) {
        const toClose = entry.client
        entry.client = undefined
        await this.closeClientTracked(toClose)
      }
      throw e
    }
  }

  resolveWorkerSpecs(roleMcpIds: readonly string[] | undefined): ExternalMcpServerSpec[] {
    if (!roleMcpIds?.length) return []
    const out: ExternalMcpServerSpec[] = []
    for (const id of roleMcpIds) {
      const entry = this.entries.get(id)
      if (!entry || !entry.config.enabled) continue
      const s = entry.settings
      out.push({
        id: entry.config.id,
        name: entry.config.name,
        transport: s.transport,
        ...(s.command ? { command: s.command } : {}),
        ...(s.args ? { args: [...s.args] } : {}),
        ...(s.env ? { env: { ...s.env } } : {}),
        ...(s.url ? { url: s.url } : {}),
        ...(s.headers ? { headers: { ...s.headers } } : {}),
        accessMode: s.accessMode,
        ...(s.allowedTools ? { allowedTools: [...s.allowedTools] } : {}),
        ...(s.blockedTools ? { blockedTools: [...s.blockedTools] } : {}),
      })
    }
    return out
  }

  private closeClientTracked(client: McpClient): Promise<void> {
    this.pendingCloseClients.delete(client)
    const closing = client.close().catch(() => {})
    this.inflightCloses.add(closing)
    return closing.finally(() => {
      this.inflightCloses.delete(closing)
    })
  }

  async close(): Promise<void> {
    this.inflightListTools.clear()
    const clients: McpClient[] = [...this.pendingCloseClients]
    this.pendingCloseClients.clear()
    for (const entry of this.entries.values()) {
      if (entry.client) {
        clients.push(entry.client)
        entry.client = undefined
      }
    }
    await Promise.all([
      ...clients.map((client) => this.closeClientTracked(client)),
      ...this.inflightCloses,
    ])
    while (this.inflightCloses.size > 0) {
      await Promise.all([...this.inflightCloses])
    }
  }

  private ensureClient(entry: ManagedMcpEntry): McpClient {
    if (!entry.client) {
      entry.client = new McpClient(entry.settings, this.clientOpts)
    }
    return entry.client
  }
}
