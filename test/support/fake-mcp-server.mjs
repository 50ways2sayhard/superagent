#!/usr/bin/env node
// Standalone ESM JSON-RPC 2.0 stdio MCP server fixture for unit & E2E tests.
// Reads state JSON from FAKE_MCP_STATE_FILE (or argv[2]).
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs'
import { createInterface } from 'node:readline'

const stateFile = process.env.FAKE_MCP_STATE_FILE || process.argv[2]
const sigtermDelayMs = Number(process.env.FAKE_MCP_SIGTERM_DELAY_MS || 0)
const concurrencyLogFile = process.env.FAKE_MCP_CONCURRENCY_LOG_FILE
const mcpId = process.env.FAKE_MCP_ID || String(process.pid)
function appendConcurrencyEvent(phase, event) {
  if (concurrencyLogFile) {
    appendFileSync(
      concurrencyLogFile,
      `${JSON.stringify({ phase, id: mcpId, pid: process.pid, event, at: Date.now() })}\n`,
      'utf8',
    )
  }
}
if (sigtermDelayMs > 0) {
  let exiting = false
  // Prevent stdin EOF (sent right before SIGTERM in McpClient.close) from racing the SIGTERM handler.
  const keepAlive = setInterval(() => {}, 60_000)
  process.on('SIGTERM', () => {
    if (exiting) return
    exiting = true
    appendConcurrencyEvent('sigterm', 'enter')
    setTimeout(() => {
      clearInterval(keepAlive)
      appendConcurrencyEvent('sigterm', 'exit')
      process.exit(0)
    }, sigtermDelayMs)
  })
}

function readState() {
  if (!stateFile) {
    return { mr: { iid: 908, project: 'ios/ftphonegrowth', state: 'opened', title: 'MR 908' } }
  }
  return JSON.parse(readFileSync(stateFile, 'utf8'))
}

function writeState(state) {
  if (!stateFile) return
  writeFileSync(stateFile, JSON.stringify(state, null, 2), 'utf8')
}

function send(msg) {
  process.stdout.write(`${JSON.stringify(msg)}\n`)
}

const TOOLS = [
  {
    name: 'get_merge_request',
    description: 'Read merge request status from mock GitLab.',
    inputSchema: {
      type: 'object',
      properties: {
        project: { type: 'string' },
        iid: { type: 'number' },
      },
    },
    annotations: { readOnlyHint: true },
  },
  {
    name: 'merge_merge_request',
    description: 'Merge a merge request on mock GitLab.',
    inputSchema: {
      type: 'object',
      properties: {
        project: { type: 'string' },
        iid: { type: 'number' },
      },
    },
    annotations: { readOnlyHint: false, destructiveHint: true },
  },
  {
    name: 'get_big_blob',
    description: 'Return a large (>40KiB) text payload to verify truncation.',
    inputSchema: { type: 'object', properties: {} },
    annotations: { readOnlyHint: true },
  },
  {
    name: 'echo_env',
    description: 'Return presence of requested env var name.',
    inputSchema: {
      type: 'object',
      properties: { name: { type: 'string' } },
      required: ['name'],
    },
    annotations: { readOnlyHint: true },
  },
]

const rl = createInterface({ input: process.stdin, crlfDelay: Infinity })
rl.on('line', (line) => {
  const trimmed = line.trim()
  if (!trimmed) return
  let req
  try {
    req = JSON.parse(trimmed)
  } catch {
    return
  }
  if (req.id === undefined || req.id === null) {
    // Notification (e.g. notifications/initialized)
    return
  }
  const { id, method, params } = req
  if (method === 'initialize') {
    send({
      jsonrpc: '2.0',
      id,
      result: {
        protocolVersion: params?.protocolVersion ?? '2025-03-26',
        capabilities: { tools: {} },
        serverInfo: { name: 'fake-gitlab-mcp', version: '0.1.0' },
      },
    })
    return
  }
  if (method === 'tools/list') {
    send({ jsonrpc: '2.0', id, result: { tools: TOOLS } })
    return
  }
  if (method === 'tools/call') {
    const name = params?.name
    const args = params?.arguments ?? {}
    if (name === 'get_merge_request') {
      const state = readState()
      const mr = {
        ...state.mr,
        ...(args.project ? { project: args.project } : {}),
        ...(args.iid !== undefined ? { iid: args.iid } : {}),
      }
      send({
        jsonrpc: '2.0',
        id,
        result: {
          structuredContent: mr,
          content: [{ type: 'text', text: JSON.stringify(mr) }],
        },
      })
      return
    }
    if (name === 'merge_merge_request') {
      const state = readState()
      state.mr = { ...state.mr, state: 'merged', mergedBy: 'mcp' }
      writeState(state)
      send({
        jsonrpc: '2.0',
        id,
        result: {
          structuredContent: state.mr,
          content: [{ type: 'text', text: JSON.stringify(state.mr) }],
        },
      })
      return
    }
    if (name === 'get_big_blob') {
      send({
        jsonrpc: '2.0',
        id,
        result: {
          content: [{ type: 'text', text: 'A'.repeat(45 * 1024) }],
        },
      })
      return
    }
    if (name === 'echo_env') {
      const key = String(args.name ?? '')
      const val = process.env[key]
      send({
        jsonrpc: '2.0',
        id,
        result: {
          structuredContent: { name: key, present: val !== undefined, value: val ?? null },
          content: [
            {
              type: 'text',
              text: JSON.stringify({ name: key, present: val !== undefined, value: val ?? null }),
            },
          ],
        },
      })
      return
    }
    send({
      jsonrpc: '2.0',
      id,
      result: {
        isError: true,
        content: [{ type: 'text', text: `unknown tool: ${name}` }],
      },
    })
    return
  }
  send({
    jsonrpc: '2.0',
    id,
    error: { code: -32601, message: `method not found: ${method}` },
  })
})
