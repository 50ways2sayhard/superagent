// Read-only analysis of a per-Assignment run archive (<workRoot>/.runs/<assignment>/):
// extracts proportional timing breakdown, sanitized side-effect audit (`effects`), and
// collapsible execution steps from `summary.json` and `stream.jsonl`.
// Standing Rule #1: never expose untrusted file contents or full command stdout.
import { open, readFile, stat, type FileHandle } from 'node:fs/promises'
import { join } from 'node:path'
import { isFsNotFound, trimTrailingIncompleteUtf8 } from './utf8-bounds.ts'

export interface RunTimingBreakdown {
  generationMs: number
  readSearchMs: number
  commandMs: number
  toolMs: number
  totalMs: number
}

export type RunEffectKind = 'fs.read' | 'fs.write' | 'shell' | 'tool'

export interface RunEffectEntry {
  kind: RunEffectKind
  target: string
  failed?: boolean
  count: number
}

export interface RunStepEntry {
  index: number
  kind: 'thinking' | 'tool' | 'text'
  label: string
  durationMs?: number
  failed?: boolean
}

export interface RunAnalysis {
  timingBreakdown: RunTimingBreakdown
  effects: RunEffectEntry[]
  steps: RunStepEntry[]
  stepCount: number
}

export interface RunAnalysisCacheStats {
  size: number
  maxEntries: number
  hits: number
  misses: number
  deduped: number
  evictions: number
}

type TimingBucket = 'generationMs' | 'readSearchMs' | 'commandMs' | 'toolMs'

const MAX_STREAM_BYTES = 32 * 1024 * 1024
const STREAM_CHUNK_BYTES = 256 * 1024
const MAX_EFFECTS = 50
const MAX_STEPS = 100
const MAX_CACHE_ENTRIES = 128

interface RawStep {
  kind: 'thinking' | 'tool' | 'text'
  label: string
  bucket: TimingBucket
  at?: number
  failed?: boolean
}

interface RawEffect {
  kind: RunEffectKind
  target: string
  failed: boolean
}

interface ToolUseRef {
  stepIdx: number
  effectIdx: number
  bucket: TimingBucket
}

interface IncrementalParserState {
  steps: RunStepEntry[]
  rawEffects: RawEffect[]
  toolUseIndex: Map<string, ToolUseRef>
  stepCount: number
  hasNonEmptyLines: boolean
  hasMeasuredTimestamps: boolean
  prevTs: number | undefined
  measuredBuckets: Record<TimingBucket, number>
  fallbackWeights: Record<TimingBucket, number>
}

interface ParsedArchiveAggregate {
  summaryDurationMs: number | undefined
  hasNonEmptyLines: boolean
  hasMeasuredTimestamps: boolean
  measuredBuckets: Record<TimingBucket, number>
  fallbackWeights: Record<TimingBucket, number>
  effects: RunEffectEntry[]
  steps: RunStepEntry[]
  stepCount: number
}

interface CachedArchiveEntry extends IncrementalParserState {
  fingerprint: string
  summaryFingerprint: string
  hasSummary: boolean
  summaryStartedAt: number | undefined
  inode: number | undefined
  bytesRead: number
  truncated: boolean
  lineCarry: string
  pendingUtf8: Buffer
  aggregate: ParsedArchiveAggregate
}

type StatOutcome =
  | { status: 'ok'; fingerprint: string; ino: number; size: number }
  | { status: 'missing'; fingerprint: 'missing' }
  | { status: 'error' }

const analysisCache = new Map<string, CachedArchiveEntry>()
const inFlightAnalyses = new Map<string, Promise<ParsedArchiveAggregate | undefined>>()
const cacheStats = {
  hits: 0,
  misses: 0,
  deduped: 0,
  evictions: 0,
}

export function getRunAnalysisCacheStats(): RunAnalysisCacheStats {
  return {
    size: analysisCache.size,
    maxEntries: MAX_CACHE_ENTRIES,
    hits: cacheStats.hits,
    misses: cacheStats.misses,
    deduped: cacheStats.deduped,
    evictions: cacheStats.evictions,
  }
}

export function clearRunAnalysisCache(): void {
  analysisCache.clear()
  cacheStats.hits = 0
  cacheStats.misses = 0
  cacheStats.deduped = 0
  cacheStats.evictions = 0
}

function formatStatFingerprint(st: {
  ino: number
  size: number
  mtimeMs: number
  ctimeMs: number
}): string {
  return `${st.ino}:${st.size}:${st.mtimeMs}:${st.ctimeMs}`
}

async function statArchiveFile(filePath: string): Promise<StatOutcome> {
  try {
    const st = await stat(filePath)
    return {
      status: 'ok',
      fingerprint: formatStatFingerprint(st),
      ino: st.ino,
      size: st.size,
    }
  } catch (err) {
    if (isFsNotFound(err)) return { status: 'missing', fingerprint: 'missing' }
    return { status: 'error' }
  }
}

function putCacheEntry(archiveDir: string, entry: CachedArchiveEntry): void {
  if (analysisCache.has(archiveDir)) {
    analysisCache.delete(archiveDir)
  } else if (analysisCache.size >= MAX_CACHE_ENTRIES) {
    const oldestKey = analysisCache.keys().next().value
    if (oldestKey !== undefined) {
      analysisCache.delete(oldestKey)
      cacheStats.evictions++
    }
  }
  analysisCache.set(archiveDir, entry)
}

function yieldToEventLoop(): Promise<void> {
  return new Promise((resolve) => setImmediate(resolve))
}

const READ_SEARCH_TOOLS = new Set([
  'read',
  'read_file',
  'glob',
  'grep',
  'ls',
  'list_dir',
  'find',
  'search',
  'web_search',
  'web_fetch',
  'ripgrep',
])

const WRITE_EDIT_TOOLS = new Set([
  'write',
  'write_file',
  'edit',
  'edit_file',
  'multi_edit',
  'notebookedit',
  'apply_patch',
])

const SHELL_TOOLS = new Set(['bash', 'shell', 'run_command', 'exec'])

function sanitizeTarget(raw: unknown, fallback: string): string {
  const s = typeof raw === 'string' ? raw : ''
  const firstLine = s.split(/\r?\n/, 1)[0]?.replace(/\s+/g, ' ').trim() ?? ''
  if (!firstLine) return fallback
  return firstLine.length > 100 ? `${firstLine.slice(0, 99)}…` : firstLine
}

function classifyTool(
  rawName: unknown,
  input?: Record<string, unknown>,
): { bucket: TimingBucket; kind: RunEffectKind; target: string; label: string } {
  const name = typeof rawName === 'string' && rawName.trim() ? rawName.trim() : 'tool'
  const lower = name.toLowerCase()
  if (READ_SEARCH_TOOLS.has(lower)) {
    const target = sanitizeTarget(
      input?.file_path ?? input?.path ?? input?.pattern ?? input?.query ?? input?.url,
      name,
    )
    return { bucket: 'readSearchMs', kind: 'fs.read', target, label: `${name} ${target}` }
  }
  if (WRITE_EDIT_TOOLS.has(lower)) {
    const target = sanitizeTarget(input?.file_path ?? input?.path, name)
    return { bucket: 'toolMs', kind: 'fs.write', target, label: `${name} ${target}` }
  }
  if (SHELL_TOOLS.has(lower)) {
    const target = sanitizeTarget(input?.command ?? input?.cmd, name)
    return { bucket: 'commandMs', kind: 'shell', target, label: `${name}: ${target}` }
  }
  const target = sanitizeTarget(input?.path ?? input?.file_path ?? input?.url, name)
  return {
    bucket: 'toolMs',
    kind: 'tool',
    target,
    label: target === name ? name : `${name} ${target}`,
  }
}

function eventTimestamp(msg: Record<string, unknown>): number | undefined {
  for (const k of ['at', 'timestamp', 'ts'] as const) {
    const v = msg[k]
    if (typeof v === 'number' && Number.isFinite(v) && v > 0) return v
    if (typeof v === 'string' && v.trim()) {
      const parsed = Date.parse(v)
      if (Number.isFinite(parsed) && parsed > 0) return parsed
    }
  }
  return undefined
}

function createParserState(startedAt?: number): IncrementalParserState {
  return {
    steps: [],
    rawEffects: [],
    toolUseIndex: new Map<string, ToolUseRef>(),
    stepCount: 0,
    hasNonEmptyLines: false,
    hasMeasuredTimestamps: false,
    prevTs: startedAt,
    measuredBuckets: {
      generationMs: 0,
      readSearchMs: 0,
      commandMs: 0,
      toolMs: 0,
    },
    fallbackWeights: {
      generationMs: 0,
      readSearchMs: 0,
      commandMs: 0,
      toolMs: 0,
    },
  }
}

function cloneParserState(src: IncrementalParserState): IncrementalParserState {
  return {
    steps: [...src.steps],
    rawEffects: [...src.rawEffects],
    toolUseIndex: new Map(src.toolUseIndex),
    stepCount: src.stepCount,
    hasNonEmptyLines: src.hasNonEmptyLines,
    hasMeasuredTimestamps: src.hasMeasuredTimestamps,
    prevTs: src.prevTs,
    measuredBuckets: { ...src.measuredBuckets },
    fallbackWeights: { ...src.fallbackWeights },
  }
}

function recordTimingOnState(
  state: IncrementalParserState,
  bucket: TimingBucket,
  at: number | undefined,
): void {
  if (at === undefined) return
  if (state.prevTs !== undefined && at >= state.prevTs) {
    state.measuredBuckets[bucket] += at - state.prevTs
    state.hasMeasuredTimestamps = true
  }
  state.prevTs = at
}

function recordStepOnState(
  state: IncrementalParserState,
  step: RawStep,
  attributeTiming = true,
): number {
  if (attributeTiming) recordTimingOnState(state, step.bucket, step.at)
  const stepIdx = state.stepCount++
  const weight = step.bucket === 'generationMs' ? 3 : step.bucket === 'commandMs' ? 2 : 1
  state.fallbackWeights[step.bucket] += weight
  if (stepIdx < MAX_STEPS) {
    state.steps.push({
      index: stepIdx + 1,
      kind: step.kind,
      label: step.label,
      ...(step.failed ? { failed: true } : {}),
    })
  }
  return stepIdx
}

function processJsonlLine(state: IncrementalParserState, line: string): void {
  if (line.trim().length === 0) return
  state.hasNonEmptyLines = true

  let msg: Record<string, unknown>
  try {
    const parsed = JSON.parse(line)
    if (!parsed || typeof parsed !== 'object') return
    msg = parsed as Record<string, unknown>
  } catch {
    return
  }

  const ts = eventTimestamp(msg)
  if (msg.type === 'superagent.turn') {
    if (ts !== undefined) state.prevTs = ts
    return
  }

  if (msg.type === 'system') {
    if (msg.subtype === 'api_retry') {
      const status = msg.status ?? msg.api_error_status
      const label = status !== undefined ? `API 重试 (${String(status)})` : 'API 重试'
      recordStepOnState(state, {
        kind: 'tool',
        label,
        bucket: 'generationMs',
        at: ts,
        failed: true,
      })
    } else if (ts !== undefined && state.prevTs === undefined) {
      state.prevTs = ts
    }
    return
  }

  // Claude Code stream-json
  if (msg.type === 'assistant') {
    const message = msg.message as { content?: unknown[]; model?: string } | undefined
    if (msg.is_api_error_message === true || message?.model === '<synthetic>') {
      const status = msg.api_error_status
      const label = status !== undefined ? `API 错误响应 (${String(status)})` : 'API 错误响应'
      recordStepOnState(state, {
        kind: 'text',
        label,
        bucket: 'generationMs',
        at: ts,
        failed: true,
      })
      return
    }
    const content = Array.isArray(message?.content) ? message.content : []
    // The elapsed time up to an assistant frame is model generation time.
    recordTimingOnState(state, 'generationMs', ts)
    for (const rawBlock of content) {
      if (!rawBlock || typeof rawBlock !== 'object') continue
      const block = rawBlock as Record<string, unknown>
      if (block.type === 'thinking') {
        recordStepOnState(
          state,
          { kind: 'thinking', label: '思考推理', bucket: 'generationMs', at: ts },
          false,
        )
      } else if (block.type === 'tool_use') {
        const input =
          block.input && typeof block.input === 'object'
            ? (block.input as Record<string, unknown>)
            : undefined
        const cls = classifyTool(block.name, input)
        const stepIdx = recordStepOnState(
          state,
          { kind: 'tool', label: cls.label, bucket: cls.bucket, at: ts },
          false,
        )
        state.rawEffects.push({ kind: cls.kind, target: cls.target, failed: false })
        const effectIdx = state.rawEffects.length - 1
        if (typeof block.id === 'string' && block.id) {
          state.toolUseIndex.set(block.id, { stepIdx, effectIdx, bucket: cls.bucket })
        }
      } else if (block.type === 'text' && typeof block.text === 'string' && block.text.trim()) {
        recordStepOnState(
          state,
          { kind: 'text', label: '生成输出', bucket: 'generationMs', at: ts },
          false,
        )
      }
    }
    return
  }

  if (msg.type === 'user') {
    const message = msg.message as { content?: unknown[] } | undefined
    const content = Array.isArray(message?.content) ? message.content : []
    let resultBucket: TimingBucket | undefined
    for (const rawBlock of content) {
      if (!rawBlock || typeof rawBlock !== 'object') continue
      const block = rawBlock as Record<string, unknown>
      if (block.type === 'tool_result' && typeof block.tool_use_id === 'string') {
        const tracked = state.toolUseIndex.get(block.tool_use_id)
        if (tracked) {
          resultBucket ??= tracked.bucket
          if (block.is_error === true) {
            if (tracked.stepIdx < state.steps.length && !state.steps[tracked.stepIdx].failed) {
              state.steps[tracked.stepIdx] = { ...state.steps[tracked.stepIdx], failed: true }
            }
            if (!state.rawEffects[tracked.effectIdx].failed) {
              state.rawEffects[tracked.effectIdx] = {
                ...state.rawEffects[tracked.effectIdx],
                failed: true,
              }
            }
          }
        }
      }
    }
    // Time between assistant tool_use and user tool_result belongs to that tool's execution bucket.
    if (resultBucket) recordTimingOnState(state, resultBucket, ts)
    return
  }

  // Codex JSONL
  if (msg.type === 'item.completed' && msg.item && typeof msg.item === 'object') {
    const item = msg.item as Record<string, unknown>
    if (item.type === 'command_execution') {
      const target = sanitizeTarget(item.command, 'shell')
      const failed = typeof item.exit_code === 'number' && item.exit_code !== 0
      recordStepOnState(state, {
        kind: 'tool',
        label: `shell: ${target}`,
        bucket: 'commandMs',
        at: ts,
        ...(failed ? { failed: true } : {}),
      })
      state.rawEffects.push({ kind: 'shell', target, failed })
    } else if (item.type === 'file_change') {
      const changes = Array.isArray(item.changes) ? (item.changes as Record<string, unknown>[]) : []
      const target = sanitizeTarget(item.path ?? changes[0]?.path, 'file_change')
      recordStepOnState(state, { kind: 'tool', label: `edit ${target}`, bucket: 'toolMs', at: ts })
      state.rawEffects.push({ kind: 'fs.write', target, failed: false })
    } else if (item.type === 'web_search') {
      const target = sanitizeTarget(item.query, 'web_search')
      recordStepOnState(state, {
        kind: 'tool',
        label: `web_search ${target}`,
        bucket: 'readSearchMs',
        at: ts,
      })
      state.rawEffects.push({ kind: 'fs.read', target, failed: false })
    } else if (item.type === 'mcp_tool_call') {
      const target = sanitizeTarget(
        `${String(item.server ?? 'mcp')}.${String(item.tool ?? 'tool')}`,
        'mcp',
      )
      const failed = item.status === 'failed'
      recordStepOnState(state, {
        kind: 'tool',
        label: target,
        bucket: 'toolMs',
        at: ts,
        ...(failed ? { failed: true } : {}),
      })
      state.rawEffects.push({ kind: 'tool', target, failed })
    } else if (item.type === 'reasoning') {
      recordStepOnState(state, {
        kind: 'thinking',
        label: '思考推理',
        bucket: 'generationMs',
        at: ts,
      })
    } else if (item.type === 'agent_message') {
      recordStepOnState(state, {
        kind: 'text',
        label: '生成输出',
        bucket: 'generationMs',
        at: ts,
      })
    }
    return
  }

  // pi JSONL
  if (msg.type === 'tool_execution_start') {
    const args =
      msg.args && typeof msg.args === 'object' ? (msg.args as Record<string, unknown>) : undefined
    const cls = classifyTool(msg.toolName, args)
    const stepIdx = recordStepOnState(state, {
      kind: 'tool',
      label: cls.label,
      bucket: cls.bucket,
      at: ts,
    })
    state.rawEffects.push({ kind: cls.kind, target: cls.target, failed: false })
    const effectIdx = state.rawEffects.length - 1
    if (typeof msg.toolCallId === 'string' && msg.toolCallId) {
      state.toolUseIndex.set(msg.toolCallId, { stepIdx, effectIdx, bucket: cls.bucket })
    }
    return
  }

  if (msg.type === 'tool_execution_end') {
    if (msg.isError === true && typeof msg.toolCallId === 'string') {
      const tracked = state.toolUseIndex.get(msg.toolCallId)
      if (tracked) {
        if (tracked.stepIdx < state.steps.length && !state.steps[tracked.stepIdx].failed) {
          state.steps[tracked.stepIdx] = { ...state.steps[tracked.stepIdx], failed: true }
        }
        if (!state.rawEffects[tracked.effectIdx].failed) {
          state.rawEffects[tracked.effectIdx] = {
            ...state.rawEffects[tracked.effectIdx],
            failed: true,
          }
        }
      }
    }
    return
  }

  if (msg.type === 'message_end') {
    const message = msg.message as { role?: string } | undefined
    if (message?.role === 'assistant') {
      recordStepOnState(state, {
        kind: 'text',
        label: '生成输出',
        bucket: 'generationMs',
        at: ts,
      })
    }
  }
}

function buildEffects(rawEffects: readonly RawEffect[]): RunEffectEntry[] {
  const effectMap = new Map<string, RunEffectEntry>()
  for (const eff of rawEffects) {
    const key = `${eff.kind}|${eff.target}|${eff.failed ? '1' : '0'}`
    const existing = effectMap.get(key)
    if (existing) {
      existing.count++
    } else if (effectMap.size < MAX_EFFECTS) {
      effectMap.set(key, {
        kind: eff.kind,
        target: eff.target,
        ...(eff.failed ? { failed: true } : {}),
        count: 1,
      })
    }
  }
  return [...effectMap.values()]
}

function buildAggregate(
  summaryDurationMs: number | undefined,
  committed: IncrementalParserState,
  lineCarry: string,
  pendingUtf8: Buffer,
  truncated: boolean,
): ParsedArchiveAggregate {
  const hasTrailingBytes = pendingUtf8.length > 0 && !truncated
  const hasTrailing = lineCarry.length > 0 || hasTrailingBytes
  let effective = committed
  if (hasTrailing) {
    const trailing = hasTrailingBytes ? lineCarry + pendingUtf8.toString('utf8') : lineCarry
    const finalLine = trailing.endsWith('\r') ? trailing.slice(0, -1) : trailing
    if (finalLine.trim().length > 0) {
      effective = cloneParserState(committed)
      processJsonlLine(effective, finalLine)
    }
  }
  return {
    summaryDurationMs,
    hasNonEmptyLines: effective.hasNonEmptyLines,
    hasMeasuredTimestamps: effective.hasMeasuredTimestamps,
    measuredBuckets: { ...effective.measuredBuckets },
    fallbackWeights: { ...effective.fallbackWeights },
    effects: buildEffects(effective.rawEffects),
    steps: effective.steps.map((s) => ({ ...s })),
    stepCount: effective.stepCount,
  }
}

async function parseRunArchiveAggregate(
  summaryPath: string,
  streamPath: string,
  expectedStreamFingerprint: string | undefined,
  summaryFingerprint: string | undefined,
  resumeFrom?: CachedArchiveEntry,
): Promise<{
  aggregate: ParsedArchiveAggregate | undefined
  cacheEntry: CachedArchiveEntry | undefined
  cacheable: boolean
}> {
  let hasSummary = false
  let summaryStartedAt: number | undefined
  let summaryDurationMs: number | undefined

  if (resumeFrom && summaryFingerprint === resumeFrom.summaryFingerprint) {
    hasSummary = resumeFrom.hasSummary
    summaryStartedAt = resumeFrom.summaryStartedAt
    summaryDurationMs = resumeFrom.aggregate.summaryDurationMs
  } else {
    let summary: {
      durationMs?: number
      startedAt?: number
      endedAt?: number
      firstEventAt?: number
    } = {}
    try {
      const rawSummary = await readFile(summaryPath, 'utf8')
      hasSummary = true
      const parsed = JSON.parse(rawSummary)
      if (parsed && typeof parsed === 'object') summary = parsed
    } catch (err) {
      if (!isFsNotFound(err)) {
        // Ignore malformed or unreadable summary.json
        hasSummary = true
      }
    }
    summaryStartedAt = typeof summary.startedAt === 'number' ? summary.startedAt : undefined
    summaryDurationMs =
      typeof summary.durationMs === 'number' && summary.durationMs >= 0
        ? Math.round(summary.durationMs)
        : typeof summary.startedAt === 'number' &&
            typeof summary.endedAt === 'number' &&
            summary.endedAt >= summary.startedAt
          ? Math.round(summary.endedAt - summary.startedAt)
          : undefined
  }

  let state = createParserState(summaryStartedAt)
  let hasStream = false
  let cacheable = expectedStreamFingerprint !== undefined && summaryFingerprint !== undefined
  let inode: number | undefined
  let bytesReadTotal = 0
  let truncated = false
  let lineCarry = ''
  let pendingUtf8: Buffer = Buffer.alloc(0)
  let handle: FileHandle | undefined

  try {
    handle = await open(streamPath, 'r')
    hasStream = true
    const startStat = await handle.stat()
    if (cacheable && formatStatFingerprint(startStat) !== expectedStreamFingerprint) {
      cacheable = false
    }
    inode = startStat.ino
    const toRead = Math.min(startStat.size, MAX_STREAM_BYTES)
    truncated = startStat.size > MAX_STREAM_BYTES

    const canResume =
      resumeFrom !== undefined &&
      summaryFingerprint === resumeFrom.summaryFingerprint &&
      resumeFrom.inode !== undefined &&
      startStat.ino === resumeFrom.inode &&
      startStat.size >= resumeFrom.bytesRead

    let offset = 0
    if (canResume) {
      state = cloneParserState(resumeFrom)
      offset = resumeFrom.bytesRead
      lineCarry = resumeFrom.lineCarry
      pendingUtf8 =
        resumeFrom.pendingUtf8.length > 0 ? Buffer.from(resumeFrom.pendingUtf8) : Buffer.alloc(0)
    }

    if (offset < toRead) {
      const chunkBuf = Buffer.allocUnsafe(Math.min(STREAM_CHUNK_BYTES, toRead - offset))

      while (offset < toRead) {
        const want = Math.min(chunkBuf.length, toRead - offset)
        const { bytesRead } = await handle.read(chunkBuf, 0, want, offset)
        if (bytesRead === 0) break
        offset += bytesRead

        const slice = chunkBuf.subarray(0, bytesRead)
        const combinedBytes = pendingUtf8.length > 0 ? Buffer.concat([pendingUtf8, slice]) : slice
        const complete = trimTrailingIncompleteUtf8(combinedBytes)
        pendingUtf8 =
          complete.length < combinedBytes.length
            ? Buffer.from(combinedBytes.subarray(complete.length))
            : Buffer.alloc(0)
        const text = complete.toString('utf8')

        if (text.length > 0) {
          const chunkText = lineCarry.length > 0 ? lineCarry + text : text
          let lineStart = 0
          let nlIdx = chunkText.indexOf('\n', lineStart)
          while (nlIdx !== -1) {
            const lineEnd =
              nlIdx > lineStart && chunkText.charCodeAt(nlIdx - 1) === 0x0d ? nlIdx - 1 : nlIdx
            if (lineEnd > lineStart) {
              processJsonlLine(state, chunkText.slice(lineStart, lineEnd))
            }
            lineStart = nlIdx + 1
            nlIdx = chunkText.indexOf('\n', lineStart)
          }
          lineCarry = lineStart < chunkText.length ? chunkText.slice(lineStart) : ''
        }

        if (offset < toRead) {
          await yieldToEventLoop()
        }
      }
    }
    bytesReadTotal = offset

    if (cacheable) {
      const endStat = await handle.stat()
      if (formatStatFingerprint(endStat) !== expectedStreamFingerprint) {
        cacheable = false
      }
    }
  } catch (err) {
    if (!isFsNotFound(err)) {
      hasStream = true
      cacheable = false
    } else if (expectedStreamFingerprint !== 'missing') {
      cacheable = false
    }
    // Reset partial stream state if an error occurred after reading some lines
    state = createParserState(summaryStartedAt)
    inode = undefined
    bytesReadTotal = 0
    truncated = false
    lineCarry = ''
    pendingUtf8 = Buffer.alloc(0)
  } finally {
    await handle?.close()
  }

  if (!hasSummary && !hasStream) {
    return { aggregate: undefined, cacheEntry: undefined, cacheable: false }
  }

  const aggregate = buildAggregate(summaryDurationMs, state, lineCarry, pendingUtf8, truncated)
  const cacheEntry: CachedArchiveEntry | undefined =
    cacheable && summaryFingerprint !== undefined && expectedStreamFingerprint !== undefined
      ? {
          fingerprint: `${summaryFingerprint}|${expectedStreamFingerprint}`,
          summaryFingerprint,
          hasSummary,
          summaryStartedAt,
          inode,
          bytesRead: bytesReadTotal,
          truncated,
          lineCarry,
          pendingUtf8,
          ...state,
          aggregate,
        }
      : undefined

  return { aggregate, cacheEntry, cacheable }
}

function materializeRunAnalysis(
  aggregate: ParsedArchiveAggregate,
  fallbackDurationMs?: number,
): RunAnalysis | undefined {
  const totalMs =
    aggregate.summaryDurationMs !== undefined
      ? aggregate.summaryDurationMs
      : typeof fallbackDurationMs === 'number' && fallbackDurationMs >= 0
        ? Math.round(fallbackDurationMs)
        : 0

  if (!aggregate.hasNonEmptyLines && totalMs === 0) return undefined

  // Compute proportional timing breakdown
  const breakdown: RunTimingBreakdown = {
    generationMs: 0,
    readSearchMs: 0,
    commandMs: 0,
    toolMs: 0,
    totalMs,
  }

  const { measuredBuckets, fallbackWeights } = aggregate
  const measuredSum =
    measuredBuckets.generationMs +
    measuredBuckets.readSearchMs +
    measuredBuckets.commandMs +
    measuredBuckets.toolMs

  if (aggregate.hasMeasuredTimestamps && measuredSum > 0) {
    const effectiveTotal = totalMs > 0 ? totalMs : Math.round(measuredSum)
    breakdown.totalMs = effectiveTotal
    breakdown.readSearchMs = Math.round(
      (measuredBuckets.readSearchMs / measuredSum) * effectiveTotal,
    )
    breakdown.commandMs = Math.round((measuredBuckets.commandMs / measuredSum) * effectiveTotal)
    breakdown.toolMs = Math.round((measuredBuckets.toolMs / measuredSum) * effectiveTotal)
    breakdown.generationMs = Math.max(
      0,
      effectiveTotal - breakdown.readSearchMs - breakdown.commandMs - breakdown.toolMs,
    )
  } else if (totalMs > 0) {
    if (aggregate.stepCount === 0) {
      breakdown.generationMs = totalMs
    } else {
      const wSum =
        fallbackWeights.generationMs +
        fallbackWeights.readSearchMs +
        fallbackWeights.commandMs +
        fallbackWeights.toolMs
      breakdown.readSearchMs = Math.round((fallbackWeights.readSearchMs / wSum) * totalMs)
      breakdown.commandMs = Math.round((fallbackWeights.commandMs / wSum) * totalMs)
      breakdown.toolMs = Math.round((fallbackWeights.toolMs / wSum) * totalMs)
      breakdown.generationMs = Math.max(
        0,
        totalMs - breakdown.readSearchMs - breakdown.commandMs - breakdown.toolMs,
      )
    }
  }

  return {
    timingBreakdown: breakdown,
    effects: aggregate.effects.map((e) => ({ ...e })),
    steps: aggregate.steps.map((s) => ({ ...s })),
    stepCount: aggregate.stepCount,
  }
}

export async function analyzeRunArchive(
  archiveDir: string,
  fallbackDurationMs?: number,
): Promise<RunAnalysis | undefined> {
  if (!archiveDir) return undefined

  const summaryPath = join(archiveDir, 'summary.json')
  const streamPath = join(archiveDir, 'stream.jsonl')
  const [summaryStat, streamStat] = await Promise.all([
    statArchiveFile(summaryPath),
    statArchiveFile(streamPath),
  ])

  if (summaryStat.status === 'missing' && streamStat.status === 'missing') {
    analysisCache.delete(archiveDir)
    return undefined
  }

  // Bypass caching on non-ENOENT stat errors.
  if (summaryStat.status === 'error' || streamStat.status === 'error') {
    const { aggregate } = await parseRunArchiveAggregate(
      summaryPath,
      streamPath,
      undefined,
      undefined,
    )
    return aggregate ? materializeRunAnalysis(aggregate, fallbackDurationMs) : undefined
  }

  const fingerprint = `${summaryStat.fingerprint}|${streamStat.fingerprint}`
  const cached = analysisCache.get(archiveDir)
  if (cached && cached.fingerprint === fingerprint) {
    analysisCache.delete(archiveDir)
    analysisCache.set(archiveDir, cached)
    cacheStats.hits++
    return materializeRunAnalysis(cached.aggregate, fallbackDurationMs)
  }

  const inFlightKey = `${archiveDir}\0${fingerprint}`
  let pending = inFlightAnalyses.get(inFlightKey)
  if (pending) {
    cacheStats.deduped++
  } else {
    cacheStats.misses++
    const expectedStreamFingerprint =
      streamStat.status === 'ok' ? streamStat.fingerprint : 'missing'
    const resumeFrom =
      cached !== undefined &&
      summaryStat.fingerprint === cached.summaryFingerprint &&
      streamStat.status === 'ok' &&
      cached.inode !== undefined &&
      streamStat.ino === cached.inode &&
      streamStat.size >= cached.bytesRead
        ? cached
        : undefined
    pending = parseRunArchiveAggregate(
      summaryPath,
      streamPath,
      expectedStreamFingerprint,
      summaryStat.fingerprint,
      resumeFrom,
    )
      .then(({ aggregate, cacheEntry, cacheable }) => {
        if (cacheEntry && cacheable) {
          putCacheEntry(archiveDir, cacheEntry)
        }
        return aggregate
      })
      .finally(() => {
        if (inFlightAnalyses.get(inFlightKey) === pending) {
          inFlightAnalyses.delete(inFlightKey)
        }
      })
    inFlightAnalyses.set(inFlightKey, pending)
  }

  const aggregate = await pending
  return aggregate ? materializeRunAnalysis(aggregate, fallbackDurationMs) : undefined
}
