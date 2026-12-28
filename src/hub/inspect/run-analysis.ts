// Read-only analysis of a per-Assignment run archive (<workRoot>/.runs/<assignment>/):
// extracts proportional timing breakdown, sanitized side-effect audit (`effects`), and
// collapsible execution steps from `summary.json` and `stream.jsonl`.
// Standing Rule #1: never expose untrusted file contents or full command stdout.
import { open, readFile, type FileHandle } from 'node:fs/promises'
import { join } from 'node:path'
import { isFsNotFound, readHandleRange, trimTrailingIncompleteUtf8 } from './utf8-bounds.ts'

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

type TimingBucket = 'generationMs' | 'readSearchMs' | 'commandMs' | 'toolMs'

const MAX_STREAM_BYTES = 32 * 1024 * 1024
const MAX_EFFECTS = 50
const MAX_STEPS = 100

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

export async function analyzeRunArchive(
  archiveDir: string,
  fallbackDurationMs?: number,
): Promise<RunAnalysis | undefined> {
  if (!archiveDir) return undefined

  let summary: {
    durationMs?: number
    startedAt?: number
    endedAt?: number
    firstEventAt?: number
  } = {}
  let hasSummary = false
  const summaryPath = join(archiveDir, 'summary.json')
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

  const streamPath = join(archiveDir, 'stream.jsonl')
  let lines: string[] = []
  let hasStream = false
  let handle: FileHandle | undefined
  try {
    handle = await open(streamPath, 'r')
    hasStream = true
    const st = await handle.stat()
    const toRead = Math.min(st.size, MAX_STREAM_BYTES)
    if (toRead > 0) {
      const buf = await readHandleRange(handle, 0, toRead)
      const safeBuf = st.size > MAX_STREAM_BYTES ? trimTrailingIncompleteUtf8(buf) : buf
      lines = safeBuf
        .toString('utf8')
        .split(/\r?\n/)
        .filter((l) => l.trim().length > 0)
    }
  } catch (err) {
    if (!isFsNotFound(err)) {
      hasStream = true
    }
    lines = []
  } finally {
    await handle?.close()
  }

  if (!hasSummary && !hasStream) return undefined

  const totalMs =
    typeof summary.durationMs === 'number' && summary.durationMs >= 0
      ? Math.round(summary.durationMs)
      : typeof summary.startedAt === 'number' &&
          typeof summary.endedAt === 'number' &&
          summary.endedAt >= summary.startedAt
        ? Math.round(summary.endedAt - summary.startedAt)
        : typeof fallbackDurationMs === 'number' && fallbackDurationMs >= 0
          ? Math.round(fallbackDurationMs)
          : 0

  if (lines.length === 0 && totalMs === 0) return undefined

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

  const rawSteps: RawStep[] = []
  const rawEffects: RawEffect[] = []
  const toolUseIndex = new Map<
    string,
    { stepIdx: number; effectIdx: number; bucket: TimingBucket }
  >()
  let hasMeasuredTimestamps = false
  let prevTs: number | undefined =
    typeof summary.startedAt === 'number' ? summary.startedAt : undefined
  const measuredBuckets: Record<TimingBucket, number> = {
    generationMs: 0,
    readSearchMs: 0,
    commandMs: 0,
    toolMs: 0,
  }

  const recordTiming = (bucket: TimingBucket, at: number | undefined) => {
    if (at === undefined) return
    if (prevTs !== undefined && at >= prevTs) {
      measuredBuckets[bucket] += at - prevTs
      hasMeasuredTimestamps = true
    }
    prevTs = at
  }

  const recordStep = (step: RawStep, attributeTiming = true) => {
    if (attributeTiming) recordTiming(step.bucket, step.at)
    rawSteps.push(step)
    return rawSteps.length - 1
  }

  for (const line of lines) {
    let msg: Record<string, unknown>
    try {
      const parsed = JSON.parse(line)
      if (!parsed || typeof parsed !== 'object') continue
      msg = parsed as Record<string, unknown>
    } catch {
      continue
    }

    const ts = eventTimestamp(msg)
    if (msg.type === 'superagent.turn') {
      if (ts !== undefined) prevTs = ts
      continue
    }

    if (msg.type === 'system') {
      if (msg.subtype === 'api_retry') {
        const status = msg.status ?? msg.api_error_status
        const label = status !== undefined ? `API 重试 (${String(status)})` : 'API 重试'
        recordStep({ kind: 'tool', label, bucket: 'generationMs', at: ts, failed: true })
      } else if (ts !== undefined && prevTs === undefined) {
        prevTs = ts
      }
      continue
    }

    // Claude Code stream-json
    if (msg.type === 'assistant') {
      const message = msg.message as { content?: unknown[]; model?: string } | undefined
      if (msg.is_api_error_message === true || message?.model === '<synthetic>') {
        const status = msg.api_error_status
        const label = status !== undefined ? `API 错误响应 (${String(status)})` : 'API 错误响应'
        recordStep({ kind: 'text', label, bucket: 'generationMs', at: ts, failed: true })
        continue
      }
      const content = Array.isArray(message?.content) ? message.content : []
      // The elapsed time up to an assistant frame is model generation time.
      recordTiming('generationMs', ts)
      for (const rawBlock of content) {
        if (!rawBlock || typeof rawBlock !== 'object') continue
        const block = rawBlock as Record<string, unknown>
        if (block.type === 'thinking') {
          recordStep({ kind: 'thinking', label: '思考推理', bucket: 'generationMs', at: ts }, false)
        } else if (block.type === 'tool_use') {
          const input =
            block.input && typeof block.input === 'object'
              ? (block.input as Record<string, unknown>)
              : undefined
          const cls = classifyTool(block.name, input)
          const stepIdx = recordStep(
            { kind: 'tool', label: cls.label, bucket: cls.bucket, at: ts },
            false,
          )
          rawEffects.push({ kind: cls.kind, target: cls.target, failed: false })
          const effectIdx = rawEffects.length - 1
          if (typeof block.id === 'string' && block.id) {
            toolUseIndex.set(block.id, { stepIdx, effectIdx, bucket: cls.bucket })
          }
        } else if (block.type === 'text' && typeof block.text === 'string' && block.text.trim()) {
          recordStep({ kind: 'text', label: '生成输出', bucket: 'generationMs', at: ts }, false)
        }
      }
      continue
    }

    if (msg.type === 'user') {
      const message = msg.message as { content?: unknown[] } | undefined
      const content = Array.isArray(message?.content) ? message.content : []
      let resultBucket: TimingBucket | undefined
      for (const rawBlock of content) {
        if (!rawBlock || typeof rawBlock !== 'object') continue
        const block = rawBlock as Record<string, unknown>
        if (block.type === 'tool_result' && typeof block.tool_use_id === 'string') {
          const tracked = toolUseIndex.get(block.tool_use_id)
          if (tracked) {
            resultBucket ??= tracked.bucket
            if (block.is_error === true) {
              rawSteps[tracked.stepIdx].failed = true
              rawEffects[tracked.effectIdx].failed = true
            }
          }
        }
      }
      // Time between assistant tool_use and user tool_result belongs to that tool's execution bucket.
      if (resultBucket) recordTiming(resultBucket, ts)
      continue
    }

    // Codex JSONL
    if (msg.type === 'item.completed' && msg.item && typeof msg.item === 'object') {
      const item = msg.item as Record<string, unknown>
      if (item.type === 'command_execution') {
        const target = sanitizeTarget(item.command, 'shell')
        const failed = typeof item.exit_code === 'number' && item.exit_code !== 0
        recordStep({
          kind: 'tool',
          label: `shell: ${target}`,
          bucket: 'commandMs',
          at: ts,
          ...(failed ? { failed: true } : {}),
        })
        rawEffects.push({ kind: 'shell', target, failed })
      } else if (item.type === 'file_change') {
        const changes = Array.isArray(item.changes)
          ? (item.changes as Record<string, unknown>[])
          : []
        const target = sanitizeTarget(item.path ?? changes[0]?.path, 'file_change')
        recordStep({ kind: 'tool', label: `edit ${target}`, bucket: 'toolMs', at: ts })
        rawEffects.push({ kind: 'fs.write', target, failed: false })
      } else if (item.type === 'web_search') {
        const target = sanitizeTarget(item.query, 'web_search')
        recordStep({ kind: 'tool', label: `web_search ${target}`, bucket: 'readSearchMs', at: ts })
        rawEffects.push({ kind: 'fs.read', target, failed: false })
      } else if (item.type === 'mcp_tool_call') {
        const target = sanitizeTarget(
          `${String(item.server ?? 'mcp')}.${String(item.tool ?? 'tool')}`,
          'mcp',
        )
        const failed = item.status === 'failed'
        recordStep({
          kind: 'tool',
          label: target,
          bucket: 'toolMs',
          at: ts,
          ...(failed ? { failed: true } : {}),
        })
        rawEffects.push({ kind: 'tool', target, failed })
      } else if (item.type === 'reasoning') {
        recordStep({ kind: 'thinking', label: '思考推理', bucket: 'generationMs', at: ts })
      } else if (item.type === 'agent_message') {
        recordStep({ kind: 'text', label: '生成输出', bucket: 'generationMs', at: ts })
      }
      continue
    }

    // pi JSONL
    if (msg.type === 'tool_execution_start') {
      const args =
        msg.args && typeof msg.args === 'object' ? (msg.args as Record<string, unknown>) : undefined
      const cls = classifyTool(msg.toolName, args)
      const stepIdx = recordStep({ kind: 'tool', label: cls.label, bucket: cls.bucket, at: ts })
      rawEffects.push({ kind: cls.kind, target: cls.target, failed: false })
      const effectIdx = rawEffects.length - 1
      if (typeof msg.toolCallId === 'string' && msg.toolCallId) {
        toolUseIndex.set(msg.toolCallId, { stepIdx, effectIdx, bucket: cls.bucket })
      }
      continue
    }

    if (msg.type === 'tool_execution_end') {
      if (msg.isError === true && typeof msg.toolCallId === 'string') {
        const tracked = toolUseIndex.get(msg.toolCallId)
        if (tracked) {
          rawSteps[tracked.stepIdx].failed = true
          rawEffects[tracked.effectIdx].failed = true
        }
      }
      continue
    }

    if (msg.type === 'message_end') {
      const message = msg.message as { role?: string } | undefined
      if (message?.role === 'assistant') {
        recordStep({ kind: 'text', label: '生成输出', bucket: 'generationMs', at: ts })
      }
    }
  }

  // Deduplicate and aggregate effects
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

  // Compute proportional timing breakdown
  const breakdown: RunTimingBreakdown = {
    generationMs: 0,
    readSearchMs: 0,
    commandMs: 0,
    toolMs: 0,
    totalMs,
  }

  const measuredSum =
    measuredBuckets.generationMs +
    measuredBuckets.readSearchMs +
    measuredBuckets.commandMs +
    measuredBuckets.toolMs

  if (hasMeasuredTimestamps && measuredSum > 0) {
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
    if (rawSteps.length === 0) {
      breakdown.generationMs = totalMs
    } else {
      const weights: Record<TimingBucket, number> = {
        generationMs: 0,
        readSearchMs: 0,
        commandMs: 0,
        toolMs: 0,
      }
      for (const s of rawSteps) {
        const w = s.bucket === 'generationMs' ? 3 : s.bucket === 'commandMs' ? 2 : 1
        weights[s.bucket] += w
      }
      const wSum = weights.generationMs + weights.readSearchMs + weights.commandMs + weights.toolMs
      breakdown.readSearchMs = Math.round((weights.readSearchMs / wSum) * totalMs)
      breakdown.commandMs = Math.round((weights.commandMs / wSum) * totalMs)
      breakdown.toolMs = Math.round((weights.toolMs / wSum) * totalMs)
      breakdown.generationMs = Math.max(
        0,
        totalMs - breakdown.readSearchMs - breakdown.commandMs - breakdown.toolMs,
      )
    }
  }

  const steps: RunStepEntry[] = rawSteps.slice(0, MAX_STEPS).map((s, idx) => ({
    index: idx + 1,
    kind: s.kind,
    label: s.label,
    ...(s.failed ? { failed: true } : {}),
  }))

  return {
    timingBreakdown: breakdown,
    effects: [...effectMap.values()],
    steps,
    stepCount: rawSteps.length,
  }
}
