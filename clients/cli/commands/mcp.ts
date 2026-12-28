// `superagent mcp`: Read-only stdio MCP Server (JSON-RPC 2.0) exposing SuperAgent diagnostic tools
// to external agents (Claude Code, Codex, Cursor) and role-gated internal workers.
// Zero external dependencies; never writes logs to stdout.
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { createInterface } from 'node:readline'
import { ApiError, Client, formatApiError, resolveConfig } from '../client.ts'
import type { Opts } from '../options.ts'

export interface DebugRpcBackend {
  call(op: string, body?: Record<string, unknown>): Promise<any>
  close?(): void
}

interface McpToolDef {
  name: string
  op: string
  description: string
  inputSchema: Record<string, unknown>
}

const READONLY_ANNOTATIONS = {
  readOnlyHint: true,
  destructiveHint: false,
  idempotentHint: true,
  openWorldHint: false,
}

export const MCP_DEBUG_TOOLS: readonly McpToolDef[] = [
  {
    name: 'sa_debug_doctor',
    op: 'debug/doctor',
    description:
      'Run read-only SuperAgent health & state-machine invariant checks (dead/retrying queues, silent or orphaned assignments, active assignments on closed tickets, dangling plan steps, pending questions, DB hygiene).',
    inputSchema: { type: 'object', properties: {}, additionalProperties: false },
  },
  {
    name: 'sa_debug_journal',
    op: 'debug/journal',
    description:
      'Query redacted Hub journal events with pagination and filters (kind, kindPrefix, ticketId, triggerId, assignmentId, sinceMs, untilMs, afterSeq, limit).',
    inputSchema: {
      type: 'object',
      properties: {
        kind: { type: 'string', description: 'Exact journal event kind (e.g. assignment.ended)' },
        kindPrefix: {
          type: 'string',
          description: 'Prefix filter on journal event kind (e.g. effect.)',
        },
        ticketId: { type: 'string' },
        triggerId: { type: 'string' },
        assignmentId: { type: 'string' },
        sinceMs: { type: 'number', description: 'Epoch ms lower bound' },
        untilMs: { type: 'number', description: 'Epoch ms upper bound' },
        afterSeq: { type: 'number', description: 'Return entries with seq > afterSeq' },
        limit: { type: 'number', description: 'Max entries to return (1-200, default 50)' },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'sa_debug_triggers',
    op: 'debug/triggers',
    description:
      'Inspect recent triggers and routing decisions (filter by disposition such as dropped/queued/fanned_out, source, threadId, sinceMs, limit).',
    inputSchema: {
      type: 'object',
      properties: {
        disposition: { type: 'string' },
        source: { type: 'string' },
        threadId: { type: 'string' },
        sinceMs: { type: 'number' },
        untilMs: { type: 'number' },
        limit: { type: 'number' },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'sa_debug_queues',
    op: 'debug/queues',
    description:
      'Inspect effect and outbox queue counts and items (filter by queue: effect|outbox|all, state: pending|retrying|dead|all, kind, ticketId, limit).',
    inputSchema: {
      type: 'object',
      properties: {
        queue: { type: 'string', enum: ['effect', 'outbox', 'all'] },
        state: { type: 'string', enum: ['pending', 'retrying', 'dead', 'all'] },
        kind: { type: 'string' },
        ticketId: { type: 'string' },
        limit: { type: 'number' },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'sa_debug_ticket',
    op: 'debug/ticket',
    description:
      'Get a complete redacted troubleshooting view for a ticket: phase, why, assignments, reports, inputs, activities, dependencies, subscriptions, and pending queues.',
    inputSchema: {
      type: 'object',
      required: ['ticketId'],
      properties: {
        ticketId: { type: 'string', description: 'Ticket ID (e.g. T-xxxxxxxx)' },
        activityLimit: { type: 'number' },
        reportLimit: { type: 'number' },
        inputLimit: { type: 'number' },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'sa_debug_assignment',
    op: 'debug/assignment',
    description:
      'Get detailed execution metadata for a single assignment (status, role, sessionRef, attempt, depth, failure, reports, and available archive files).',
    inputSchema: {
      type: 'object',
      required: ['assignmentId'],
      properties: {
        assignmentId: { type: 'string', description: 'Assignment ID (e.g. A-xxxxxxxx)' },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'sa_debug_archive',
    op: 'debug/archive',
    description:
      'Read a paginated, redacted slice of an assignment run archive file (stderr.log, stream.jsonl, invocation.json, summary.json, context.json).',
    inputSchema: {
      type: 'object',
      required: ['assignmentId', 'file'],
      properties: {
        assignmentId: { type: 'string' },
        file: {
          type: 'string',
          enum: ['stderr.log', 'stream.jsonl', 'invocation.json', 'summary.json', 'context.json'],
        },
        tailLines: { type: 'number', description: 'Return last N lines (up to 500)' },
        offset: { type: 'number', description: 'Character offset when not using tailLines' },
        limitBytes: { type: 'number', description: 'Max bytes to return (up to 32768)' },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'sa_debug_state',
    op: 'debug/state',
    description:
      'Inspect orchestration and control-plane state tables (section: plans, questions, proposals, deps, kv, cron).',
    inputSchema: {
      type: 'object',
      required: ['section'],
      properties: {
        section: {
          type: 'string',
          enum: ['plans', 'questions', 'proposals', 'deps', 'kv', 'cron'],
        },
        status: { type: 'string' },
        limit: { type: 'number' },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'sa_debug_bundle',
    op: 'debug/bundle',
    description:
      'Export a one-shot sanitized diagnostic bundle (doctor + status + metrics + queues + recent journal + optional ticket/plan details) in JSON or Markdown.',
    inputSchema: {
      type: 'object',
      properties: {
        scope: { type: 'string', enum: ['hub', 'ticket', 'plan'] },
        ref: { type: 'string', description: 'Optional ticket ID or plan ref' },
        sinceMs: { type: 'number' },
        format: { type: 'string', enum: ['json', 'markdown'] },
      },
      additionalProperties: false,
    },
  },
]

const TOOL_BY_NAME = new Map(MCP_DEBUG_TOOLS.map((t) => [t.name, t]))

const SERVER_VERSION = (() => {
  try {
    const pkg = JSON.parse(
      readFileSync(resolve(import.meta.dirname, '../../../package.json'), 'utf8'),
    ) as { version?: string }
    return pkg.version ?? '0.1.0'
  } catch {
    return '0.1.0'
  }
})()

export interface JsonRpcRequest {
  jsonrpc?: string
  id?: string | number | null
  method: string
  params?: Record<string, unknown>
}

export interface JsonRpcResponse {
  jsonrpc: '2.0'
  id: string | number | null
  result?: unknown
  error?: { code: number; message: string; data?: unknown }
}

export async function handleMcpMessage(
  req: JsonRpcRequest,
  backend: DebugRpcBackend,
): Promise<JsonRpcResponse | null> {
  const isNotification = req.id === undefined
  const id = req.id ?? null

  if (req.method === 'notifications/initialized' || req.method === 'notifications/cancelled') {
    return null
  }

  if (req.method === 'initialize') {
    const requestedVersion =
      typeof req.params?.protocolVersion === 'string' && req.params.protocolVersion.trim()
        ? req.params.protocolVersion.trim()
        : '2024-11-05'
    return {
      jsonrpc: '2.0',
      id,
      result: {
        protocolVersion: requestedVersion,
        capabilities: {
          tools: { listChanged: false },
        },
        serverInfo: {
          name: 'superagent-debug',
          version: SERVER_VERSION,
        },
      },
    }
  }

  if (req.method === 'ping') {
    return { jsonrpc: '2.0', id, result: {} }
  }

  if (req.method === 'tools/list') {
    return {
      jsonrpc: '2.0',
      id,
      result: {
        tools: MCP_DEBUG_TOOLS.map((t) => ({
          name: t.name,
          description: t.description,
          inputSchema: t.inputSchema,
          annotations: READONLY_ANNOTATIONS,
        })),
      },
    }
  }

  if (req.method === 'tools/call') {
    const name = typeof req.params?.name === 'string' ? req.params.name : ''
    const tool = TOOL_BY_NAME.get(name)
    if (!tool) {
      return {
        jsonrpc: '2.0',
        id,
        error: { code: -32602, message: `unknown tool: ${name}` },
      }
    }
    const rawArgs = req.params?.arguments
    const args =
      rawArgs && typeof rawArgs === 'object' && !Array.isArray(rawArgs)
        ? (rawArgs as Record<string, unknown>)
        : {}
    try {
      const out = await backend.call(tool.op, args)
      const text =
        tool.op === 'debug/bundle' && out?.format === 'markdown' && typeof out.markdown === 'string'
          ? out.markdown
          : JSON.stringify(out, null, 2)
      return {
        jsonrpc: '2.0',
        id,
        result: {
          content: [{ type: 'text', text }],
          isError: false,
        },
      }
    } catch (e) {
      return {
        jsonrpc: '2.0',
        id,
        result: {
          content: [
            {
              type: 'text',
              text:
                e instanceof ApiError
                  ? formatApiError(e)
                  : e instanceof Error
                    ? e.message
                    : String(e),
            },
          ],
          isError: true,
        },
      }
    }
  }

  if (isNotification) return null
  return {
    jsonrpc: '2.0',
    id,
    error: { code: -32601, message: `method not found: ${req.method}` },
  }
}

export async function mcp(o: Opts): Promise<number> {
  let backend: DebugRpcBackend
  if (o.offline) {
    const { createOfflineDebugClient } = await import('./serve.ts')
    backend = createOfflineDebugClient({ dir: o.dir, db: o.db })
  } else {
    backend = new Client(resolveConfig(o, { allowDebugMcpToken: true }))
  }

  const rl = createInterface({ input: process.stdin, crlfDelay: Infinity })
  const write = (res: JsonRpcResponse) => {
    process.stdout.write(`${JSON.stringify(res)}\n`)
  }

  try {
    for await (const rawLine of rl) {
      const trimmed = rawLine.trim()
      if (!trimmed) continue
      let parsed: JsonRpcRequest
      try {
        parsed = JSON.parse(trimmed) as JsonRpcRequest
      } catch (e) {
        write({
          jsonrpc: '2.0',
          id: null,
          error: {
            code: -32700,
            message: `parse error: ${e instanceof Error ? e.message : String(e)}`,
          },
        })
        continue
      }
      const res = await handleMcpMessage(parsed, backend)
      if (res) write(res)
    }
  } finally {
    rl.close()
    backend.close?.()
  }
  return 0
}
