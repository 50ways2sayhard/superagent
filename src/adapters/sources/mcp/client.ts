// Zero-dependency JSON-RPC 2.0 MCP Client supporting `stdio` and Streamable `http` transports.
// Used both by Hub IntegrationRegistry (`testConnection`, `mcp_watch` poller, codemode bridge)
// and unit/e2e tests. Never leaks Hub secrets into child env.
import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process'
import { createInterface } from 'node:readline'
import { redactSensitiveText } from '../../../protocol/text.ts'
import type {
  McpCallResult,
  McpIntegrationSettings,
  McpToolInfo,
} from '../../../domain/integration.ts'
import {
  PendingRpcTracker,
  StderrTailBuffer,
  buildSafeStdioEnv,
  terminateChildProcess,
} from '../stdio-process.ts'

const MAX_TOOL_OUTPUT_BYTES = 32 * 1024
const DEFAULT_TIMEOUT_MS = 30_000
const MCP_PROTOCOL_VERSION = '2025-03-26'
const MCP_SIGKILL_DELAY_MS = 2_000

interface JsonRpcResponse {
  jsonrpc?: string
  id?: string | number | null
  result?: any
  error?: { code?: number; message?: string; data?: unknown }
}

export interface McpClientOptions {
  fetchImpl?: typeof fetch
  protocolVersion?: string
  /** Optional safe base env keys forwarded to stdio MCP processes. */
  baseEnv?: NodeJS.ProcessEnv
}

function clampTextOutput(
  raw: string,
  maxBytes = MAX_TOOL_OUTPUT_BYTES,
): { text: string; truncated: boolean } {
  if (Buffer.byteLength(raw, 'utf8') <= maxBytes) return { text: raw, truncated: false }
  const buf = Buffer.from(raw, 'utf8').subarray(0, maxBytes)
  return { text: `${buf.toString('utf8')}\n…(truncated)`, truncated: true }
}

function normalizeMcpTool(raw: any): McpToolInfo | null {
  const name = typeof raw?.name === 'string' ? raw.name.trim() : ''
  if (!name) return null
  const ann = raw?.annotations && typeof raw.annotations === 'object' ? raw.annotations : undefined
  return {
    name,
    ...(typeof raw.description === 'string' && raw.description.trim()
      ? { description: raw.description.trim() }
      : {}),
    ...(raw.inputSchema && typeof raw.inputSchema === 'object'
      ? { inputSchema: raw.inputSchema as Record<string, unknown> }
      : {}),
    ...(typeof ann?.readOnlyHint === 'boolean' ? { readOnlyHint: ann.readOnlyHint } : {}),
    ...(typeof ann?.destructiveHint === 'boolean' ? { destructiveHint: ann.destructiveHint } : {}),
  }
}

function normalizeCallResult(raw: any): McpCallResult {
  const content = Array.isArray(raw?.content)
    ? (raw.content.filter((c: unknown) => c && typeof c === 'object') as McpCallResult['content'])
    : []
  const rawTextParts = content
    .filter((c) => c.type === 'text' && typeof c.text === 'string')
    .map((c) => String(c.text))
  const joined =
    rawTextParts.length > 0
      ? rawTextParts.join('\n')
      : raw?.structuredContent !== undefined
        ? JSON.stringify(raw.structuredContent)
        : ''
  const clamped = clampTextOutput(joined)
  const clampedContent = clamped.truncated
    ? [{ type: 'text', text: clamped.text }]
    : content.length > 0
      ? content
      : clamped.text
        ? [{ type: 'text', text: clamped.text }]
        : []
  return {
    content: clampedContent,
    ...(raw?.structuredContent !== undefined ? { structuredContent: raw.structuredContent } : {}),
    isError: raw?.isError === true,
    rawText: clamped.text,
    truncated: clamped.truncated,
  }
}

function parseSseJson(body: string, expectedId: number): JsonRpcResponse | null {
  const lines = body.split(/\r?\n/)
  const dataBuf: string[] = []
  let last: JsonRpcResponse | null = null
  const flush = () => {
    if (dataBuf.length === 0) return
    const payload = dataBuf.join('\n').trim()
    dataBuf.length = 0
    if (!payload || payload === '[DONE]') return
    try {
      const parsed = JSON.parse(payload) as JsonRpcResponse
      last = parsed
    } catch {
      // Ignore malformed SSE chunks.
    }
  }
  for (const line of lines) {
    if (line.startsWith('data:')) {
      dataBuf.push(line.slice(5).trimStart())
    } else if (line.trim() === '') {
      flush()
      if (last && (last as JsonRpcResponse).id === expectedId) return last
    }
  }
  flush()
  return last
}

export class McpClient {
  private readonly settings: McpIntegrationSettings
  private readonly fetchImpl: typeof fetch
  private readonly protocolVersion: string
  private readonly baseEnv: NodeJS.ProcessEnv
  private initialized = false
  private closed = false
  private proc: ChildProcessWithoutNullStreams | undefined
  private readonly pending = new PendingRpcTracker<JsonRpcResponse>()
  private readonly stderr = new StderrTailBuffer()
  private sessionId: string | undefined
  private serverInfo: { name?: string; version?: string } | undefined

  constructor(settings: McpIntegrationSettings, opts?: McpClientOptions) {
    this.settings = settings
    this.fetchImpl = opts?.fetchImpl ?? fetch
    this.protocolVersion = opts?.protocolVersion ?? MCP_PROTOCOL_VERSION
    this.baseEnv = opts?.baseEnv ?? process.env
  }

  get info(): { name?: string; version?: string } | undefined {
    return this.serverInfo
  }

  private secretValues(): string[] {
    const out: string[] = []
    if (this.settings.env) {
      for (const v of Object.values(this.settings.env)) {
        if (typeof v === 'string' && v.trim()) out.push(v)
      }
    }
    if (this.settings.headers) {
      for (const v of Object.values(this.settings.headers)) {
        if (typeof v === 'string' && v.trim()) out.push(v)
      }
    }
    return out
  }

  async initialize(
    timeoutMs = this.settings.timeoutMs ?? DEFAULT_TIMEOUT_MS,
  ): Promise<{ protocolVersion?: string; serverInfo?: { name?: string; version?: string } }> {
    if (this.closed) throw new Error('MCP client is closed')
    if (this.initialized)
      return { protocolVersion: this.protocolVersion, serverInfo: this.serverInfo }
    if (this.settings.transport === 'stdio') this.ensureStdioProcess()
    const res = await this.request(
      'initialize',
      {
        protocolVersion: this.protocolVersion,
        capabilities: {},
        clientInfo: { name: 'superagent-hub', version: '0.1.0' },
      },
      timeoutMs,
    )
    if (res?.serverInfo && typeof res.serverInfo === 'object') {
      this.serverInfo = {
        ...(typeof res.serverInfo.name === 'string' ? { name: res.serverInfo.name } : {}),
        ...(typeof res.serverInfo.version === 'string' ? { version: res.serverInfo.version } : {}),
      }
    }
    await this.notify('notifications/initialized', {})
    this.initialized = true
    return {
      ...(typeof res?.protocolVersion === 'string' ? { protocolVersion: res.protocolVersion } : {}),
      ...(this.serverInfo ? { serverInfo: this.serverInfo } : {}),
    }
  }

  async listTools(
    timeoutMs = this.settings.timeoutMs ?? DEFAULT_TIMEOUT_MS,
  ): Promise<McpToolInfo[]> {
    await this.initialize(timeoutMs)
    const out: McpToolInfo[] = []
    let cursor: string | undefined
    for (let page = 0; page < 20; page++) {
      const res = await this.request('tools/list', cursor ? { cursor } : {}, timeoutMs)
      const list = Array.isArray(res?.tools) ? res.tools : []
      for (const raw of list) {
        const tool = normalizeMcpTool(raw)
        if (tool) out.push(tool)
      }
      cursor =
        typeof res?.nextCursor === 'string' && res.nextCursor.trim() ? res.nextCursor : undefined
      if (!cursor) break
    }
    return out
  }

  async callTool(
    name: string,
    args: Record<string, unknown>,
    timeoutMs = this.settings.timeoutMs ?? DEFAULT_TIMEOUT_MS,
  ): Promise<McpCallResult> {
    await this.initialize(timeoutMs)
    const res = await this.request('tools/call', { name, arguments: args ?? {} }, timeoutMs)
    return normalizeCallResult(res)
  }

  async close(): Promise<void> {
    if (this.closed) return
    this.closed = true
    this.pending.failAll(new Error('MCP client closed'))
    const proc = this.proc
    this.proc = undefined
    if (proc && proc.exitCode === null && !proc.killed) {
      await terminateChildProcess(proc, {
        gracefulStopMs: 0,
        sigkillDelayMs: MCP_SIGKILL_DELAY_MS,
      })
    }
  }

  private ensureStdioProcess(): void {
    if (this.proc) return
    const cmd = this.settings.command?.trim()
    if (!cmd) throw new Error('MCP stdio transport missing command')
    const proc = spawn(cmd, this.settings.args ?? [], {
      stdio: ['pipe', 'pipe', 'pipe'],
      env: buildSafeStdioEnv(this.baseEnv, undefined, this.settings.env),
    })
    proc.stdin.on('error', () => {
      // Ignore EPIPE / ERR_STREAM_WRITE_AFTER_END when child exits during write or shutdown.
    })
    this.proc = proc
    this.stderr.clear()

    const rl = createInterface({ input: proc.stdout, crlfDelay: Infinity })
    rl.on('line', (line) => {
      const trimmed = line.trim()
      if (!trimmed) return
      let msg: JsonRpcResponse
      try {
        msg = JSON.parse(trimmed) as JsonRpcResponse
      } catch {
        return
      }
      if (typeof msg.id === 'number') {
        this.pending.resolve(msg.id, msg)
      }
    })

    proc.stderr.on('data', (chunk: Buffer) => {
      this.stderr.append(chunk)
    })

    const failAll = (reason: string) => {
      const rawStderr = this.stderr.trimmed()
      const safeStderr = rawStderr
        ? redactSensitiveText(rawStderr, this.secretValues()).slice(-400)
        : ''
      const suffix = safeStderr ? ` (stderr: ${safeStderr})` : ''
      const err = new Error(`${redactSensitiveText(reason, this.secretValues())}${suffix}`)
      this.pending.failAll(err)
      this.proc = undefined
      this.initialized = false
    }

    proc.on('error', (err) => failAll(`MCP process error: ${err.message}`))
    proc.on('exit', (code, signal) => {
      if (!this.closed)
        failAll(`MCP process exited (code=${String(code)}, signal=${String(signal)})`)
    })
  }

  private async notify(method: string, params: Record<string, unknown>): Promise<void> {
    const payload = JSON.stringify({ jsonrpc: '2.0', method, params })
    if (this.settings.transport === 'stdio') {
      if (!this.proc || this.proc.stdin.destroyed) return
      try {
        this.proc.stdin.write(`${payload}\n`)
      } catch {
        // Notifications are best-effort.
      }
      return
    }
    const url = this.settings.url
    if (!url) return
    try {
      await this.fetchImpl(url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          accept: 'application/json, text/event-stream',
          ...(this.settings.headers ?? {}),
          ...(this.sessionId ? { 'mcp-session-id': this.sessionId } : {}),
        },
        body: payload,
      })
    } catch {
      // Notifications are best-effort.
    }
  }

  private async request(
    method: string,
    params: Record<string, unknown>,
    timeoutMs: number,
  ): Promise<any> {
    if (this.closed) throw new Error('MCP client is closed')
    const id = this.pending.nextId()
    const body = JSON.stringify({ jsonrpc: '2.0', id, method, params })

    if (this.settings.transport === 'stdio') {
      this.ensureStdioProcess()
      const proc = this.proc!
      const promise = this.pending.register(
        id,
        timeoutMs,
        () => new Error(`MCP request "${method}" timed out after ${timeoutMs}ms`),
      )
      try {
        proc.stdin.write(`${body}\n`, (err) => {
          if (err) this.pending.reject(id, err)
        })
      } catch (err) {
        this.pending.reject(id, err instanceof Error ? err : new Error(String(err)))
      }
      const res = await promise
      if (res.error)
        throw new Error(
          `MCP error (${res.error.code ?? -32000}): ${redactSensitiveText(res.error.message ?? 'unknown error', this.secretValues())}`,
        )
      return res.result
    }

    const url = this.settings.url
    if (!url) throw new Error('MCP http transport missing url')
    const controller = new AbortController()
    const timer = setTimeout(() => controller.abort(), timeoutMs)
    timer.unref()
    try {
      const resp = await this.fetchImpl(url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          accept: 'application/json, text/event-stream',
          ...(this.settings.headers ?? {}),
          ...(this.sessionId ? { 'mcp-session-id': this.sessionId } : {}),
        },
        body,
        signal: controller.signal,
      })
      const sid = resp.headers.get('mcp-session-id')
      if (sid) this.sessionId = sid
      if (!resp.ok) {
        const errBody = await resp.text().catch(() => '')
        const safeBody = errBody
          ? redactSensitiveText(errBody, this.secretValues()).slice(0, 300)
          : ''
        throw new Error(`MCP HTTP ${resp.status}: ${safeBody || resp.statusText}`)
      }
      const contentType = resp.headers.get('content-type') ?? ''
      const text = await resp.text()
      const parsed = contentType.includes('text/event-stream')
        ? parseSseJson(text, id)
        : (JSON.parse(text) as JsonRpcResponse)
      if (!parsed) throw new Error(`MCP HTTP response for "${method}" was empty`)
      if (parsed.error)
        throw new Error(
          `MCP error (${parsed.error.code ?? -32000}): ${redactSensitiveText(parsed.error.message ?? 'unknown error', this.secretValues())}`,
        )
      return parsed.result
    } finally {
      clearTimeout(timer)
    }
  }
}
