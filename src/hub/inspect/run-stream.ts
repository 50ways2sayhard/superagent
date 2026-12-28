// On-demand incremental reader for per-Assignment run archive streams (`stream.jsonl` & `stderr.log`).
// Zero SQLite access; strictly read-only, line-boundary-safe, and secret-redacted.
import { open, type FileHandle } from 'node:fs/promises'
import { join } from 'node:path'
import { isFsNotFound, readHandleRange } from './utf8-bounds.ts'

export type RunStreamLineKind =
  | 'turn'
  | 'system'
  | 'assistant'
  | 'thinking'
  | 'tool_use'
  | 'tool_result'
  | 'result'
  | 'error'
  | 'raw'

export interface RunStreamLine {
  seq: number
  at?: number
  kind: RunStreamLineKind
  summary: string
  detail?: string
  raw: string
}

export interface RunStreamChunk {
  assignmentId: string
  running: boolean
  restricted: boolean
  restrictionReason?: string
  events: RunStreamLine[]
  stderr: string
  nextOffset: number
  nextStderrOffset: number
  totalBytes: number
  totalStderrBytes: number
  hasMore: boolean
}

const DEFAULT_MAX_BYTES = 65_536
const MAX_MAX_BYTES = 262_144
const DEFAULT_MAX_LINES = 200
const MAX_MAX_LINES = 500
const STDERR_MAX_BYTES = 32_768
const RAW_LINE_MAX_CHARS = 2_000
const DETAIL_MAX_CHARS = 2_400

const SECRET_BEARER_RE = /\b(Bearer)\s+[A-Za-z0-9._~+/=-]{8,}/g
const SECRET_KV_RE =
  /(\b(?:[A-Z0-9_]*(?:TOKEN|API_KEY|SECRET|PASSWORD|PASSWD|AUTH_HEADER|PRIVATE_KEY))[A-Z0-9_]*\s*[=:]\s*)(?:"[^"]*"|'[^']*'|\S+)/gi
const SECRET_URL_CRED_RE = /(https?:\/\/)([^/\s:@]+):([^/\s@]+)@/gi

function redactSecrets(raw: string): string {
  return raw
    .replace(SECRET_BEARER_RE, '$1 [REDACTED]')
    .replace(SECRET_KV_RE, '$1[REDACTED]')
    .replace(SECRET_URL_CRED_RE, '$1[REDACTED]@')
}

function clampText(raw: string, maxLen: number): string {
  if (raw.length <= maxLen) return raw
  return `${raw.slice(0, maxLen - 1)}…`
}

function singleLine(raw: string, maxLen = 220): string {
  return clampText(redactSecrets(raw).replace(/\s+/g, ' ').trim(), maxLen)
}

function parseTimestamp(msg: Record<string, unknown>): number | undefined {
  for (const key of ['at', 'timestamp', 'ts'] as const) {
    const v = msg[key]
    if (typeof v === 'number' && Number.isFinite(v) && v > 0) return v
    if (typeof v === 'string' && v.trim()) {
      const parsed = Date.parse(v)
      if (Number.isFinite(parsed) && parsed > 0) return parsed
    }
  }
  return undefined
}

function extractTextFromContent(content: unknown): string {
  if (typeof content === 'string') return content
  if (Array.isArray(content)) {
    return content
      .map((part) => {
        if (typeof part === 'string') return part
        if (part && typeof part === 'object') {
          const p = part as { text?: unknown; message?: unknown; thinking?: unknown }
          if (typeof p.text === 'string') return p.text
          if (typeof p.message === 'string') return p.message
          if (typeof p.thinking === 'string') return p.thinking
        }
        return ''
      })
      .filter(Boolean)
      .join('\n')
  }
  if (content && typeof content === 'object') {
    const obj = content as {
      aggregated_output?: unknown
      stdout?: unknown
      stderr?: unknown
      output?: unknown
      text?: unknown
      message?: unknown
      error?: unknown
    }
    if (typeof obj.aggregated_output === 'string') return obj.aggregated_output
    if (typeof obj.stdout === 'string' || typeof obj.stderr === 'string') {
      return [obj.stdout, obj.stderr]
        .filter((v): v is string => typeof v === 'string' && v.length > 0)
        .join('\n')
    }
    if (typeof obj.output === 'string') return obj.output
    if (typeof obj.text === 'string') return obj.text
    if (typeof obj.message === 'string') return obj.message
    if (typeof obj.error === 'string') return obj.error
  }
  return ''
}

function summarizeInputHint(input: unknown): string {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return ''
  const o = input as Record<string, unknown>
  for (const k of [
    'file_path',
    'path',
    'command',
    'cmd',
    'pattern',
    'query',
    'url',
    'description',
  ]) {
    if (typeof o[k] === 'string' && o[k].trim()) return singleLine(o[k], 160)
  }
  return ''
}

function parseStreamLine(line: string, seq: number): RunStreamLine {
  const redactedRaw = clampText(redactSecrets(line), RAW_LINE_MAX_CHARS)
  let msg: Record<string, unknown>
  try {
    const parsed = JSON.parse(line) as unknown
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return { seq, kind: 'raw', summary: singleLine(line), raw: redactedRaw }
    }
    msg = parsed as Record<string, unknown>
  } catch {
    return { seq, kind: 'raw', summary: singleLine(line), raw: redactedRaw }
  }

  const at = parseTimestamp(msg)
  const base = at !== undefined ? { seq, at, raw: redactedRaw } : { seq, raw: redactedRaw }

  if (msg.type === 'superagent.turn') {
    return { ...base, kind: 'turn', summary: `Turn: ${String(msg.purpose ?? 'work')}` }
  }

  // Claude Code stream-json
  if (msg.type === 'system') {
    const sub = typeof msg.subtype === 'string' ? msg.subtype : 'event'
    const extra = typeof msg.session_id === 'string' ? ` · session=${msg.session_id}` : ''
    return { ...base, kind: 'system', summary: singleLine(`system/${sub}${extra}`) }
  }

  if (msg.type === 'assistant') {
    const message = msg.message as { content?: unknown[]; model?: string } | undefined
    if (msg.is_api_error_message === true || message?.model === '<synthetic>') {
      const txt = extractTextFromContent(message?.content)
      return {
        ...base,
        kind: 'error',
        summary: singleLine(txt || 'API error response'),
        ...(txt ? { detail: clampText(redactSecrets(txt), DETAIL_MAX_CHARS) } : {}),
      }
    }
    const content = Array.isArray(message?.content) ? message.content : []
    const kinds: RunStreamLineKind[] = []
    const parts: string[] = []
    const details: string[] = []
    for (const rawBlock of content) {
      if (!rawBlock || typeof rawBlock !== 'object') continue
      const b = rawBlock as Record<string, unknown>
      if (b.type === 'thinking') {
        kinds.push('thinking')
        const txt = typeof b.thinking === 'string' ? b.thinking.trim() : ''
        parts.push(txt ? `thinking: ${singleLine(txt, 140)}` : 'thinking')
        if (txt) details.push(redactSecrets(txt))
      } else if (b.type === 'tool_use') {
        kinds.push('tool_use')
        const name = String(b.name ?? 'tool')
        const hint = summarizeInputHint(b.input)
        parts.push(hint ? `${name} ${hint}` : name)
        if (b.input !== undefined) details.push(redactSecrets(JSON.stringify(b.input, null, 2)))
      } else if (b.type === 'text' && typeof b.text === 'string' && b.text.trim()) {
        kinds.push('assistant')
        parts.push(singleLine(b.text, 180))
        details.push(redactSecrets(b.text.trim()))
      }
    }
    const kind: RunStreamLineKind = kinds.includes('tool_use')
      ? 'tool_use'
      : kinds.includes('assistant')
        ? 'assistant'
        : kinds.includes('thinking')
          ? 'thinking'
          : 'assistant'
    const detail =
      details.length > 0 ? clampText(details.join('\n\n'), DETAIL_MAX_CHARS) : undefined
    return {
      ...base,
      kind,
      summary: singleLine(parts.join(' · ') || 'assistant'),
      ...(detail ? { detail } : {}),
    }
  }

  if (msg.type === 'user') {
    const message = msg.message as { content?: unknown[] } | undefined
    const content = Array.isArray(message?.content) ? message.content : []
    const parts: string[] = []
    const details: string[] = []
    let hasError = false
    for (const rawBlock of content) {
      if (!rawBlock || typeof rawBlock !== 'object') continue
      const b = rawBlock as Record<string, unknown>
      if (b.type === 'tool_result') {
        const isErr = b.is_error === true
        if (isErr) hasError = true
        const txt = extractTextFromContent(b.content)
        parts.push(
          `${isErr ? 'tool_error' : 'tool_result'}${txt ? `: ${singleLine(txt, 140)}` : ''}`,
        )
        if (txt) details.push(redactSecrets(txt))
      }
    }
    const detail =
      details.length > 0 ? clampText(details.join('\n\n'), DETAIL_MAX_CHARS) : undefined
    return {
      ...base,
      kind: hasError ? 'error' : 'tool_result',
      summary: singleLine(parts.join(' · ') || 'user'),
      ...(detail ? { detail } : {}),
    }
  }

  if (msg.type === 'result') {
    const isErr = msg.is_error === true
    const txt = typeof msg.result === 'string' ? msg.result : ''
    return {
      ...base,
      kind: isErr ? 'error' : 'result',
      summary: singleLine(`${isErr ? 'result error' : 'result'}${txt ? `: ${txt}` : ''}`),
      ...(txt ? { detail: clampText(redactSecrets(txt), DETAIL_MAX_CHARS) } : {}),
    }
  }

  // Codex JSONL
  if (msg.type === 'thread.started') {
    return {
      ...base,
      kind: 'system',
      summary: singleLine(`thread.started · ${String(msg.thread_id ?? '')}`),
    }
  }
  if (msg.type === 'turn.completed') {
    const u = msg.usage as { input_tokens?: number; output_tokens?: number } | undefined
    return {
      ...base,
      kind: 'result',
      summary: `turn.completed · in=${u?.input_tokens ?? 0} out=${u?.output_tokens ?? 0}`,
    }
  }
  if (msg.type === 'turn.failed' || msg.type === 'error') {
    const errText = extractTextFromContent(
      (msg.error as { message?: unknown } | undefined)?.message ?? msg.message ?? msg.error,
    )
    return {
      ...base,
      kind: 'error',
      summary: singleLine(errText || String(msg.type)),
      ...(errText ? { detail: clampText(redactSecrets(errText), DETAIL_MAX_CHARS) } : {}),
    }
  }
  if (
    (msg.type === 'item.started' || msg.type === 'item.completed') &&
    msg.item &&
    typeof msg.item === 'object'
  ) {
    const it = msg.item as Record<string, unknown>
    const itType = String(it.type ?? 'item')
    if (itType === 'reasoning') {
      const txt = typeof it.text === 'string' ? it.text.trim() : ''
      return {
        ...base,
        kind: 'thinking',
        summary: txt ? singleLine(`reasoning: ${txt}`, 180) : `reasoning (${msg.type})`,
        ...(txt ? { detail: clampText(redactSecrets(txt), DETAIL_MAX_CHARS) } : {}),
      }
    }
    if (itType === 'agent_message') {
      const txt = typeof it.text === 'string' ? it.text.trim() : ''
      return {
        ...base,
        kind: 'assistant',
        summary: singleLine(txt || 'agent_message', 180),
        ...(txt ? { detail: clampText(redactSecrets(txt), DETAIL_MAX_CHARS) } : {}),
      }
    }
    if (itType === 'command_execution') {
      const cmd = typeof it.command === 'string' ? it.command : ''
      const out = typeof it.aggregated_output === 'string' ? it.aggregated_output : ''
      const isErr =
        it.status === 'failed' || (typeof it.exit_code === 'number' && it.exit_code !== 0)
      const detailText =
        out || (msg.type === 'item.started' && (cmd.includes('\n') || cmd.length > 120) ? cmd : '')
      return {
        ...base,
        kind: msg.type === 'item.started' ? 'tool_use' : isErr ? 'error' : 'tool_result',
        summary: singleLine(
          `shell ${cmd}${typeof it.exit_code === 'number' ? ` (exit ${it.exit_code})` : ''}`,
          180,
        ),
        ...(detailText ? { detail: clampText(redactSecrets(detailText), DETAIL_MAX_CHARS) } : {}),
      }
    }
    if (itType === 'file_change') {
      const changes = Array.isArray(it.changes)
        ? (it.changes as { path?: string; kind?: string }[])
        : []
      const detail = changes
        .map((c) => `${c.kind ?? 'change'} ${c.path ?? ''}`.trim())
        .filter(Boolean)
        .join('\n')
      return {
        ...base,
        kind: msg.type === 'item.started' ? 'tool_use' : 'tool_result',
        summary: singleLine(`file_change (${changes.length})`),
        ...(detail ? { detail: clampText(redactSecrets(detail), DETAIL_MAX_CHARS) } : {}),
      }
    }
    return {
      ...base,
      kind: msg.type === 'item.started' ? 'tool_use' : 'tool_result',
      summary: singleLine(`${itType} (${msg.type})`),
    }
  }

  // pi JSONL
  if (msg.type === 'tool_execution_start') {
    const hint = summarizeInputHint(msg.args)
    return {
      ...base,
      kind: 'tool_use',
      summary: singleLine(`${String(msg.toolName ?? 'tool')}${hint ? ` ${hint}` : ''}`, 180),
    }
  }
  if (msg.type === 'tool_execution_end') {
    const isErr = msg.isError === true
    const txt = extractTextFromContent(msg.result)
    return {
      ...base,
      kind: isErr ? 'error' : 'tool_result',
      summary: singleLine(
        `${String(msg.toolName ?? 'tool')} ${isErr ? 'error' : 'ok'}${txt ? `: ${txt}` : ''}`,
        180,
      ),
      ...(txt ? { detail: clampText(redactSecrets(txt), DETAIL_MAX_CHARS) } : {}),
    }
  }
  if (msg.type === 'message_end' && msg.message && typeof msg.message === 'object') {
    const m = msg.message as { role?: string; content?: unknown[] }
    const txt = extractTextFromContent(m.content)
    return {
      ...base,
      kind: m.role === 'assistant' ? 'assistant' : 'system',
      summary: singleLine(`${String(m.role ?? 'msg')}: ${txt}`, 180),
      ...(txt ? { detail: clampText(redactSecrets(txt), DETAIL_MAX_CHARS) } : {}),
    }
  }

  return { ...base, kind: 'system', summary: singleLine(String(msg.type ?? 'event')) }
}

async function readBytesAt(
  filePath: string,
  offset: number,
  maxBytes: number,
): Promise<{ buf: Buffer; totalBytes: number } | null> {
  let handle: FileHandle | undefined
  try {
    handle = await open(filePath, 'r')
    const st = await handle.stat()
    const totalBytes = st.size
    if (offset >= totalBytes) return { buf: Buffer.alloc(0), totalBytes }
    const toRead = Math.min(maxBytes, totalBytes - offset)
    const buf = await readHandleRange(handle, offset, toRead)
    return { buf, totalBytes }
  } catch (err) {
    if (isFsNotFound(err)) return null
    throw err
  } finally {
    await handle?.close()
  }
}

export async function readRunStream(
  archiveDir: string,
  opts: {
    assignmentId: string
    running: boolean
    offset?: number
    stderrOffset?: number
    maxBytes?: number
    maxLines?: number
  },
): Promise<RunStreamChunk> {
  const offset = Math.max(0, Math.floor(opts.offset ?? 0))
  const stderrOffset = Math.max(0, Math.floor(opts.stderrOffset ?? 0))
  const maxBytes = Math.min(
    MAX_MAX_BYTES,
    Math.max(1024, Math.floor(opts.maxBytes ?? DEFAULT_MAX_BYTES)),
  )
  const maxLines = Math.min(
    MAX_MAX_LINES,
    Math.max(1, Math.floor(opts.maxLines ?? DEFAULT_MAX_LINES)),
  )

  const events: RunStreamLine[] = []
  let nextOffset = offset
  let totalBytes = 0
  let hasMore = false

  let stderr = ''
  let nextStderrOffset = stderrOffset
  let totalStderrBytes = 0

  if (archiveDir) {
    const [streamRead, stderrRead] = await Promise.all([
      readBytesAt(join(archiveDir, 'stream.jsonl'), offset, maxBytes),
      readBytesAt(join(archiveDir, 'stderr.log'), stderrOffset, STDERR_MAX_BYTES),
    ])

    if (streamRead) {
      const { buf, totalBytes: size } = streamRead
      totalBytes = size
      if (buf.length > 0) {
        const lastNl = buf.lastIndexOf(0x0a)
        let usableEnd = lastNl >= 0 ? lastNl + 1 : 0
        if (!opts.running && offset + buf.length >= totalBytes) {
          usableEnd = buf.length
        }
        let cursor = 0
        while (cursor < usableEnd && events.length < maxLines) {
          const nlIdx = buf.indexOf(0x0a, cursor)
          const lineEnd = nlIdx >= 0 && nlIdx < usableEnd ? nlIdx : usableEnd
          const lineBytes = buf.subarray(cursor, lineEnd)
          const lineStartOffset = offset + cursor
          cursor = nlIdx >= 0 && nlIdx < usableEnd ? nlIdx + 1 : usableEnd
          const text = lineBytes.toString('utf8').replace(/\r$/, '')
          if (text.trim().length > 0) {
            events.push(parseStreamLine(text, lineStartOffset))
          }
        }
        nextOffset = offset + cursor
        hasMore =
          nextOffset < totalBytes && (events.length >= maxLines || lastNl >= 0 || !opts.running)
        // If we haven't found a newline while running and more bytes remain than what we read, report hasMore.
        if (opts.running && lastNl < 0 && offset + buf.length < totalBytes) {
          hasMore = true
        }
      }
    }

    if (stderrRead) {
      const { buf, totalBytes: size } = stderrRead
      totalStderrBytes = size
      if (buf.length > 0) {
        const lastNl = buf.lastIndexOf(0x0a)
        let usableEnd = lastNl >= 0 ? lastNl + 1 : 0
        if (!opts.running && stderrOffset + buf.length >= totalStderrBytes) {
          usableEnd = buf.length
        }
        if (usableEnd > 0) {
          stderr = redactSecrets(buf.subarray(0, usableEnd).toString('utf8'))
          nextStderrOffset = stderrOffset + usableEnd
          if (nextStderrOffset < totalStderrBytes) hasMore = true
        }
      }
    }
  }

  return {
    assignmentId: opts.assignmentId,
    running: opts.running,
    restricted: false,
    events,
    stderr,
    nextOffset,
    nextStderrOffset,
    totalBytes,
    totalStderrBytes,
    hasMore,
  }
}
