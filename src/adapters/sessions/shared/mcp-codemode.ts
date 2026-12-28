// Bridges authorized external MCP servers into pi-durable sessions via Codemode
// (`@earendil-works/pi-durable/codemode` + QuickJS WASM `CodemodeSandbox`).
// MCP tools are registered with `callers: ['tools']` so the model never sees a flat
// wall of 100+ external tool schemas; instead it discovers and composes them inside
// the sandboxed `codemode` tool (`tools.mcp__<server>__<tool>(args)`).
import { bool, obj, oneOf, opt, str } from '@earendil-works/pi-schema'
import { CodemodeSandbox } from '@earendil-works/pi-codemode'
import {
  createCodemodeExtension,
  type CodemodeNamespace,
} from '@earendil-works/pi-durable/codemode'
import {
  defineExtension,
  defineTool,
  hook,
  ToolTask,
  type Extension,
  type ToolRegistration,
} from '@earendil-works/pi-durable'
import {
  formatMcpCodemodeToolName,
  isMcpToolReadOnly,
  sanitizeMcpSegment,
  type McpAccessMode,
  type McpSessionBridge,
  type McpToolInfo,
} from '../../../domain/integration.ts'
import type { PrefixWindowFreezer } from './prefix-freeze.ts'

export const MCP_TOOLS_EXTENSION_NAME = 'sa-mcp-tools'
export const MCP_GUARD_EXTENSION_NAME = 'sa-mcp-guard'

export interface AuthorizedMcpToolSet {
  serverId: string
  serverName: string
  accessMode: McpAccessMode
  tools: McpToolInfo[]
}

export interface RequestMcpAccessArgs {
  integrationId: string
  reason: string
  enableServer?: boolean
  accessMode?: McpAccessMode
  grantToRole?: string
}

export function createRequestMcpAccessTool(opts: {
  requestMcpAccess?: (args: RequestMcpAccessArgs) => unknown
  description?: string
}): ToolRegistration {
  return defineTool({
    name: 'request_mcp_access',
    description:
      opts.description ??
      'Create a human confirmation proposal to enable an MCP integration, upgrade accessMode (`read_only` -> `read_write`), or grant it to your role.',
    parameters: obj({
      integrationId: str(),
      reason: str({ minLength: 1, maxLength: 500 }),
      enableServer: opt(bool()),
      accessMode: opt(oneOf(['read_only', 'read_write'] as const)),
      grantToRole: opt(str()),
    }),
    replay: 'safe',
    execute: async (args) => ({
      output: [
        {
          type: 'text',
          text: JSON.stringify(
            opts.requestMcpAccess
              ? opts.requestMcpAccess(args)
              : { ok: false, error: 'request_mcp_access unavailable' },
          ),
        },
      ],
    }),
  })
}

export interface McpCodemodeBundle {
  sandbox: CodemodeSandbox
  codemodeExtension: Extension
  toolsExtension: Extension
  guardExtension: Extension
  buildToolsExtension(toolSets: readonly AuthorizedMcpToolSet[]): Extension
  describeLiveState(): string
  dispose(): Promise<void>
}

function buildToolRegistration(
  serverId: string,
  serverName: string,
  accessMode: McpAccessMode,
  tool: McpToolInfo,
  bridge: McpSessionBridge,
  isReadOnly: () => boolean,
): ToolRegistration {
  const registeredName = formatMcpCodemodeToolName(serverId, tool.name)
  const rawSchema =
    tool.inputSchema && typeof tool.inputSchema === 'object' && tool.inputSchema.type === 'object'
      ? tool.inputSchema
      : { type: 'object', properties: {} }
  const readOnlyTag = isMcpToolReadOnly(tool) ? '[read-only]' : '[write]'
  return defineTool({
    name: registeredName,
    description: `[MCP ${serverName} · ${accessMode} · ${readOnlyTag}] ${tool.description ?? tool.name}`,
    parameters: rawSchema as never,
    // Hide from flat model tool list: only callable inside pi-durable `codemode` scripts!
    callers: ['tools'],
    replay: isMcpToolReadOnly(tool) ? 'safe' : 'unsafe',
    execute: async (args) => {
      const enforceReadOnly = isReadOnly() || accessMode === 'read_only'
      if (enforceReadOnly && !isMcpToolReadOnly(tool)) {
        return {
          isError: true,
          output: [
            {
              type: 'text',
              text: `MCP tool "${tool.name}" on "${serverId}" is blocked in read-only mode. Call request_mcp_access to request human approval if write access is needed.`,
            },
          ],
        }
      }
      try {
        const res = await bridge.callTool(
          serverId,
          tool.name,
          (args ?? {}) as Record<string, unknown>,
          {
            readOnly: enforceReadOnly,
          },
        )
        const outText =
          res.structuredContent !== undefined && !res.rawText
            ? JSON.stringify(res.structuredContent)
            : res.rawText || (res.isError ? 'MCP tool returned an error' : '')
        return {
          isError: res.isError,
          output: [{ type: 'text', text: outText }],
        }
      } catch (e) {
        return {
          isError: true,
          output: [{ type: 'text', text: e instanceof Error ? e.message : String(e) }],
        }
      }
    },
  })
}

export function buildMcpToolsExtension(
  toolSets: readonly AuthorizedMcpToolSet[],
  bridge: McpSessionBridge,
  isReadOnly: () => boolean,
  onMetaUpdate?: (
    meta: Map<string, { serverId: string; accessMode: McpAccessMode; tool: McpToolInfo }>,
  ) => void,
): { extension: Extension; namespaces: CodemodeNamespace[] } {
  const tools: ToolRegistration[] = []
  const namespaces: CodemodeNamespace[] = []
  const meta = new Map<string, { serverId: string; accessMode: McpAccessMode; tool: McpToolInfo }>()

  for (const set of toolSets) {
    if (!set.tools.length) continue
    namespaces.push({
      name: set.serverId,
      prefix: `mcp__${sanitizeMcpSegment(set.serverId)}__`,
      description: `MCP Server "${set.serverName}" (${set.accessMode})`,
    })
    for (const tool of set.tools) {
      const reg = buildToolRegistration(
        set.serverId,
        set.serverName,
        set.accessMode,
        tool,
        bridge,
        isReadOnly,
      )
      tools.push(reg)
      meta.set(reg.name, { serverId: set.serverId, accessMode: set.accessMode, tool })
    }
  }
  onMetaUpdate?.(meta)
  return {
    extension: defineExtension({
      name: MCP_TOOLS_EXTENSION_NAME,
      tools,
    }),
    namespaces,
  }
}

function summarizeAuthorizedToolSets(toolSets: readonly AuthorizedMcpToolSet[]): string {
  const lines: string[] = []
  const sortedSets = [...toolSets]
    .filter((s) => s.tools.length > 0)
    .sort((a, b) => a.serverId.localeCompare(b.serverId))
  for (const set of sortedSets) {
    const toolNames = [...set.tools].map((t) => t.name).sort((a, b) => a.localeCompare(b))
    lines.push(`- ${set.serverId} (${set.accessMode}): ${toolNames.join(', ')}`)
  }
  return lines.join('\n')
}

export function createMcpCodemodeBundle(opts: {
  bridge: McpSessionBridge
  isReadOnly: () => boolean
  initialToolSets?: readonly AuthorizedMcpToolSet[]
  inlineBudget?: number
  timeoutMs?: number
  prefixFreezer?: PrefixWindowFreezer
}): McpCodemodeBundle {
  const sandbox = new CodemodeSandbox({ timeoutMs: opts.timeoutMs ?? 30_000 })
  const toolMeta = new Map<
    string,
    { serverId: string; accessMode: McpAccessMode; tool: McpToolInfo }
  >()
  const setMeta = (
    next: Map<string, { serverId: string; accessMode: McpAccessMode; tool: McpToolInfo }>,
  ) => {
    toolMeta.clear()
    for (const [k, v] of next) toolMeta.set(k, v)
  }

  let liveSummary = summarizeAuthorizedToolSets(opts.initialToolSets ?? [])
  const initial = buildMcpToolsExtension(
    opts.initialToolSets ?? [],
    opts.bridge,
    opts.isReadOnly,
    setMeta,
  )
  const namespacesRef: CodemodeNamespace[] = [...initial.namespaces]

  const rawCodemodeExtension = createCodemodeExtension({
    sandbox,
    namespaces: namespacesRef,
    inlineBudget: opts.inlineBudget ?? 2000,
    models: false,
  })
  const codemodeExtension = opts.prefixFreezer
    ? opts.prefixFreezer.wrapExtensionSections(rawCodemodeExtension)
    : rawCodemodeExtension

  const guardExtension = defineExtension({
    name: MCP_GUARD_EXTENSION_NAME,
    hooks: [
      hook(ToolTask, {
        beforeTool: (call) => {
          if (!call.name.startsWith('mcp__')) return undefined
          const info = toolMeta.get(call.name)
          if (!info) return undefined
          if (
            (opts.isReadOnly() || info.accessMode === 'read_only') &&
            !isMcpToolReadOnly(info.tool)
          ) {
            return {
              block: `MCP tool "${info.tool.name}" on "${info.serverId}" requires read_write access (current mode is read-only). Call request_mcp_access to ask the user for approval.`,
            }
          }
          return undefined
        },
      }),
    ],
  })

  return {
    sandbox,
    codemodeExtension,
    toolsExtension: initial.extension,
    guardExtension,
    buildToolsExtension(toolSets) {
      liveSummary = summarizeAuthorizedToolSets(toolSets)
      const built = buildMcpToolsExtension(toolSets, opts.bridge, opts.isReadOnly, setMeta)
      namespacesRef.splice(0, namespacesRef.length, ...built.namespaces)
      return built.extension
    },
    describeLiveState() {
      return liveSummary
    },
    async dispose() {
      await sandbox.close()
    },
  }
}

export interface McpRefreshTarget {
  serverIds: readonly string[]
  isActive: () => boolean
  install: (toolSets: AuthorizedMcpToolSet[]) => void
}

export function createMcpToolsRefresher(opts: {
  getBridge: () => McpSessionBridge | undefined
  collectTargets: () => McpRefreshTarget[]
}): () => Promise<void> {
  let active: Promise<void> | undefined
  let pending = false

  const runOnce = async (): Promise<void> => {
    const bridge = opts.getBridge()
    if (!bridge) return
    const targets = opts.collectTargets()
    if (targets.length === 0) return

    const uniqueServerIds: string[] = []
    const seen = new Set<string>()
    for (const target of targets) {
      for (const sid of target.serverIds) {
        if (seen.has(sid)) continue
        seen.add(sid)
        uniqueServerIds.push(sid)
      }
    }

    let fetched: AuthorizedMcpToolSet[] = []
    if (uniqueServerIds.length > 0) {
      try {
        fetched = await bridge.toolsForServers(uniqueServerIds)
      } catch {
        // Ignore transient MCP refresh errors.
        return
      }
    }

    const byServerId = new Map<string, AuthorizedMcpToolSet>()
    for (const set of fetched) {
      byServerId.set(set.serverId, set)
    }

    for (const target of targets) {
      if (!target.isActive()) continue
      const sessionSeen = new Set<string>()
      const slice: AuthorizedMcpToolSet[] = []
      for (const sid of target.serverIds) {
        if (sessionSeen.has(sid)) continue
        sessionSeen.add(sid)
        const set = byServerId.get(sid)
        if (set) slice.push(set)
      }
      try {
        target.install(slice)
      } catch {
        // Ignore transient MCP refresh errors.
      }
    }
  }

  return () => {
    if (active) {
      pending = true
      return active
    }
    const loop = (async () => {
      try {
        do {
          pending = false
          await runOnce()
        } while (pending)
      } finally {
        active = undefined
      }
    })()
    active = loop
    return loop
  }
}
